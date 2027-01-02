"""Validate saved plans before interpreting an empty diff as a successful review."""

import re


class PlanError(Exception):
    """Only raise with a fixed, public message. Never include a plan value."""


def equal(left, right):
    # JSON booleans and numbers are distinct even though True == 1 in Python.
    if type(left) is not type(right):
        return False
    if isinstance(left, dict):
        return left.keys() == right.keys() and all(equal(v, right[k]) for k, v in left.items())
    if isinstance(left, list):
        return len(left) == len(right) and all(equal(a, b) for a, b in zip(left, right))
    return left == right


def action(item):
    change = item["change"]
    actions = change["actions"]
    if item.get("mode") == "output":
        if actions == ["no-op"]:
            return None
        if actions not in (["create"], ["update"], ["delete"]):
            raise PlanError("Unknown output action")
        return "output"
    match actions:
        case ["create", "delete" | "forget"] | ["delete" | "forget", "create"]:
            return "replace"
        case ["no-op"]:
            if item.get("previous_address"):
                return "move"
            return "import" if change.get("importing") is not None else None
        case ["create" | "update" | "delete" | "read" | "forget"]:
            return actions[0]
        case _:
            raise PlanError("Unknown resource action")


def parse(plan):
    if not (
        isinstance(plan, dict)
        and re.fullmatch(r"1\.[0-9]+", plan.get("format_version", ""))
        and plan.get("errored") is False
        and (plan.get("complete") is None or plan["complete"] is True)
        and plan.get("deferred_changes") in (None, [])
        and isinstance(plan.get("planned_values"), dict)
        and (plan.get("resource_changes") is None or isinstance(plan["resource_changes"], list))
        and (plan.get("output_changes") is None or isinstance(plan["output_changes"], dict))
    ):
        raise PlanError("Expected a complete saved plan")
    items = list(plan.get("resource_changes") or [])
    for name, change in (plan.get("output_changes") or {}).items():
        items.append({"mode": "output", "type": "output", "name": name, "change": change})
    return [dict(item, action=action(item)) for item in items]
