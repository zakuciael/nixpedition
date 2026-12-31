"""Resolve OpenTofu byte ranges against the exact generated JSON and Nix metadata."""

import json
import re
import subprocess

import tree_sitter_json
import tree_sitter_nix
from tree_sitter import Language, Parser


def paths(config, span):
    if not span or span.get("filename") != "config.tf.json":
        return []
    start, end = (span.get(key, {}).get("byte") for key in ("start", "end"))
    if not isinstance(start, int) or not isinstance(end, int):
        return []
    root = Parser(Language(tree_sitter_json.language())).parse(config).root_node
    if root.has_error or len(root.named_children) != 1 or not 0 <= start < end <= len(config):
        return []

    def walk(node, path):
        # A diagnostic can cover a key, a whole object, or several siblings.
        if (
            node.type not in ("array", "object")
            or start <= node.start_byte
            and node.end_byte <= end
        ):
            yield path
            return
        for index, child in enumerate(node.named_children):
            if child.start_byte >= end or start >= child.end_byte:
                continue
            if child.type == "pair":
                name = child.child_by_field_name("key")
                key = json.loads(name.text)
                if start < name.end_byte and end > name.start_byte:
                    yield path + [key]
                    continue
                child = child.child_by_field_name("value")
            else:
                key = index
            yield from walk(child, path + [key])

    return list(walk(root.named_children[0], []))


def declaration(root, revision, pos):
    """Read only the Git blob at the reviewed revision."""
    file, line, column = pos["file"], pos["line"], pos["column"]
    if not re.fullmatch(r"[\w./-]+\.nix", file) or ".." in file or file.startswith("/"):
        return None
    if line < 1 or column < 1 or not pos["path"]:
        return None
    blob = subprocess.run(
        ["git", "--no-replace-objects", "cat-file", "blob", f"{revision}:{file}"],
        cwd=root,
        capture_output=True,
        check=False,
    )
    if blob.returncode:
        return None
    data = blob.stdout

    # Nix reports the first key of a dotted assignment, or the inherited name.
    # Match the binding itself so adjacent declarations and comments stay out.
    tree = Parser(Language(tree_sitter_nix.language())).parse(data)
    point = (line - 1, column - 1)
    node = tree.root_node.named_descendant_for_point_range(point, point)
    while node and node.type not in ("binding", "inherit", "inherit_from"):
        node = node.parent
    if not node or node.has_error:
        return None
    if node.type == "binding":
        key = node.child_by_field_name("attrpath").children_by_field_name("attr")[-1]
        if node.start_point != point:
            return None
    else:
        keys = node.child_by_field_name("attrs").children_by_field_name("attr")
        key = next((k for k in keys if k.start_point == point), None)
    name = str(pos["path"][-1]).encode()
    if not key or key.text not in (name, b'"' + name + b'"'):
        return None
    # Keep the original indentation, including whitespace inside multiline strings.
    begin = node.start_byte - node.start_point.column
    if data[begin : node.start_byte].strip():
        begin = node.start_byte
    return data[begin : node.end_byte].decode()


def location(path, records, root, revision):
    # Link only unambiguous declarations inside the checked-out revision.
    positions = records.get(tuple(path), [])
    if len(positions) != 1 or not path:
        return None
    pos = positions[0]
    file, line, column = pos["file"], pos["line"], pos["column"]
    # Unmapped object keys may come from computed values. Keep only list offsets.
    if path[: len(pos["path"])] != pos["path"] or any(
        not isinstance(k, int) for k in path[len(pos["path"]) :]
    ):
        return None
    if any(isinstance(k, str) and not re.fullmatch(r"[\w-]+", k) for k in path):
        return None
    snippet = declaration(root, revision, pos)
    if snippet is None:
        return None
    filename = file.rsplit("/", 1)[-1]
    label = "".join(f"[{k}]" if isinstance(k, int) else "." + k for k in path).lstrip(".")
    link = f"https://github.com/zakuciael/nixpedition/blob/{revision}/{file}#L{line}"
    title = f'[{filename}:{line}:{column}]({link} "{file}")'
    if pos["path"] != path:
        title += " (enclosing declaration)"

    return title, label, snippet
