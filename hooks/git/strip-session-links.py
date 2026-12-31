#!/usr/bin/env python3
"""Drop Claude session trailers and links from a commit message file, in place.

Everything else stays byte for byte. Never fails the commit: any error leaves the file as it was,
and so does a message that would end up empty (git would abort the commit).
"""
import re
import sys

TRAILER = re.compile(rb"(?i)^claude-session:")
LINK = re.compile(rb"(?i)(?<![\w./-])(?:(?:https?:)?//)?(?:www\.)?claude\.ai/code/session[\w/?=&%#-]*")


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
    with open(path, "rb") as handle:
        old = handle.read()
    new = strip(old)
    if new == old or not any(l.strip() and not l.startswith(b"#") for l in new.splitlines()):
        return
    with open(path, "wb") as handle:
        handle.write(new)


if __name__ == "__main__":
    try:
        main(sys.argv[1])
    except Exception:
        pass
