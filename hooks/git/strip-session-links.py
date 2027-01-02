#!/usr/bin/env python3
"""Drop Claude session trailers and links from a commit message file, in place.

Everything else stays byte for byte. Never fails the commit: any error leaves the file as it was,
and so does a message that would end up empty (git would abort the commit).
"""
import os
import re
import stat
import subprocess
import sys

TRAILER = re.compile(rb"(?i)^claude-session:")
LINK = re.compile(rb"(?i)(?<![\w./-])(-)?(?:(?:https?:)?//)?(?:www\.)?claude\.ai/code/session[\w/?=&%#:%-]*(?:\.[\w/?=&%#:%-]+)*")


def comment_prefix():
    for key in ("core.commentString", "core.commentChar"):
        try:
            out = subprocess.run(
                ["git", "config", "--get", key],
                stdout=subprocess.PIPE,
                stderr=subprocess.DEVNULL,
                timeout=2,
            ).stdout.rstrip(b"\n")
        except Exception:
            continue
        if out and out != b"auto":
            return out
    return b"#"


def strip(message):
    kept = []
    for line in message.splitlines(keepends=True):
        if TRAILER.match(line):
            continue
        cut = LINK.sub(b"", line)
        if cut != line and not cut.strip():
            continue
        kept.append(cut)
    return b"".join(kept)


def main(path):
    fd = os.open(path, os.O_RDWR | os.O_NOFOLLOW)
    with os.fdopen(fd, "r+b") as handle:
        if not stat.S_ISREG(os.fstat(fd).st_mode):
            return
        old = handle.read()
        new = strip(old)
        if new == old:
            return
        prefix = comment_prefix()
        if not any(l.strip() and not l.startswith(prefix) for l in new.splitlines()):
            return
        handle.seek(0)
        handle.write(new)
        handle.truncate()


if __name__ == "__main__":
    try:
        main(sys.argv[1])
    except Exception:
        pass
