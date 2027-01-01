#!/usr/bin/env python3
"""Pre-wake filter for mailbox rows, task notifications and swarm nudges (stdlib only).
Call pre_wake_filter() before any wake. dry_run defaults ON: it returns the planned
Decision/wakes without calling send or touching state. Pass dry_run=False and
send=<callable(Wake)->bool> to apply state only after each send succeeds.
State: last_seq[mailbox], delivered[mailbox]=[seq], seen_branch[owner][branch]=sig,
seen_task[session]=[id], last_wake_ts[session], pending[session]=[entry],
wakes_last_hour[session]=[ts]."""
import copy
import math
import time
from dataclasses import dataclass, field
from datetime import datetime, timezone

LAUNCHER = "claude-launcher"
HUMAN = {"operator", "human", "user"}
RECEIPTS = {"RECEIPT", "COMPLETED", "DONE"}
CAPS = ("wake_cap", "usage_limit", "plan_usage_high")
BLOCKS = ("BLOCKER", "ESCALATION", "USAGE_LIMIT", "USAGE_BLOCK", "PLAN_USAGE", "PLAN_BLOCK",
          "METER_BLOCK", "METER BLOCK", "STALLED_BUS", "STALLED-BUS", "DEAD_OWNER", "DEAD-OWNER",
          "FAILED_GATE", "FAILED-GATE", "GATE_FAIL")
KEYS = ("last_seq", "delivered", "seen_branch", "seen_task", "last_wake_ts", "pending", "wakes_last_hour")
SESSION_KEYS = ("session", "session_name", "named_session")
WINDOW, MAX_PENDING, MAX_HOUR = 600, 20, 2


@dataclass
class Wake:
    kind: str
    session: str
    owner: str | None = None
    rows: list = field(default_factory=list)
    branches: list = field(default_factory=list)
    task_ids: list = field(default_factory=list)
    cursor_to: int | None = None
    reason: str = ""
    dry_run: bool = True


@dataclass
class Decision:
    action: str
    reason: str = ""
    wakes: list = field(default_factory=list)
    report_to: str | None = None
    dry_run: bool = True
    pending: bool = False


def new_state(): return {k: {} for k in KEYS}
def _ints(v):
    return [x for x in _items(v) if isinstance(x, int) and not isinstance(x, bool)]
def _stamps(v):
    out = []
    for x in _items(v):
        t = _stamp(x)
        if t is not None: out.append(t)
    return out
def _entry_state(e):
    e = dict(e)
    human = e.get("wake_kind") == "human"  # human rows may be plain strings
    e["rows"] = [r for r in _items(e.get("rows")) if human or isinstance(r, dict)]
    # an id whose row was lost is dropped too, so the task can be queued again
    e["task_ids"] = [x for x in _items(e.get("task_ids")) if x is not None and x in [r.get("task_id") for r in e["rows"] if isinstance(r, dict)]]
    e["branches"] = [b for b in _items(e.get("branches"))
                     if isinstance(b, dict) and isinstance(b.get("branch"), str) and "signature" in b]
    return e
def _state(s):
    if not isinstance(s, dict): s = {}
    for k in KEYS:
        if not isinstance(s.get(k), dict): s[k] = {}
    seq = {}
    for m, v in s["last_seq"].items():
        if isinstance(m, str) and isinstance(v, int) and not isinstance(v, bool): seq[m] = v
    s["last_seq"] = seq
    s["delivered"] = {m: _ints(v) for m, v in s["delivered"].items() if isinstance(m, str)}
    sb = {}
    for m, v in s["seen_branch"].items():
        if isinstance(m, str) and isinstance(v, (dict, list, tuple, set, str)): sb[m] = v
    s["seen_branch"] = sb
    st = {}
    for m, v in s["seen_task"].items():
        if isinstance(m, str): st[m] = [x for x in _items(v) if x is not None]
    s["seen_task"] = st
    lw = {}
    for m, v in s["last_wake_ts"].items():
        if isinstance(m, str):
            t = _stamp(v)
            if t is not None: lw[m] = t
    s["last_wake_ts"] = lw
    pend = {}
    for m, v in s["pending"].items():
        if isinstance(m, str): pend[m] = [_entry_state(e) for e in _items(v) if isinstance(e, dict)]
    s["pending"] = pend
    wh = {}
    for m, v in s["wakes_last_hour"].items():
        if isinstance(m, str): wh[m] = _stamps(v)
    s["wakes_last_hour"] = wh
    return s
def _items(v):
    if isinstance(v, (str, bytes, dict)) or v is None: return []
    try: return list(v)
    except TypeError: return []
def _strings(v): return {x for x in _items(v) if isinstance(x, str)}
def _ids(v): return {x for x in _items(v) if isinstance(x, (str, int, float)) and not isinstance(x, bool)}
def _seq(row):
    v = row.get("sequence", row.get("seq"))
    return v if isinstance(v, int) and not isinstance(v, bool) else None
def _kind(row): return str(row.get("kind", "")).strip().upper()
def _skip(why, dry_run): return Decision("skip", why, [], dry_run=dry_run)
def _pend(why, dry_run): return Decision("pending", why, [], dry_run=dry_run, pending=True)


def _stamp(v):
    if isinstance(v, bool): return None
    if isinstance(v, (int, float)):
        try: f = float(v)
        except OverflowError: return None
        return f if math.isfinite(f) else None
    if isinstance(v, str) and v.isascii() and v.replace(".", "", 1).isdigit():
        try: f = float(v)
        except (ValueError, OverflowError): return None
        return f if math.isfinite(f) else None
    return None


def _iso_epoch(v):
    if not isinstance(v, str): return None
    s = v.strip()
    if not s: return None
    if s[-1] in "Zz": s = s[:-1] + "+00:00"
    try: d = datetime.fromisoformat(s)
    except (ValueError, TypeError): return None
    if d.tzinfo is None: d = d.replace(tzinfo=timezone.utc)
    try: return d.timestamp()
    except (OverflowError, OSError, ValueError): return None


def _acked(row, now):
    if isinstance(row.get("acked"), bool): return row["acked"]
    vals = [row.get(k) for k in ("acked_at", "acknowledged_at")]
    stamps = []
    for v in vals:
        s = _stamp(v)
        if s is None: s = _iso_epoch(v)
        if s is not None: stamps.append(s)
    if stamps: return min(stamps) <= now
    return any(v is True for v in vals) or bool(row.get("acknowledged"))


def _urgent(row, open_asks):
    kind, sender = _kind(row), str(row.get("sender", "")).strip().lower()
    human = sender in HUMAN or row.get("operator") or row.get("direct_human")
    if row.get("direct_human") or kind in ("HUMAN", "DIRECT", "USER"): return "human_turn"
    if human and kind in ("QUESTION", "ASK", "ASKS"): return "operator_question"
    if row.get("needs_verdict") or (kind in ("ASK", "ASKS") and row.get("needs_verdict", True)): return "ask_verdict"
    blob = " ".join([kind] + [str(row.get(k, "")).upper() for k in ("alert_type", "reason", "category", "summary", "text")]
                    + [str(t).upper() for t in _items(row.get("tags"))])
    if any(w in blob for w in BLOCKS) or row.get("blocker") or row.get("escalation"): return "blocker"
    if row.get("failed_gate") or row.get("gate_failed"): return "failed_gate"
    closes = any(row.get(k) for k in ("closes_ask", "closes", "ack_closes", "closes_row", "ack_would_close"))
    if kind in RECEIPTS or kind.startswith("RECEIPT"):
        refs = {v for k in ("ask_id", "open_ask_id", "fleet_task_id", "references", "closes_ask")
                if isinstance((v := row.get(k)), (str, int, float)) and not isinstance(v, bool) and v}
        if open_asks: refs = {r for r in refs if str(r) in {str(a) for a in open_asks}}
        if refs or closes: return "closing_receipt"
    return "closing_receipt" if closes else None


def _pass_row(row):
    kind = str(row.get("kind", "")).strip().upper().replace("-", "_")
    if kind == "DECISION_REQUEST": return True
    return any(isinstance(row.get(k), str) and row[k].strip() for k in SESSION_KEYS)


def _owner_err(req, registry):
    owner, session, mailbox = req.get("owner"), req.get("session"), req.get("mailbox")
    reg = registry if isinstance(registry, dict) else {}
    expected = req.get("registry_owner")
    if expected is None and reg and isinstance(mailbox, str) and mailbox in reg: expected = reg[mailbox]
    if not isinstance(owner, str) or not owner or not isinstance(session, str) or not session:
        return "no_live_owner_wake_only"
    if not isinstance(mailbox, str) or not mailbox: return "no_live_owner_wake_only"
    if expected and expected != owner: return "owner_mismatch"
    if req.get("recipient") and req["recipient"] not in (session, owner, mailbox): return "owner_mismatch"
    return None


def _caps(req, hard_caps): return sorted((_strings(req.get("hard_caps")) | _strings(hard_caps)) & set(CAPS))
def _entry(work, session, wake_kind, **match):
    return next((e for e in work["pending"].get(session, []) if e.get("wake_kind") == wake_kind
                 and all(e.get(k) == v for k, v in match.items())), None)
def _new(work, session, entry):
    work["pending"].setdefault(session, []).append(entry)
    return entry
def _drop(work, session, entry):
    items = work["pending"].get(session, [])
    if entry in items: items.remove(entry)
    if session in work["pending"] and not items: work["pending"].pop(session, None)
def _row_is(row, rows):
    seq = _seq(row)
    if seq is not None: return any(_seq(r) == seq for r in rows)
    return row in rows
def _add_row(work, session, mailbox, owner, row):
    entry = _entry(work, session, "mailbox", mailbox=mailbox) or _new(
        work, session, {"wake_kind": "mailbox", "mailbox": mailbox, "owner": owner, "rows": []})
    seq = _seq(row)
    if seq is not None:
        for i, existing in enumerate(entry["rows"]):
            if _seq(existing) == seq:
                entry["rows"][i] = row
                return entry
    elif row in entry["rows"]:
        return entry
    entry["rows"].append(row)
    return entry
def _queue_rows(work, session, mailbox, owner, rows):
    for row in rows: _add_row(work, session, mailbox, owner, row)
def _block(caps, work, session, now):
    if caps: return caps[0]
    recent = [t for t in work["wakes_last_hour"].get(session, []) if t > now - 3600]
    work["wakes_last_hour"][session] = recent
    return "wake_cap" if len(recent) >= MAX_HOUR else None
def _record(work, session, now):
    work["last_wake_ts"][session] = now
    work["wakes_last_hour"].setdefault(session, []).append(now)
def _finish(wake, dry_run, send, commit):
    wake.dry_run = bool(dry_run)
    if not dry_run and not send(wake): return False
    commit()
    return True


def _advance_floor(floor, handled, pending):
    if not handled: return floor
    start = min(handled | pending) if floor == 0 else floor + 1
    cur, seq = floor, start
    while seq in handled:
        cur = seq
        seq += 1
    return max(floor, cur)
def _next_floor(work, session, mailbox, sent_rows, extra_handled=()):
    sent = [s for r in sent_rows for s in [_seq(r)] if s is not None]
    handled = set(work["delivered"].get(mailbox) or ()) | set(sent) | {s for s in extra_handled if s is not None}
    left = {s for e in work["pending"].get(session, []) if e.get("wake_kind") == "mailbox"
            and e.get("mailbox") == mailbox for r in e.get("rows", []) if not _row_is(r, sent_rows)
            for s in [_seq(r)] if s is not None}
    return _advance_floor(work["last_seq"].get(mailbox, 0), handled, left)
def _mcommit(work, session, mailbox, sent_rows, now, extra_handled=()):
    for e in list(work["pending"].get(session, [])):
        if e.get("wake_kind") == "mailbox" and e.get("mailbox") == mailbox:
            e["rows"] = [r for r in e.get("rows", []) if not _row_is(r, sent_rows)]
            if not e["rows"]: _drop(work, session, e)
    sent = [s for r in sent_rows for s in [_seq(r)] if s is not None]
    delivered = set(work["delivered"].get(mailbox) or ()) | set(sent)
    handled = delivered | {s for s in extra_handled if s is not None}
    left = {s for e in work["pending"].get(session, []) if e.get("wake_kind") == "mailbox"
            and e.get("mailbox") == mailbox for r in e.get("rows", []) for s in [_seq(r)] if s is not None}
    floor = _advance_floor(work["last_seq"].get(mailbox, 0), handled, left)
    work["last_seq"][mailbox] = floor
    work["delivered"][mailbox] = sorted(s for s in delivered if s > floor)
    _record(work, session, now)
    return floor


def pre_wake_filter(request, state=None, *, now=None, dry_run=True, send=None, landed=(),
                    registry=None, open_asks=None, hard_caps=()):
    now = time.time() if now is None else now
    if not dry_run and send is None: raise ValueError("send callback required when dry_run=False")
    work = _state(copy.deepcopy(new_state() if state is None else state) if dry_run else (new_state() if state is None else state))
    req = request if isinstance(request, dict) else {}
    kind = str(req.get("kind") or req.get("type") or "mailbox").lower().replace("_", "-")
    caps, launcher = _caps(req, hard_caps), req.get("launcher", LAUNCHER)
    if kind in ("human", "direct-human", "direct"): return _human(req, work, now, dry_run, send, caps, launcher)
    if kind == "nudge": return _nudge(req, work, now, dry_run, send, caps, landed, registry, launcher)
    if kind in ("task", "task-notification"): return _task(req, work, now, dry_run, send, caps, launcher)
    return _mailbox(req, work, now, dry_run, send, caps, registry, open_asks, launcher)


def _same_row(r, a):
    keys = ("acked", "acked_at", "acknowledged_at", "acknowledged")
    rs = {k: v for k, v in r.items() if k not in keys}
    as_ = {k: v for k, v in a.items() if k not in keys}
    return rs == as_


def _prune_acked(work, session, box, rows, now):
    entry = _entry(work, session, "mailbox", mailbox=box)
    if not entry: return
    by_seq = {_seq(r): r for r in rows if _seq(r) is not None}
    acked_now = [r for r in rows if _acked(r, now)]
    keep = []
    for r in entry.get("rows", []):
        seq = _seq(r)
        if seq is not None:
            cur = by_seq.get(seq)
            if cur is not None and _acked(cur, now): continue
        elif any(_same_row(r, a) for a in acked_now): continue
        if not _acked(r, now): keep.append(r)
    entry["rows"] = keep
    if not keep: _drop(work, session, entry)


def _mailbox(req, work, now, dry_run, send, caps, registry, open_asks, launcher):
    err = _owner_err(req, registry)
    if err: return Decision("report", err, [], launcher, dry_run)
    box, owner, session = req["mailbox"], req["owner"], req["session"]
    rows = [r for r in _items(req.get("rows")) if isinstance(r, dict)]
    if not rows and _seq(req) is not None: rows = [dict(req)]
    _prune_acked(work, session, box, rows, now)
    open_asks = _ids(open_asks) or _ids(req.get("open_asks")) or _ids(work.get("open_asks"))
    last_seq = work["last_seq"].get(box, 0)
    acked_seqs = {_seq(r) for r in rows if _acked(r, now) and _seq(r) is not None}
    if acked_seqs:
        work["delivered"][box] = sorted(s for s in set(work["delivered"].get(box) or ()) | acked_seqs
                                        if s > last_seq)
    delivered = set(work["delivered"].get(box) or ())
    live = [r for r in rows if not _acked(r, now)]
    queued = _entry(work, session, "mailbox", mailbox=box)
    pending_before = bool(queued and queued.get("rows"))
    if rows and not live and not pending_before: return _skip("all_acked", dry_run)
    fresh = [r for r in live if _seq(r) is None or (_seq(r) > last_seq and _seq(r) not in delivered)]
    if rows and not fresh and not pending_before: return _skip("already_delivered", dry_run)
    retry = [r for r in (queued or {}).get("rows", []) if _pass_row(r) and not _acked(r, now) and not _row_is(r, fresh)]
    classified = [(r, _urgent(r, open_asks), _pass_row(r)) for r in fresh + retry]
    normal = [r for r, why, bypass in classified if not why and not bypass]
    immediate = [(r, why, bypass) for r, why, bypass in classified if why]
    immediate.extend((r, "always_pass", True) for r, why, bypass in classified if bypass and not why)
    immediate.sort(key=lambda item: (_seq(item[0]) is None, _seq(item[0]) if _seq(item[0]) is not None else 0))
    _queue_rows(work, session, box, owner, normal)
    wakes = []
    def commit(wake, sent_rows):
        wake.cursor_to = _mcommit(work, session, box, sent_rows, now, acked_seqs)
    for r, why, bypass in immediate:
        if not bypass and _block(caps, work, session, now):
            _queue_rows(work, session, box, owner, [r])
            continue
        wake = Wake("mailbox", session, owner=owner, rows=[r],
                    cursor_to=_next_floor(work, session, box, [r], acked_seqs), reason=why)
        if _finish(wake, dry_run, send, lambda wake=wake, r=r: commit(wake, [r])): wakes.append(wake)
        else: _queue_rows(work, session, box, owner, [r])
    entry = _entry(work, session, "mailbox", mailbox=box)
    pending_rows = sorted(entry["rows"], key=lambda r: (_seq(r) is None, _seq(r))) if entry else []
    if entry and not pending_rows: _drop(work, session, entry)
    if not pending_rows:
        return Decision("wake", "", wakes, dry_run=dry_run) if wakes else _skip("nothing_to_send", dry_run)
    last = work["last_wake_ts"].get(session)
    if last is not None and now - last < WINDOW and len(pending_rows) <= MAX_PENDING:
        return Decision("wake", "", wakes, dry_run=dry_run, pending=True) if wakes else _pend("coalesced", dry_run)
    blocked = _block(caps, work, session, now)
    if blocked:
        return (Decision("wake", "", wakes, dry_run=dry_run, pending=True) if wakes
                else Decision("suppressed", blocked, [], dry_run=dry_run, pending=True))
    wake = Wake("mailbox", session, owner=owner, rows=pending_rows,
                cursor_to=_next_floor(work, session, box, pending_rows, acked_seqs), reason="mailbox_batch")
    if not _finish(wake, dry_run, send, lambda wake=wake: commit(wake, pending_rows)):
        return Decision("pending", "send_failed", wakes, dry_run=dry_run, pending=True)
    wakes.append(wake)
    return Decision("wake", "", wakes, dry_run=dry_run, pending=bool(wakes[:-1]))


def _task(req, work, now, dry_run, send, caps, launcher):
    session, owner, task_id = req.get("session"), req.get("owner"), req.get("task_id")
    if not isinstance(session, str) or not session or not isinstance(owner, str) or not owner:
        return Decision("report", "no_live_owner_wake_only", [], launcher, dry_run)
    if req.get("registry_owner") and req["registry_owner"] != owner:
        return Decision("report", "owner_mismatch", [], launcher, dry_run)
    if req.get("recipient") and req["recipient"] not in (session, owner):
        return Decision("report", "owner_mismatch", [], launcher, dry_run)
    if task_id is not None and task_id in work["seen_task"].get(session, []): return _skip("duplicate_task_id", dry_run)
    entry = _entry(work, session, "task")
    queued = bool(entry and task_id is not None and task_id in entry["task_ids"])
    if entry is None: entry = _new(work, session, {"wake_kind": "task", "owner": owner, "task_ids": [], "rows": []})
    if not queued:
        if task_id is not None: entry["task_ids"].append(task_id)
        entry["rows"].append(dict(req))
    last = work["last_wake_ts"].get(session)
    if last is not None and now - last < WINDOW and len(entry["rows"]) <= MAX_PENDING: return _pend("coalesced", dry_run)
    blocked = _block(caps, work, session, now)
    if blocked: return Decision("suppressed", blocked, [], dry_run=dry_run, pending=True)
    wake = Wake("task", session, owner=owner, rows=list(entry["rows"]), task_ids=list(entry["task_ids"]), reason="task_notification")
    ids = list(entry["task_ids"])
    def commit():
        for tid in ids:
            if tid not in work["seen_task"].setdefault(session, []): work["seen_task"][session].append(tid)
        _drop(work, session, entry)
        _record(work, session, now)
    return Decision("wake", "", [wake], dry_run=dry_run) if _finish(wake, dry_run, send, commit) else _pend("send_failed", dry_run)


def _seen(work, owner, branch, signature):
    seen = work["seen_branch"].get(owner)
    if seen is None: return False
    return (branch in seen and seen[branch] == signature) if isinstance(seen, dict) else branch in seen


def _nudge(req, work, now, dry_run, send, caps, landed, registry, launcher):
    owner, session = req.get("owner"), req.get("session") or req.get("owner")
    if not isinstance(owner, str) or not owner or not isinstance(session, str) or not session:
        return Decision("report", "no_live_owner_wake_only", [], launcher, dry_run)
    reg = registry if isinstance(registry, dict) else {}
    expected = req.get("registry_owner") or reg.get(owner)
    if expected and expected != owner: return Decision("report", "owner_mismatch", [], launcher, dry_run)
    if req.get("recipient") and req["recipient"] not in (session, owner):
        return Decision("report", "owner_mismatch", [], launcher, dry_run)
    landed_set = _strings(landed) | _strings(req.get("landed")) | _strings(work.get("landed"))
    entry = _entry(work, session, "nudge", owner=owner)
    candidates = {b["branch"]: b["signature"] for b in (entry or {}).get("branches", []) if isinstance(b, dict) and "branch" in b}
    raw_branches = _items(req.get("branches"))
    for item in raw_branches:
        if isinstance(item, dict): name, sig = item.get("branch") or item.get("name"), item.get("signature", item.get("sig", ""))
        else: name, sig = item, ""
        if isinstance(name, str) and name: candidates[name] = sig
    kept = {b: s for b, s in candidates.items() if b not in landed_set and not _seen(work, owner, b, s)}
    branches = [{"branch": b, "signature": s} for b, s in kept.items()]
    if entry:
        entry["branches"] = branches
        if not branches: _drop(work, session, entry)
    if not branches:
        reason = "already_nudged"
        if raw_branches and all(
                isinstance(n := (b.get("branch") if isinstance(b, dict) else b), str) and n in landed_set
                for b in raw_branches):
            reason = "all_landed"
        return _skip(reason, dry_run)
    if entry is None: entry = _new(work, session, {"wake_kind": "nudge", "owner": owner, "branches": branches})
    blocked = _block(caps, work, session, now)
    if blocked: return Decision("suppressed", blocked, [], dry_run=dry_run, pending=True)
    wake = Wake("nudge", session, owner=owner, branches=branches, reason="nudge")
    def commit():
        seen = work["seen_branch"].get(owner)
        if not isinstance(seen, dict): seen = work["seen_branch"][owner] = {}
        for item in branches: seen[item["branch"]] = item["signature"]
        _drop(work, session, entry)
        _record(work, session, now)
    return Decision("wake", "", [wake], dry_run=dry_run) if _finish(wake, dry_run, send, commit) else _pend("send_failed", dry_run)


def _human(req, work, now, dry_run, send, caps, launcher):
    session, owner = req.get("session"), req.get("owner")
    if not isinstance(session, str) or not session:
        return Decision("report", "no_live_owner_wake_only", [], launcher, dry_run)
    if req.get("registry_owner") and owner and req["registry_owner"] != owner:
        return Decision("report", "owner_mismatch", [], launcher, dry_run)
    if req.get("recipient") and req["recipient"] not in (session, owner):
        return Decision("report", "owner_mismatch", [], launcher, dry_run)
    entry = _entry(work, session, "human") or _new(work, session, {"wake_kind": "human", "owner": owner, "rows": []})
    rows = _items(req.get("rows"))
    entry["rows"].extend(rows if rows else [req])
    blocked = _block(caps, work, session, now)
    if blocked: return Decision("suppressed", blocked, [], dry_run=dry_run, pending=True)
    wake = Wake("human", session, owner=owner, rows=list(entry["rows"]), reason="direct_human")
    def commit():
        _drop(work, session, entry)
        _record(work, session, now)
    return Decision("wake", "", [wake], dry_run=dry_run) if _finish(wake, dry_run, send, commit) else _pend("send_failed", dry_run)
