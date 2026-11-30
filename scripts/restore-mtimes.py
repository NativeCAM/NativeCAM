#!/usr/bin/env python3
# Sets each tracked file's modification time to the time of the last commit on the first-parent line that changed it.
# CI runs this after checkout so the restored SwiftPM build cache is usable: a fresh checkout gives every file a new
# time, and SwiftPM then recompiles everything. With commit times, a file whose content matches the cached build has
# the time the cached build saw and is skipped; a file that changed has a newer commit's time and is recompiled.
#
# First-parent history with -m means a merged pull request stamps its files with the merge's time, never an older
# branch commit's, so changed content can't share a time with the copy in the cache.
# Needs the full history (actions/checkout with fetch-depth: 0); in a shallow clone every file gets the newest time.
#   scripts/restore-mtimes.py
import os
import subprocess
import sys


def git(*args):
    return subprocess.run(["git", "-c", "core.quotepath=off", *args], capture_output=True, text=True, check=True).stdout


def main():
    if git("rev-parse", "--is-shallow-repository").strip() == "true":
        sys.exit("restore-mtimes: the clone is shallow; check out with fetch-depth: 0")
    pending = set(git("ls-files", "-z").split("\0")) - {""}
    total = len(pending)
    when = None
    for line in git("log", "--first-parent", "-m", "--no-renames", "--name-only", "--format=@%ct", "HEAD").splitlines():
        if line.startswith("@"):
            when = int(line[1:])
        elif line in pending:
            pending.discard(line)
            if os.path.lexists(line) and not os.path.islink(line):
                os.utime(line, (when, when))
            if not pending:
                break
    print(f"restore-mtimes: set {total - len(pending)} of {total} tracked files to their commit times")


if __name__ == "__main__":
    main()
