"""Read private command output. Only the trusted renderer may write to stdout."""

import json
import sys
from pathlib import Path

from report import render


def diagnostics(output):
    events = []
    for line in output.splitlines():
        try:
            event = json.loads(line)
        except json.JSONDecodeError:
            continue
        if not isinstance(event, dict) or event.get("type") != "diagnostic":
            continue
        error = event.get("diagnostic")
        if isinstance(error, dict) and error.get("severity") == "error":
            events.append(event)
    return events


def failure_comment(stage, head, directory, root, words, preview):
    try:
        events = diagnostics((directory / "diagnostics").read_text(errors="replace"))
        # The offline init probe has no providers. Its installation errors do
        # not explain the original build failure. Only trust config diagnostics.
        if stage == "build":
            events = [
                e
                for e in events
                if (e["diagnostic"].get("range") or {}).get("filename") == "config.tf.json"
            ]
            if events:
                stage = "init"

        config = directory / "config.tf.json"
        locations = directory / "locations"
        records = json.loads(locations.read_text()) if locations.exists() else []
        return render(
            stage,
            head,
            config.read_bytes() if config.exists() else None,
            {tuple(r["path"]): r["positions"] for r in records},
            root,
            words,
            events,
            preview,
        )
    except (OSError, ValueError, TypeError, KeyError, AttributeError, RecursionError):
        # A corrupt diagnostic must never expose unfiltered stderr.
        return render(stage, head, None, {}, root, words, [], preview)


if __name__ == "__main__":
    _, stage, head, directory, vocabulary, preview = sys.argv
    words = set(json.loads(Path(vocabulary).read_text()))
    sys.stdout.write(failure_comment(stage, head, Path(directory), Path.cwd(), words, preview))
