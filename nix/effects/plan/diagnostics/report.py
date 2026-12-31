"""Render failed operations using only trusted wording and verified locations."""

import json
import re

from locations import location, paths

# Keep the same headroom for NixBot metadata as the plan renderer.
COMMENT_LIMIT = 59800
HEADINGS = {"init": "initialization", "build": "build", "plan": "plan", "review": "plan"}


def public(text, vocabulary, names=()):
    # No raw interpolation. Check the entire sentence against compiler literals.
    # %q may name a verified symbol. %s may join two public message fragments.
    if (
        not isinstance(text, str)
        or not text
        or len(text) > 600
        or not re.fullmatch(r"""[\w .,:'"!?/(){}$=-]+""", text)
    ):
        return None
    if text in vocabulary:
        return text

    def symbol(match):
        name = match[1]
        return "%q" if name in vocabulary or name in names else match[0]

    normalized = re.sub(r'"([\w-]+)"', symbol, text)
    if normalized in vocabulary:
        return text
    for template in vocabulary:
        if template.count("%s") != 1:
            continue
        left, right = template.split("%s")
        if not (left or right):
            continue
        for candidate in (text, normalized):
            if candidate.startswith(left) and candidate.endswith(right):
                arg = candidate[len(left) : len(candidate) - len(right)]
                # Some lists use quoted compiler keywords joined by a literal separator.
                parts = re.split(r'"([\w-]+)"', arg)
                if arg in vocabulary or (
                    len(parts) >= 5
                    and not parts[0]
                    and not parts[-1]
                    and all(part in vocabulary for part in parts[1:-1])
                ):
                    return text
    return None


def prose(text):
    """Use inline code for quoted names, preserving the compiler's words."""
    return re.sub(r'"([\w.-]+)"', r"`\1`", text)


def declarations(sources):
    rows = ["| Attribute | Source |", "| --- | --- |"]
    for source, attr, _ in sources:
        rows.append(f"| `{attr}` | {source} |")
    code = "\n".join(snippet for _, _, snippet in sources)
    if "\n" not in code:
        code = code.lstrip()
    # A Nix string can contain Markdown, including closing code fences.
    longest = max((len(run) for run in re.findall(r"`+", code)), default=0)
    fence = "`" * max(3, longest + 1)
    body = f"{fence}nix\n{code}\n{fence}"
    return "\n".join(rows) + (
        f"\n\n<details>\n<summary>View Nix declaration</summary>\n\n{body}\n\n</details>"
    )


def diagnostic(stage, summary=None, detail=None, sources=()):
    if not summary:
        summary = "No public diagnostic available"
        detail = "The operation failed without a verified error description."
    elif stage == "review" and not detail:
        detail = "The full plan could not be published for review."
    elif not detail:
        detail = "Additional details were withheld to protect private values."
    heading = prose(summary).rstrip(".")
    if not sources:
        return f"**{heading}**\n\n{prose(detail)}"
    return f"#### {heading}\n\n{prose(detail)}\n\n{declarations(sources)}"


def configuration_failure(stage, config, errors, vocabulary):
    """Report failures before a usable configuration exists, without guessing Nix locations."""
    if stage == "build":
        return (
            "Nix could not prepare the Terranix configuration. The plan did not run.\n\n"
            "Check the **Nix build log** for the first error on this commit."
        )
    if stage not in ("init", "plan") or config is None:
        return None

    # An invalid expression inside valid JSON still has a mappable Nix declaration.
    try:
        json.loads(config)
        return None
    except (json.JSONDecodeError, UnicodeDecodeError):
        pass

    # Keep OpenTofu's order. A later error can point back to the start of the file.
    items = []
    for error in errors:
        summary = public(error.get("summary"), vocabulary)
        if not summary:
            continue
        item = f"- **{prose(summary)}**"
        span = error.get("range") or {}
        start = span.get("start") or {}
        line, column = start.get("line"), start.get("column")
        if span.get("filename") == "config.tf.json" and all(
            isinstance(n, int) and not isinstance(n, bool) and n > 0 for n in (line, column)
        ):
            item += f" · Line {line}, column {column}"
        detail = public(error.get("detail"), vocabulary)
        if detail:
            item += f"<br>\n  {prose(detail)}"
        items.append(item)

    intro = "OpenTofu could not parse the generated `config.tf.json`."
    return intro + "\n\n" + ("\n".join(items) or "Check the generated file for JSON syntax errors.")


def render(stage, revision, config, records, root, vocabulary, events, preview=""):
    if not re.fullmatch("[0-9a-f]{40}", revision):
        raise ValueError("Invalid revision")
    errors = [
        e["diagnostic"]
        for e in events
        if e.get("type") == "diagnostic" and e["diagnostic"]["severity"] == "error"
    ]
    title = f"### ❌ Global Terranix {HEADINGS[stage]} failed"
    footer = f"Plan failed for `{revision[:8]}`. **Wait for a successful plan before merging.**"

    if preview:
        title = f"### ❌ Terranix preview failed during {HEADINGS[stage]}"
        footer = (
            f"`/plan {preview}` failed at `{revision[:8]}`. The saved deployment plan is unchanged."
        )

        if preview == "current" and stage == "review":
            footer += " Try `/plan full` to skip the comparison."

    def comment(body):
        return f"{title}\n\n{body}\n\n---\n\n{footer}\n"

    failure = configuration_failure(stage, config, errors, vocabulary)
    if failure:
        body = comment(failure)
        if len(body) > COMMENT_LIMIT:
            return comment(
                "OpenTofu could not parse the generated `config.tf.json`. "
                "The diagnostics exceed the comment limit."
            )
        return body

    blocks = []
    for error in sorted(
        errors, key=lambda e: (e.get("range") or {}).get("start", {}).get("byte", -1)
    ):
        sources = []
        names = set()
        for path in paths(config, error.get("range")):
            item = location(path, records, root, revision)
            if item:
                sources.append(item)
                names.update(path)
                # Arbitrary source text must not authorize more diagnostic values.
                ref = re.fullmatch(
                    r'[\w.-]+ = lib\.tf\.ref "var\.([\w-]+)[\w.-]*(?:\[\d+\])?";', item[2].lstrip()
                )
                if ref:
                    names.add(ref[1])
        summary = public(error.get("summary"), vocabulary)
        detail = public(error.get("detail"), vocabulary, names) if summary else None
        blocks.append(diagnostic(stage, summary, detail, sources))
    if not blocks:
        blocks.append(diagnostic(stage))

    body = comment("\n\n".join(blocks))
    if len(body) > COMMENT_LIMIT:
        fallback = diagnostic(
            stage,
            "Diagnostics exceed the comment limit",
            "The complete error report cannot fit in one comment.",
        )
        return comment(fallback)
    return body
