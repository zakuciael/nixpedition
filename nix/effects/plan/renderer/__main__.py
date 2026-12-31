"""Read a private saved-plan snapshot on stdin. Only emit a complete review."""

import argparse
import json
import sys
from decimal import Decimal
from pathlib import Path

from changes import PlanError
from comment import render


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--head", required=True)
    parser.add_argument("--cli", type=Path)
    args = parser.parse_args()
    plan = json.load(sys.stdin, parse_float=Decimal)
    text = render(
        plan,
        args.head,
        cli=args.cli.read_text() if args.cli else "",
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
