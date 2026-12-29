"""The parts of the product a work item touches: every file it has changed since it started, in every pull request, merged
or not. A merged pull request is found by the item its text names ('Refs #12', which open-pr.ps1 writes). Used by the
architecture gate and by the blind review's inputs, so no agent chooses what a check covers.

  python3 item_parts.py <repo folder> <item> <commit>     prints them, one line for each folder
"""
import re
import subprocess
import sys


def git(root, *args):
    out = subprocess.run(["git", "-c", "core.quotepath=false", "-C", str(root), *args], capture_output=True, text=True, encoding="utf-8")
    return out.stdout.splitlines() if out.returncode == 0 else []


def changed(root, a, b):
    return set(git(root, "diff", "--name-only", a, b))


def parts(root, item, head):
    """The files, as they are named at that commit. What the sync writes is not the item's."""
    main = ["origin/main"] if git(root, "rev-parse", "-q", "--verify", "origin/main") else []
    named = rf"^(refs?|close[sd]?|fix(e[sd])?|resolve[sd]?) *:? +#{item}([^0-9]|$)"
    found = set(git(root, "diff", "--name-only", f"origin/main...{head}")) if main else set()
    for c in git(root, "log", "--format=%H", "-E", "-i", f"--grep={named}", head, *main):
        found |= changed(root, f"{c}^1", c)
    here = set(git(root, "ls-tree", "-r", "--name-only", head))
    return sorted(f for f in found & here if not re.match(r"\.specify/|\.[^/]+/skills/speckit-", f))


def listed(files):
    """One line for each folder, with the files in it."""
    folders = {}
    for f in files:
        folder, _, name = f.rpartition("/")
        folders.setdefault(folder + "/" if folder else "./", []).append(name)
    return [f"- {d}: {', '.join(names)}" for d, names in sorted(folders.items())]


if __name__ == "__main__":
    sys.stdout.reconfigure(encoding="utf-8")
    print("\n".join(listed(parts(*sys.argv[1:4]))))
