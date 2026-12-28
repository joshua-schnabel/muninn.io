"""Select the highest release by SemVer precedence from v-prefixed tags on stdin."""

import argparse
import re
import sys


def precedence(version):
    match = re.fullmatch(
        r"(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)"
        r"(?:-([0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*))?"
        r"(?:\+[0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*)?",
        version,
    )
    if not match:
        raise SystemExit("Invalid release version")
    major, minor, patch, pre = match.groups()
    # Numeric identifiers precede text. A final release outranks all its
    # prereleases. Build metadata never breaks a tie.
    identifiers = []
    for part in pre.split(".") if pre else []:
        if part.isdigit():
            if len(part) > 1 and part.startswith("0"):
                raise SystemExit("Leading zero in numeric prerelease identifier")
            identifiers.append((0, int(part)))
        else:
            identifiers.append((1, part))
    return int(major), int(minor), int(patch), pre is None, identifiers


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--check", help="require a strictly newer release")
    mode.add_argument("--include", help="also consider the changelog version")
    args = parser.parse_args()
    versions = [line.rstrip("\n").removeprefix("v") for line in sys.stdin if line.strip()]
    if args.include:
        versions.append(args.include)
    latest = max(versions, key=precedence, default=None)
    if args.check is not None:
        candidate = precedence(args.check)
        # The same version is published verbatim and with a -dev suffix.
        if "+" in args.check or len(args.check + "-dev") > 128:
            raise SystemExit("Release version cannot be used as an image tag")
        if latest and candidate <= precedence(latest):
            raise SystemExit(f"Version {args.check} must be newer than {latest}")
    else:
        print(latest or "")


if __name__ == "__main__":
    main()
