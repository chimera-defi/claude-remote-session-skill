#!/usr/bin/env python3
"""cf2 now --claims [--limit N] [--file F]: compact claim index of claudefolio-2 NOW.md.

Prints one row per bold-lead claim: NOW.md:line, section path, claim label and a short gist.
Env: CF2_NOW (explicit NOW.md path) or CF2_ROOT (claudefolio-2 checkout, default ~/workspace/claudefolio-2).
"""
import os, re, signal, stat, sys

signal.signal(signal.SIGPIPE, signal.SIG_DFL)


def usage(code=2):
    msg = "usage: cf2 now --claims [--limit N] [--file F]"
    print(msg, file=sys.stderr if code else sys.stdout)
    raise SystemExit(code)


def parse_limit(v):
    try:
        if not re.fullmatch(r"[0-9]+", v):
            return None
        return int(v)
    except ValueError:
        return None


def main(argv):
    if not argv or argv[0] in ("-h", "--help"):
        usage(0 if argv else 2)
    if argv[0] != "now":
        usage()
    claims = False
    limit = 20
    path = None
    i = 1
    while i < len(argv):
        a = argv[i]
        if a == "--claims":
            claims = True
            i += 1
        elif a == "--limit":
            if i + 1 >= len(argv):
                print("cf2: --limit needs a number", file=sys.stderr)
                return 2
            v = argv[i + 1]
            i += 2
            limit = parse_limit(v)
            if limit is None:
                print(f"cf2: bad --limit: {v}", file=sys.stderr)
                return 2
        elif a.startswith("--limit="):
            v = a.split("=", 1)[1]
            i += 1
            limit = parse_limit(v)
            if limit is None:
                print(f"cf2: bad --limit: {v}", file=sys.stderr)
                return 2
        elif a == "--file":
            if i + 1 >= len(argv):
                print("cf2: --file needs a path", file=sys.stderr)
                return 2
            path = argv[i + 1]
            i += 2
        elif a.startswith("--file="):
            path = a.split("=", 1)[1]
            i += 1
        elif a in ("-h", "--help"):
            usage(0)
        else:
            print(f"cf2: unknown argument: {a}", file=sys.stderr)
            return 2
    if not claims:
        usage()
    if path is None:
        path = os.environ.get("CF2_NOW")
    if path is None:
        root = os.environ.get("CF2_ROOT") or os.path.join(os.path.expanduser("~"), "workspace", "claudefolio-2")
        path = os.path.join(os.path.expanduser(root), "NOW.md")
        if not os.path.exists(path) and os.path.exists("NOW.md"):
            path = "NOW.md"
    path = os.path.expanduser(path)
    try:
        fd = os.open(path, os.O_RDONLY | getattr(os, "O_NONBLOCK", 0))
    except OSError as e:
        print(f"cf2: cannot read {path}: {e.strerror or e}", file=sys.stderr)
        return 1
    try:
        st = os.fstat(fd)
    except OSError as e:
        os.close(fd)
        print(f"cf2: cannot read {path}: {e.strerror or e}", file=sys.stderr)
        return 1
    if not stat.S_ISREG(st.st_mode):
        os.close(fd)
        print(f"cf2: not a regular file: {path}", file=sys.stderr)
        return 1
    try:
        with os.fdopen(fd, encoding="utf-8", errors="replace") as f:
            lines = f.read().splitlines()
    except MemoryError:
        print(f"cf2: {path} is too large to read", file=sys.stderr)
        return 1
    except OSError as e:
        print(f"cf2: cannot read {path}: {e.strerror or e}", file=sys.stderr)
        return 1
    section, sub = "", ""
    rows = []
    fence = False
    for n, line in enumerate(lines, 1):
        if line.lstrip().startswith("```"):
            fence = not fence
            continue
        if fence:
            continue
        h = re.match(r"^(#{1,3})\s+(.*?)(?:\s+#+)?\s*$", line)
        if h:
            level, title = len(h.group(1)), h.group(2).strip()
            if level == 1:
                section, sub = "", ""
            elif level == 2:
                section, sub = title, ""
            else:
                sub = title
        else:
            m = re.match(r"^\s*[-*]\s+\*\*(.+?)\*\*(.*)$", line)
            if not m:
                continue
            label = m.group(1).strip().rstrip(".").strip()
            rest = re.sub(r"^[.:;,\s-]+", "", m.group(2).strip())
            gist = " ".join(rest.split())
            if len(label) > 60:
                label = label[:57] + "..."
            if len(gist) > 60:
                gist = gist[:57] + "..."
            sec = " / ".join(p for p in (section, sub) if p)
            rows.append((n, sec, label, gist))
    base = os.path.basename(path)
    for n, sec, label, gist in rows[:limit]:
        cols = [f"{base}:{n}", sec, label]
        if gist:
            cols.append(gist)
        print("\t".join(cols))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
