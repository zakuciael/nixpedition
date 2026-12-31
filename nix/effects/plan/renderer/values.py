"""Render plan values according to the sensitivity and unknown masks on both sides."""

import json
from dataclasses import dataclass
from decimal import Decimal

from changes import equal

SENSITIVE = "(sensitive value)"
PENDING = "(known after apply)"


def quote(value):
    return str(value) if isinstance(value, Decimal) else json.dumps(value, ensure_ascii=False)


def at(value, path):
    for key in path:
        if isinstance(value, dict):
            value = value.get(key)
        elif isinstance(value, list) and isinstance(key, int) and key < len(value):
            value = value[key]
        else:
            return None
    return value


def masked(change, path):
    return any(
        at(change.get(side), path[:i]) is True
        for side in ("before_sensitive", "after_sensitive")
        for i in range(len(path) + 1)
    )


def unknown(value):
    if isinstance(value, dict):
        return any(map(unknown, value.values()))
    if isinstance(value, list):
        return any(map(unknown, value))
    return value is True


def changed(change, path):
    before, after, was, now = (
        at(change.get(k), path) for k in ("before", "after", "before_unknown", "after_unknown")
    )
    return not equal(before, after) or (not equal(was, now) and (unknown(was) or unknown(now)))


@dataclass
class Node:
    key: str | int | None
    op: str = ""
    value: str = ""
    children: list | None = None
    array: bool = False
    replace: bool = False


def display(change, path, value, pending):
    # A whole object can become unknown while just one old field is sensitive.
    if masked(change, path):
        return SENSITIVE
    if pending is True:
        return PENDING
    if isinstance(value, dict):
        fields = (
            f"{quote(k)}: {display(change, path + [k], v, at(pending, [k]))}"
            for k, v in value.items()
        )
        return "{" + ", ".join(fields) + "}"
    if isinstance(value, list):
        return (
            "["
            + ", ".join(
                display(change, path + [i], v, at(pending, [i])) for i, v in enumerate(value)
            )
            + "]"
        )
    return quote(value)


def diff(change, path):
    old, new, was, now = (
        at(change.get(k), path) for k in ("before", "after", "before_unknown", "after_unknown")
    )
    op = "+" if old is None and was is not True else "-" if new is None and now is not True else "~"
    key = path[-1] if path else None
    node = Node(key, op, replace=path in (change.get("replace_paths") or []))
    if masked(change, path):
        node.value = SENSITIVE
        return [node]
    containers = [v for v in (old, new, was, now) if isinstance(v, (list, dict))]
    # Different shapes have no shared paths. Sanitize each side independently.
    if (
        old is not None
        and new is not None
        and type(old) != type(new)
        and any(isinstance(v, (list, dict)) for v in (old, new))
    ):
        return diff(dict(change, after=None, after_unknown=None), path) + diff(
            dict(change, before=None, before_unknown=None), path
        )
    if was is not True and now is not True and any(containers):
        node.array = isinstance(containers[0], list)
        node.children = []
        keys = set().union(*(range(len(v)) if isinstance(v, list) else v for v in containers))
        # A missing map key and an explicit null both resolve to None.
        membership = (
            old.keys() ^ new.keys() if isinstance(old, dict) and isinstance(new, dict) else set()
        )
        for k in sorted(keys):
            unchanged = not changed(change, path + [k])
            if unchanged and k not in membership:
                continue
            children = diff(change, path + [k])
            if unchanged:
                children[0].op = "+" if k in new else "-"
            node.children.extend(children)
    else:
        start = display(change, path, old, was)
        end = display(change, path, new, now)
        node.value = end if op == "+" or start == end else f"{start} -> {end}"
    return [node]
