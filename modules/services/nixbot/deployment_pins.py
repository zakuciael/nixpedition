"""Publish the recorded host outputs of successful GitHub main pushes."""

from __future__ import annotations

import json
import re
from typing import TYPE_CHECKING

import httpx

from .db import BuildStatus
from .db_gen import builds, maintenance
from .forge import ForgeError
from .post_build import read_secret
from .work_queue import TransientError

if TYPE_CHECKING:
    from .db import BuildRecord
    from .events import BuildResult, ChangeEvent
    from .service import CIService


async def enqueue(
    service: CIService, event: ChangeEvent, build: BuildRecord, result: BuildResult
) -> None:
    # A reused build can still carry the PR's SHA. Only the incoming
    # webhook identifies the push that just reused its tree.
    repo = event.repo
    if not (
        event.branch_push
        and repo.forge == "github"
        and event.pr_number is None
        and event.tag is None
        and event.branch == repo.default_branch == "main"
        and result.status == BuildStatus.SUCCEEDED
    ):
        return

    rows = await maintenance.succeeded_attribute_outputs(
        service.pool, build_id=build.id_
    )
    for row in rows:
        host = re.fullmatch(r"checks\.x86_64-linux\.nixos-([a-zA-Z0-9_-]+)", row.attr)
        if not host or not row.outputs:
            continue
        out = json.loads(row.outputs).get("out")
        if not out:
            continue

        pin = f"{repo.owner}.{repo.repo}.deploy.{host[1]}"
        await service.enqueue_work(
            "deployment-pins",
            f"pin-{pin}",
            {
                "build_id": build.id_,
                "generation": result.generation,
                "project": repo.name,
                "revision": event.commit_sha,
                "pin": pin,
                "out": out,
            },
        )


async def publish(
    service: CIService,
    build_id: int,
    generation: int,
    project: str,
    revision: str,
    pin: str,
    out: str,
) -> None:
    build = await builds.get_build(service.pool, id_=build_id)
    if (
        build is None
        or build.status != BuildStatus.SUCCEEDED
        or build.status_generation != generation
    ):
        return
    repo = await service.repo_store.by_id(build.project_id)
    if not repo or not repo.enabled or project != f"{repo.owner}/{repo.name}":
        return

    github = service.github
    if github is None:
        return
    uploader = next(u for u in service.orchestrator.uploaders if u.name == "niks3")
    server = uploader.config.environment["NIKS3_SERVER_URL"]
    try:
        # The queue serializes writes per pin. Check the live head inside
        # that lock so a late completion or retry cannot roll back a newer pin.
        installation = await github.installation_for_repo(project)
        if installation is None:
            raise TransientError(f"No GitHub installation for {project}")
        token = await github.installation_token(installation, repositories=(repo.name,))
        response = await github.http.get(
            f"{github.api_url}/repos/{project}/branches/main",
            headers={"Authorization": f"Bearer {token}"},
        )
        response.raise_for_status()
        branch = response.json()
        if branch["protected"] is not True or branch["commit"]["sha"] != revision:
            return

        async with httpx.AsyncClient() as client:
            response = await client.post(
                f"{server}/api/pins/{pin}",
                headers={"Authorization": f"Bearer {read_secret('niks3-auth-token')}"},
                json={"store_path": out},
            )
        if response.status_code == 404:
            # A skipped-local output can be absent from the cache. Upload
            # separately so the retry checks main again after a long push.
            await uploader.upload([out])
            raise TransientError(f"Closure missing for {pin}")
        response.raise_for_status()
    except (httpx.HTTPError, ForgeError) as error:
        raise TransientError(f"Failed to publish {pin}: {error}") from error
