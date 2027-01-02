"""Compare two planned outcomes, including reversals of changes in a lower PR."""

from changes import PlanError, action, equal, parse


def instances(items):
    result = {}
    for item in items:
        if item.get("mode") == "output":
            key = ("output", item["name"], "")
        else:
            key = (
                "resource",
                item.get("previous_address") or item.get("address"),
                item.get("deposed") or "",
            )
        if not key[1] or key in result:
            raise PlanError("Ambiguous plan instance")
        result[key] = item
    return result


def outcome(item):
    change = item.get("change", {})
    actions = change.get("actions", [])
    operation = actions if len(actions) > 1 or actions == ["forget"] else None
    return [
        item.get("address"),
        operation,
        *[change.get(k) for k in ("after", "after_unknown", "after_sensitive", "importing")],
    ]


def operations(before, after, moved):
    old, new = before.get("actions"), after.get("actions")
    if not new or new == ["delete"]:
        return ["delete"]
    if new in (["forget"], ["read"]):
        return new
    # Compare outcomes. After a planned removal there is no prior instance
    # to replace, even when the cumulative plan replaces one on main.
    if not old or old in (["delete"], ["forget"]):
        return new if after.get("importing") is not None else ["create"]
    if len(new) > 1:
        return new
    if moved and equal(before.get("after"), after.get("after")):
        return ["no-op"]
    return ["update"]


def managed_state(plan):
    # OpenTofu refreshes data sources and outputs from each configuration
    # during planning. Only managed resources must share a starting point.
    values = (plan.get("prior_state") or {}).get("values", {})

    # Refresh also inserts pending imports, applies moved blocks and
    # updates dependencies from the proposed configuration.
    origins = {}
    for item in plan.get("resource_changes") or []:
        if item["change"].get("importing") is not None:
            origins[item["address"]] = None
        elif item.get("previous_address"):
            origins[item["address"]] = item["previous_address"]

    def resources(module):
        for resource in module.get("resources", []):
            address = origins.get(resource["address"], resource["address"])
            if resource["mode"] != "data" and address is not None:
                state = {
                    k: v for k, v in resource.items() if k not in ("name", "index", "depends_on")
                }
                yield dict(state, address=address)
        for child in module.get("child_modules", []):
            yield from resources(child)

    return sorted(resources(values.get("root_module", {})), key=lambda r: r["address"])


def compare(plan, items, parent):
    lower = instances(parse(parent))
    current = instances(items)
    # Each input passed parse() independently. A preview may compare an
    # engine upgrade. Only apply requires an identical runtime.
    if not equal(managed_state(plan), managed_state(parent)):
        raise PlanError("Plans have different starting states")
    for key in sorted(lower.keys() | current.keys()):
        old, new = lower.get(key, {}), current.get(key, {})
        # A read that is no longer deferred does not destroy a resource.
        if old.get("mode") == "data" and not new:
            continue
        if old and new and equal(outcome(old), outcome(new)):
            continue
        moved = old.get("address") if new and old.get("address") != new.get("address") else None
        before, after = old.get("change", {}), new.get("change", {})
        change = {
            "actions": operations(before, after, moved),
            "before": before.get("after"),
            "before_unknown": before.get("after_unknown") or {},
            "before_sensitive": before.get("after_sensitive"),
            "after": after.get("after"),
            "after_unknown": after.get("after_unknown"),
            "after_sensitive": after.get("after_sensitive"),
        }
        if not equal(before.get("importing"), after.get("importing")):
            change["importing"] = after.get("importing")
        if len(change["actions"]) > 1 and before.get("actions") != after.get("actions"):
            change["replace_paths"] = after.get("replace_paths")
        item = dict(new or old, change=change, previous_address=moved)
        canceled = len(before.get("actions", [])) > 1 and len(after.get("actions", [])) < 2
        yield dict(item, action=action(item), replacement_canceled=canceled)
