from unittest.mock import AsyncMock, patch

import httpx
import pytest

from nixbot.build_scheduler import BuildOutcome
from nixbot.events import ChangeEvent
from nixbot.post_build import build_props
from nixbot.repos import RepoStore, repo_info
from nixbot.service import CIService, RetryingReporter
from nixbot.webhooks import parse_github_event
from nixbot.work_queue import WorkQueue

from .support import git, insert_project, mk_job
from .test_orchestrator import (
    FakeEvalRunner,
    FakeExecutor,
    add_commit,
    make_orchestrator,
)


async def next_pin(queue):
    while item := await queue.claim_next():
        if item.kind == "deployment-pins":
            return item
        await queue.finish(item.id)


@pytest.mark.usefixtures("fresh_work_queue")
@pytest.mark.parametrize("scenario", ["fresh", "reuse", "failed"])
async def test_deployment_pin(pool, tmp_path, upstream, scenario, monkeypatch):
    monkeypatch.setattr("nixbot.build_run.prefetch_flake_inputs", AsyncMock())
    job = mk_job("checks.x86_64-linux.nixos-worker", out="/nix/store/system")
    jobs = [
        job,
        mk_job("checks.aarch64-linux.nixos-worker"),
        mk_job("checks.x86_64-linux.nixos-worker.extra"),
        mk_job("hydraJobs.hosts.worker"),
    ]
    executor = FakeExecutor()
    if scenario == "failed":
        executor.outcomes[jobs[-1].attr] = BuildOutcome.failure
    evaluator = FakeEvalRunner(jobs)
    bot, reporter = make_orchestrator(pool, tmp_path, evaluator, executor)
    project = await insert_project(pool, scenario, url=str(upstream))
    service = CIService(bot.config, pool, bot, RepoStore(pool), github=AsyncMock())
    bot.reporter = RetryingReporter(reporter, service)
    queue = WorkQueue(pool)
    head = add_commit(upstream, "change")
    if scenario == "reuse":
        repo = repo_info(await service.repo_store.by_id(project))
        pr = ChangeEvent(repo, "main", head, pr_number=9)
        assert not build_props(pr, job)["branch_push"]
        await bot.handle_change_event(pr)
        assert await next_pin(queue) is None
        git(upstream, "commit", "--allow-empty", "-m", "merge")
        head = git(upstream, "rev-parse", "HEAD")

    change = parse_github_event(
        "push",
        {
            "repository": {"id": scenario},
            "ref": "refs/heads/main",
            "after": head,
        },
    )
    await service._process_change(change, last_attempt=True)
    assert evaluator.calls == 1
    item = await next_pin(queue)
    if scenario == "failed":
        assert item is None
        return
    assert item is not None
    assert item.payload["revision"] == head
    await queue.finish(item.id)
    assert await next_pin(queue) is None

    uploader = AsyncMock()
    uploader.name = "niks3"
    uploader.config.environment = {"NIKS3_SERVER_URL": "https://cache.test"}
    bot.uploaders = [uploader]
    with (
        patch("nixbot.deployment_pins.read_secret", return_value="token"),
        patch.object(httpx.AsyncClient, "post") as post,
    ):
        post.return_value = httpx.Response(
            200, request=httpx.Request("POST", "https://cache.test")
        )
        for protected, sha in [(False, head), (True, "old"), (True, head)]:
            service.github.http.get.return_value = httpx.Response(
                200,
                json={"protected": protected, "commit": {"sha": sha}},
                request=httpx.Request("GET", "https://github.test"),
            )
            await service._dispatch_work(item)
            if not protected or sha != head:
                post.assert_not_awaited()
        post.assert_awaited_once_with(
            f"https://cache.test/api/pins/acme.{scenario}.deploy.worker",
            headers={"Authorization": "Bearer token"},
            json={"store_path": job.outputs["out"]},
        )
