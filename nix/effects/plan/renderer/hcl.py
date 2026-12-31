"""Format plan changes. Retain list indices when skipping unchanged elements."""

import re
from dataclasses import dataclass

from values import at, changed, diff, masked, quote

SIGNS = {"create": "+", "delete": "-", "update": "~", "read": "<=", "forget": ".", "no-op": ""}


def field(key):
    if not isinstance(key, str):
        return ""
    return key if re.fullmatch("[a-zA-Z_][a-zA-Z0-9_-]*", key) else quote(key)


def attributes(nodes, indent, indices=False):
    width = max((len(field(node.key)) for node in nodes), default=0)
    for node in nodes:
        name = field(node.key)
        start = indent + node.op + " " + (f"{name:<{width}} = " if name else "")
        suffix = f"  # [{node.key}]" if indices else ""
        if node.replace:
            suffix += "  # forces replacement"
        comma = "" if name else ","
        if node.children is None:
            yield start + node.value + comma + suffix
        else:
            yield start + ("[" if node.array else "{") + suffix
            yield from attributes(node.children, indent + "    ", node.array and node.op == "~")
            yield indent + "  " + ("]" if node.array else "}") + comma


@dataclass
class Review:
    action: str
    address: str
    previous: str | None
    note: str
    block: str
    delete_first: bool


def review(item):
    action, change = item["action"], item["change"]
    mode = item.get("mode")
    kind = mode if mode in ("data", "output") else "resource"
    name, typ = item["name"], item["type"]
    address = f"output.{name}" if mode == "output" else item["address"]
    previous = item.get("previous_address")
    actions = change["actions"]
    notes = []
    if item.get("replacement_canceled"):
        notes.append("Cancels the previous replacement")
    if actions != ["no-op"] and change.get("importing") is not None:
        notes.append("Import")
    if action == "replace":
        notes.append(
            {("delete", "create"): "Delete first", ("create", "delete"): "Create first"}.get(
                tuple(actions), "Keep old resource"
            )
        )
    header = (kind if mode == "output" else f'{kind} "{typ}"') + f' "{name}" {{'
    block = ""
    if action == "move":
        value = at(change.get("after"), ["name"])
        if (
            not masked(change, ["name"])
            and isinstance(value, str)
            and at(change.get("after_unknown"), ["name"]) is not True
        ):
            detail = "name = " + quote(value)
            block = header + "\n    " + detail + "\n}"
    elif action != "forget":
        if mode == "output":
            change = {k: {"value": v} for k, v in change.items() if k != "actions"}
        if changed(change, []):
            (root,) = diff(change, [])
            fields = root.children if root.children is not None else [root]
            op = "/".join(SIGNS[a] for a in actions)
            indent = " " * (len(op) + 1)
            block = "\n".join([op + " " + header, *attributes(fields, indent + "  "), indent + "}"])
    return Review(
        action, address, previous, ", ".join(notes), block, actions[:2] == ["delete", "create"]
    )
