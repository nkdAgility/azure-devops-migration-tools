"""Starts one of the workflow's hook scripts without the user's PowerShell profile.

Spec Kit starts a `ps:` script as `pwsh -File`, which loads the profile first: one that hangs holds every hook to its time
limit, and Spec Kit then blocks the tool call or drops the operator's message. This runs `pwsh -NoProfile` instead, with
the same input, output and exit code.
Usage: hook.py <script beside this file> <seconds>. Out of time, guard.ps1 blocks (2) and every other hook lets go (0).
"""
import shutil
import subprocess
import sys
from pathlib import Path


def main():
    script, seconds = sys.argv[1], int(sys.argv[2])
    late = 2 if script == "guard.ps1" else 0
    shell = shutil.which("pwsh") or shutil.which("powershell")
    if not shell:
        print(f"{script}: PowerShell was not found", file=sys.stderr)
        return late
    p = subprocess.Popen(
        [shell, "-NoProfile", "-NonInteractive", "-File", str(Path(__file__).resolve().parent / script)],
        stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    try:
        out, err = p.communicate(sys.stdin.buffer.read(), timeout=seconds)
    except subprocess.TimeoutExpired:
        # What the script started holds its output open, so all of it is stopped, not only the script.
        if sys.platform == "win32":
            subprocess.run(["taskkill", "/T", "/F", "/PID", str(p.pid)], capture_output=True)
        p.kill()
        print(f"{script}: no answer in {seconds} seconds", file=sys.stderr)
        return late
    sys.stdout.buffer.write(out)
    sys.stderr.buffer.write(err)
    sys.stdout.flush()
    sys.stderr.flush()
    return p.returncode


if __name__ == "__main__":
    sys.exit(main())
