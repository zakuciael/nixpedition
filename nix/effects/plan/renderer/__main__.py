"""Read a private saved-plan snapshot on stdin. Only emit a complete review."""

import argparse
import json
import sys
from decimal import Decimal
from pathlib import Path

from changes import PlanError
from comment import render


def load(path):
    return json.loads(path.read_bytes(), parse_float=Decimal) if path else {}


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--head", required=True)
    parser.add_argument("--cli", type=Path)
    parser.add_argument("--preview", choices=("", "full", "current"), default="")
    parser.add_argument("--stack", type=Path)
    parser.add_argument("--pr", type=int)
    parser.add_argument("--previous", type=int)
    parser.add_argument("--parent", type=Path)
    args = parser.parse_args()
    parent = load(args.parent) if args.parent else None
    if args.preview == "current":
        if args.previous is None or not isinstance(parent, dict):
            raise PlanError("Missing parent plan")
    elif args.previous is not None or args.parent:
        raise PlanError("Unexpected parent plan")
    plan = json.load(sys.stdin, parse_float=Decimal)
    text = render(
        plan,
        args.head,
        cli=args.cli.read_text() if args.cli else "",
        preview=args.preview,
        pr=args.pr,
        stack=load(args.stack),
        previous=args.previous,
        parent=parent,
    )
    print(text)


if __name__ == "__main__":
    try:
        main()
    except PlanError as error:
        # Use the same diagnostic envelope as OpenTofu. Never echo parser exceptions.
        diagnostic = {"severity": "error", "summary": str(error)}
        print(json.dumps({"type": "diagnostic", "diagnostic": diagnostic}), file=sys.stderr)
        sys.exit(1)
    except (
        ValueError,
        KeyError,
        TypeError,
        AttributeError,
        OSError,
        ArithmeticError,
        RecursionError,
    ):
        sys.exit(1)
