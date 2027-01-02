"""Generate the public vocabulary from pinned code, never from a PR's logs."""

import json
import re
import sys
from pathlib import Path


def literals(root):
    for path in root.rglob("*.go"):
        if path.name.endswith("_test.go") or "testdata" in path.parts:
            continue
        for match in re.finditer(r'"(?:\\.|[^"\\\n])*"|`[^`\n]*`', path.read_text()):
            text = match[0]
            try:
                yield json.loads(text) if text.startswith('"') else text[1:-1]
            except ValueError:
                continue  # Ignore unsupported Go escapes.


formatter, *roots = map(Path, sys.argv[1:])
words = {s for root in roots for s in literals(root) if 2 <= len(s) <= 600}
# Only literal errors raised by the trusted plan formatter can pass through.
for path in formatter.glob("*.py"):
    words.update(re.findall(r'raise PlanError\("([^"\\]+)"\)', path.read_text()))
json.dump(sorted(words), sys.stdout)
