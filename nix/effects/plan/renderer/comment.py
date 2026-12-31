"""Build the complete comment before publishing any part of it."""

import re
from collections import Counter, defaultdict

from changes import PlanError, parse
from hcl import review

# Reserve space for the artifact digest and NixBot marker.
LIMIT = 59800
CATEGORIES = {
    "create": ("Creations", "No new resources will be created."),
    "update": ("In-place updates", "No resources will be updated in place."),
    "replace": ("Replacements", "No resources will be replaced."),
    "delete": ("Deletions", "No resources will be deleted without replacement."),
    "move": ("Moves", ""),
    "import": ("Imports", ""),
    "forget": ("Removed from state", ""),
    "read": ("Data reads", ""),
    "output": ("Output changes", ""),
}


def summary(items):
    counts = Counter()
    for item in items:
        if item.get("mode") not in ("data", "output"):
            counts[item["action"]] += 1
            if item.get("previous_address") and item["action"] != "move":
                counts["move"] += 1
            if item["change"].get("importing") is not None and item["action"] != "import":
                counts["import"] += 1
    totals = [
        f"{counts[k]} to {k}"
        for k, (_, empty) in CATEGORIES.items()
        if empty or k in ("move", "import") and counts[k]
    ]
    return "**" + " · ".join(totals) + "**"


def code(value, *, block=False):
    # Keys and CLI heredocs can contain Markdown delimiters.
    longest = max((len(run) for run in re.findall(r"`+", value)), default=0)
    fence = "`" * max(3 if block else 1, longest + 1)
    if block:
        return f"{fence}hcl\n{value}\n{fence}"
    return f"{fence}{value}{fence}"


def entry(row):
    text = f"**{row.note}** " if row.note else ""
    if row.previous:
        text += f"{code(row.previous)} has moved to "
    text += code(row.address)
    if row.block:
        text += "\n\n" + code(row.block, block=True)
    return text


def sections(reviews):
    groups = defaultdict(list)
    for row in sorted(reviews, key=lambda r: r.address):
        groups[row.action].append(entry(row))
    opened = False
    for action, (title, empty) in CATEGORIES.items():
        rows = groups[action]
        if not rows and not empty:
            continue
        tag = "<details open>" if rows and not opened else "<details>"
        opened |= bool(rows)
        warning = ""
        if action == "replace" and any(row.delete_first for row in reviews):
            warning = " · ⚠️ Possible downtime"
        body = "\n\n".join(rows) or empty
        yield f"{tag}\n<summary><strong>{title} ({len(rows)})</strong>{warning}</summary>\n\n{body}\n\n</details>"


def render(plan, head, cli=""):
    items = parse(plan)
    rows = [review(item) for item in items if item["action"]]
    if not rows:
        return f"### ✅ No global infrastructure changes\n\nTerranix plan for `{head[:8]}`."
    else:
        text = f"### 🛠️ Global Terranix plan for `{head}`"
    if rows:
        text += "\n\n---\n\n" + "\n\n".join([summary(items), *sections(rows)])
    if cli:
        section = (
            "\n\n---\n\n<details>\n<summary><strong>Terraform output</strong></summary>\n\n"
            + code(cli.rstrip("\n"), block=True)
            + "\n\n</details>"
        )
        text += (
            section
            if len(text) + len(section) <= LIMIT
            else "\n\nTerraform output omitted to fit the comment limit."
        )
    if len(text) > LIMIT:
        raise PlanError("Plan exceeds the comment limit")
    return text
