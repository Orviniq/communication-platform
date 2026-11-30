"""Select CI jobs from both sides of renames and deletions."""

import os
import subprocess
import sys


def affected(paths):
    backend = frontend = False
    for path in paths:
        if (
            path in {"API_CHANGES.md", "CLIENT_WORK.md", "backend/openapi.json"}
            or path.startswith(
                ("docs/client/", "docs/security/", "frontend/docs/contracts/")
            )
            or path.startswith("backend/")
            and path.endswith("/API.md")
        ):
            return True, True
        if path.startswith("backend/"):
            backend = True
        elif path.startswith("frontend/"):
            frontend = True
        elif (
            path in {"README.md", "LICENSE"}
            or path.startswith(".github/ISSUE_TEMPLATE/")
            or path.startswith(".github/")
            and path.endswith(".md")
        ):
            continue
        else:
            # Shared policy, CI itself, and unclassified files get both suites.
            return True, True
    return backend, frontend


if __name__ == "__main__":
    base, head = sys.argv[1:]
    if not base or not base.strip("0"):
        selected = (True, True)
    else:
        diff = subprocess.check_output(
            ["git", "diff", "--no-renames", "--name-only", "-z", base, head, "--"]
        )
        selected = (
            affected(map(os.fsdecode, diff.rstrip(b"\0").split(b"\0")))
            if diff
            else (False, False)
        )
    for component, enabled in zip(("backend", "frontend"), selected, strict=True):
        print(f"{component}={str(enabled).lower()}")
