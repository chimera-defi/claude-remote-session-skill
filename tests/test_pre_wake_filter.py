#!/usr/bin/env python3
"""Unit tests for the pre-wake filter (stdlib only)."""
import copy, inspect, pathlib, sys
sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1] / "scripts"))
import pre_wake_filter as pwf

NOW = 1000.0
def row(seq, **kw): return {"sequence": seq, **kw}
def req(rows, **kw): return {"kind": "mailbox", "mailbox": "box", "owner": "owner-a", "session": "s1", "rows": rows, **kw}
def nudge(*names, sig="r1"): return {"kind": "nudge", "owner": "owner-a", "session": "s1",
                                     "branches": [{"branch": n, "signature": sig} for n in names]}
def tick(state, request, now, ok=True, **kw):
    sent = []
    def send(wake):
        sent.append(wake)
        return ok() if callable(ok) else ok
    return pwf.pre_wake_filter(request, state, now=now, dry_run=False, send=send, **kw), sent
def test_01_ten_rows_one_wake():
    state = pwf.new_state()
    dec, sent = tick(state, req([row(i) for i in range(1, 11)]), NOW)
    assert dec.action == "wake" and len(dec.wakes) == 1 and len(dec.wakes[0].rows) == 10 and len(sent) == 1
    assert inspect.signature(pwf.pre_wake_filter).parameters["dry_run"].default is True
    shadow = pwf.new_state()
    dry = pwf.pre_wake_filter(req([row(1)]), shadow, now=NOW)
    assert dry.dry_run and dry.wakes[0].dry_run and shadow["last_seq"] == {} and shadow["pending"] == {}
def test_02_acked_before_tick_no_wake_no_cursor():
    state = pwf.new_state(); state["last_seq"]["box"] = 2
    dec, sent = tick(state, req([row(5, acked_at=900)]), NOW)
    assert dec.action == "skip" and not dec.wakes and not sent and state["last_seq"]["box"] == 2
def test_03_seq_inside_last_seq_no_wakes():
    state = pwf.new_state(); state["last_seq"]["box"] = 10
    dec, sent = tick(state, req([row(i) for i in range(6, 11)]), NOW)
    assert dec.action == "skip" and not dec.wakes and not sent and state["last_seq"]["box"] == 10
def test_04_same_task_id_once():
    state = pwf.new_state(); task = {"kind": "task", "session": "s1", "owner": "owner-a", "task_id": "T-1"}
    dec1, sent1 = tick(state, task, NOW); dec2, sent2 = tick(state, task, NOW)
    assert dec1.action == "wake" and len(sent1) == 1 and dec2.reason == "duplicate_task_id" and not sent2
def test_05_nudge_same_branches_twice():
    state = pwf.new_state(); dec1, sent1 = tick(state, nudge("a", "b"), NOW); dec2, sent2 = tick(state, nudge("a", "b"), NOW)
    assert dec1.action == "wake" and {b["branch"] for b in sent1[0].branches} == {"a", "b"} and not dec2.wakes and not sent2
def test_06_nudge_names_only_new_branch():
    state = pwf.new_state(); _, sent1 = tick(state, nudge("a"), NOW); dec2, sent2 = tick(state, nudge("a", "b"), NOW)
    assert len(sent1) == 1 and dec2.action == "wake" and [b["branch"] for b in sent2[0].branches] == ["b"]
def test_07_branch_in_landed_no_nudge():
    dec, sent = tick(pwf.new_state(), nudge("landed-one"), NOW, landed={"landed-one"})
    assert dec.action == "skip" and dec.reason == "all_landed" and not dec.wakes and not sent
def test_08_operator_question_in_window_immediate():
    state = pwf.new_state(); state["last_wake_ts"]["s1"] = NOW - 100
    dec, sent = tick(state, req([row(5, kind="QUESTION", sender="operator")]), NOW)
    assert dec.action == "wake" and len(sent) == 1 and sent[0].reason == "operator_question"
    assert [r["sequence"] for r in sent[0].rows] == [5]
def test_09_blocker_escalation_in_window_immediate():
    for kind in ("BLOCKER", "ESCALATION"):
        state = pwf.new_state(); state["last_wake_ts"]["s1"] = NOW - 100
        dec, sent = tick(state, req([row(5, kind=kind)]), NOW)
        assert dec.action == "wake" and len(sent) == 1 and sent[0].reason == "blocker"
def test_10_closing_receipts_one_wake_per_row():
    state = pwf.new_state(); state["last_wake_ts"]["s1"] = NOW - 100
    rows = [row(5, kind="RECEIPT", ask_id="ASK-1"), row(6, kind="COMPLETED", ask_id="ASK-2")]
    dec, sent = tick(state, req(rows, open_asks={"ASK-1", "ASK-2"}), NOW)
    assert dec.action == "wake" and len(sent) == 2 and all(w.reason == "closing_receipt" and len(w.rows) == 1 for w in sent)
    assert sorted(w.rows[0]["sequence"] for w in sent) == [5, 6]
def test_11_mailbox_no_live_owner_reports_only():
    dec, sent = tick(pwf.new_state(), req([row(5)], owner=None, session=None), NOW)
    assert dec.action == "report" and dec.reason == "no_live_owner_wake_only" and dec.report_to == "claude-launcher"
    assert not dec.wakes and not sent
    dec2, sent2 = tick(pwf.new_state(), req([row(5)], owner="stranger"), NOW, registry={"box": "owner-a"})
    assert dec2.action == "report" and dec2.reason == "owner_mismatch" and not sent2
def test_12_third_wake_in_hour_suppressed_to_pending():
    state = pwf.new_state(); _, s1 = tick(state, req([row(1)]), 1000); _, s2 = tick(state, req([row(2)]), 1700)
    dec3, s3 = tick(state, req([row(3)]), 2400)
    assert len(s1) == 1 and len(s2) == 1 and not s3 and dec3.action == "suppressed" and dec3.reason == "wake_cap"
    assert [r["sequence"] for e in state["pending"]["s1"] for r in e["rows"]] == [3]
    dec4, s4 = tick(state, req([row(3)]), 4800)
    assert dec4.action == "wake" and [r["sequence"] for r in s4[0].rows] == [3] and state["last_seq"]["box"] == 3
    capstate = pwf.new_state()
    dec5, s5 = tick(capstate, req([row(9)]), 9000, hard_caps=("usage_limit",))
    assert dec5.action == "suppressed" and dec5.reason == "usage_limit" and not s5 and capstate["pending"]["s1"][0]["rows"][0]["sequence"] == 9
def test_13_coalesced_no_gap_cursor_after_success():
    state = pwf.new_state(); state["last_wake_ts"]["s1"] = 1000; state["last_seq"]["box"] = 4
    d1, s1 = tick(state, req([row(5)]), 1100); d2, s2 = tick(state, req([row(6), row(7)]), 1200)
    assert d1.action == "pending" and d2.action == "pending" and not s1 and not s2
    d3, s3 = tick(state, req([row(8)]), 1601, ok=False)
    assert d3.action == "pending" and not d3.wakes and state["last_seq"]["box"] == 4
    d4, s4 = tick(state, req([]), 1602)
    assert d4.action == "wake" and [r["sequence"] for r in s4[0].rows] == [5, 6, 7, 8]
    assert state["last_seq"]["box"] == 8 and "s1" not in state["pending"]
def test_14_replay_same_tick_idempotent():
    state = pwf.new_state(); request = req([row(10), row(11)])
    d1, s1 = tick(state, request, 2000); d2, s2 = tick(state, request, 2000)
    assert d1.action == "wake" and len(s1) == 1 and d2.action == "skip" and not s2
    tstate = pwf.new_state(); task = {"kind": "task", "session": "s1", "owner": "owner-a", "task_id": "T-9"}
    assert len(tick(tstate, task, 2000)[1]) == 1 and not tick(tstate, task, 2000)[1]
    nstate = pwf.new_state()
    assert len(tick(nstate, nudge("c"), 2000)[1]) == 1 and not tick(nstate, nudge("c"), 2000)[1]
def test_15_partial_ack_only_unacked_rows():
    rows = [row(1, acked=True), row(2), row(3, acknowledged_at=900), row(4)]
    dec, sent = tick(pwf.new_state(), req(rows), NOW)
    assert dec.action == "wake" and len(sent) == 1 and [r["sequence"] for r in sent[0].rows] == [2, 4]

def test_16_acked_while_pending_not_woken():
    state = pwf.new_state()
    _, s1 = tick(state, req([row(1)]), 1000)
    d2, s2 = tick(state, req([row(2)]), 1100)
    assert len(s1) == 1 and d2.action == "pending" and not s2
    dec, sent = tick(state, req([row(2, acked_at=1150)]), 1200)
    assert dec.action == "skip" and not sent and "s1" not in state["pending"]
    dec3, sent3 = tick(state, req([row(3)]), 1700)
    assert dec3.action == "wake" and [[r["sequence"] for r in w.rows] for w in sent3] == [[3]]


def test_17_pass_rows_bypass_caps_while_normal_row_stays_blocked():
    state = pwf.new_state(); state["wakes_last_hour"]["s1"] = [NOW - 1, NOW - 2]
    rows = [row(5, kind="decision_request"), row(6), row(7, session="s-other")]
    dec, sent = tick(state, req(rows), NOW, hard_caps=("usage_limit",))
    assert dec.action == "wake"
    assert [(w.reason, [r["sequence"] for r in w.rows]) for w in sent] == [
        ("always_pass", [5]), ("always_pass", [7])]
    assert [r["sequence"] for e in state["pending"]["s1"] for r in e["rows"]] == [6]


def test_18_pass_row_matches_exact_session_keys_only():
    assert pwf._pass_row({"session": "s1"}) and pwf._pass_row({"session_name": "s1"})
    assert pwf._pass_row({"kind": "decision_request"})
    for row_bad in ({"session_id": "s1"}, {"from_session": "s1"}, {"target_session": "s1"},
                    {"sessions": ["s1"]}, {"session_count": 2}, {"session": ""}, {"session": 123}):
        assert not pwf._pass_row(row_bad), row_bad
    state = pwf.new_state()
    dec, sent = tick(state, req([row(1, session_id="s1"), row(2, target_session="s1")]), NOW,
                     hard_caps=("usage_limit",))
    assert not sent and dec.action == "suppressed"
    assert [r["sequence"] for e in state["pending"]["s1"] for r in e["rows"]] == [1, 2]


def test_19_pass_row_closing_receipt_keeps_reason():
    state = pwf.new_state(); state["last_wake_ts"]["s1"] = NOW - 100
    dec, sent = tick(state, req([row(5, kind="RECEIPT", ask_id="ASK-1", session="s-other")]), NOW,
                     open_asks={"ASK-1"}, hard_caps=("usage_limit",))
    assert dec.action == "wake" and len(sent) == 1 and sent[0].reason == "closing_receipt"
    assert [r["sequence"] for r in sent[0].rows] == [5]


def test_20_pass_failure_queues_once_and_retries_cleanly():
    state = pwf.new_state(); request = req([row(5, kind="decision_request")])
    d1, _ = tick(state, request, NOW, ok=False)
    assert not d1.wakes and state["last_seq"].get("box", 0) == 0
    assert [r["sequence"] for e in state["pending"]["s1"] for r in e["rows"]] == [5]
    d2, _ = tick(state, request, NOW + 1, ok=False)
    assert not d2.wakes
    assert [r["sequence"] for e in state["pending"]["s1"] for r in e["rows"]] == [5]
    d3, s3 = tick(state, request, NOW + 2)
    assert d3.action == "wake" and [[r["sequence"] for r in w.rows] for w in s3] == [[5]]
    assert "s1" not in state["pending"] and state["last_seq"]["box"] == 5


def test_21_dry_run_pass_rows_do_not_touch_state():
    state = pwf.new_state(); snapshot = copy.deepcopy(state); calls = []
    dec = pwf.pre_wake_filter(req([row(5, kind="decision_request"), row(6)]), state, now=NOW,
                              send=lambda w: calls.append(w) or True, hard_caps=("usage_limit",))
    assert dec.dry_run and [w.reason for w in dec.wakes] == ["always_pass"]
    assert all(w.dry_run for w in dec.wakes) and not calls and state == snapshot


def test_22_pass_rows_do_not_advance_cursor_over_skipped_row():
    state = pwf.new_state()
    rows = [row(1, kind="DECISION_REQUEST"), row(2), row(3, kind="DECISION_REQUEST")]
    dec, sent = tick(state, req(rows), NOW, hard_caps=("usage_limit",))
    assert [w.reason for w in sent] == ["always_pass", "always_pass"]
    assert [w.rows[0]["sequence"] for w in sent] == [1, 3]
    assert [w.cursor_to for w in sent] == [1, 1] and state["last_seq"]["box"] == 1
    assert [r["sequence"] for e in state["pending"]["s1"] for r in e["rows"]] == [2]
    dec2, sent2 = tick(state, req([row(2)]), NOW + 3601)
    assert [[r["sequence"] for r in w.rows] for w in sent2] == [[2]]
    assert state["last_seq"]["box"] == 3 and "s1" not in state["pending"]


def test_23_acked_row_leaving_request_does_not_stall_cursor():
    state = pwf.new_state()
    tick(state, req([row(1)]), NOW)
    dec, sent = tick(state, req([row(2, acked=True)]), NOW + 50)
    assert dec.action == "skip" and not sent
    dec2, sent2 = tick(state, req([row(3), row(4), row(5)]), NOW + 700)
    assert len(sent2) == 1 and [r["sequence"] for r in sent2[0].rows] == [3, 4, 5]
    assert state["last_seq"]["box"] == 5 and state["delivered"]["box"] == []


def test_24_queued_pass_row_retry_bypasses_caps_on_empty_tick():
    state = pwf.new_state()
    d1, _ = tick(state, req([row(5, kind="decision_request")]), NOW, ok=False)
    assert not d1.wakes and [r["sequence"] for e in state["pending"]["s1"] for r in e["rows"]] == [5]
    dec, sent = tick(state, req([]), NOW + 1, hard_caps=("usage_limit",))
    assert dec.action == "wake" and [(w.reason, [r["sequence"] for r in w.rows]) for w in sent] == [("always_pass", [5])]
    assert "s1" not in state["pending"] and state["last_seq"]["box"] == 5


def test_25_pending_rows_flush_when_current_rows_are_already_handled():
    state = pwf.new_state(); state["last_wake_ts"]["s1"] = NOW - 1000; state["last_seq"]["box"] = 4
    d1, s1 = tick(state, req([row(5)]), NOW - 900)
    assert d1.action == "pending" and not s1
    assert [r["sequence"] for e in state["pending"]["s1"] for r in e["rows"]] == [5]
    d2, s2 = tick(state, req([row(4)]), NOW)
    assert d2.action == "wake" and [[r["sequence"] for r in w.rows] for w in s2] == [[5]]
    assert state["last_seq"]["box"] == 5 and "s1" not in state["pending"]
    state = pwf.new_state(); state["last_wake_ts"]["s1"] = NOW - 1000; state["last_seq"]["box"] = 4
    tick(state, req([row(5)]), NOW - 900)
    d3, s3 = tick(state, req([row(4, acked=True)]), NOW)
    assert d3.action == "wake" and [[r["sequence"] for r in w.rows] for w in s3] == [[5]]


def test_26_malformed_field_types_are_ignored():
    dec, sent = tick(pwf.new_state(), req([
        row(1, acked_at="²"), row(2, kind="RECEIPT", ask_id=["x"]), row("bad"),
    ]), NOW, hard_caps=[["usage_limit"]])
    assert dec.action == "wake" and len(sent) == 1
    assert [r["sequence"] for r in sent[0].rows] == [1, 2, "bad"]
    dec2, sent2 = tick(pwf.new_state(), req([row(1)], mailbox=["box"]), NOW)
    assert dec2.action == "report" and not sent2
    dec3, sent3 = tick(pwf.new_state(), {"kind": "task", "session": ["s"], "owner": "o", "task_id": "T"}, NOW)
    assert dec3.action == "report" and not sent3
    dec4, sent4 = tick(pwf.new_state(), nudge("b"), NOW, landed=[{"x": 1}])
    assert dec4.action == "wake" and [b["branch"] for b in sent4[0].branches] == ["b"]


def test_27_iso_acked_at_counts_as_acked():
    t0 = 1798139525.0  # just after 2026-12-24T19:12:04Z
    for key, val in (("acked_at", "2026-12-24T19:12:04Z"),
                     ("acked_at", "2026-12-24T19:12:04.123456+00:00"),
                     ("acked_at", "2026-12-24 19:12:04"),
                     ("acknowledged_at", "2026-12-24T19:12:04Z")):
        state = pwf.new_state()
        dec, sent = tick(state, req([row(5, **{key: val})]), t0)
        assert dec.action == "skip" and not sent, (key, val, dec)
    state = pwf.new_state()
    dec, sent = tick(state, req([row(5, acked_at="2030-01-01T00:00:00Z")]), t0)
    assert dec.action == "wake" and sent and [r["sequence"] for r in sent[0].rows] == [5]
    dec3, sent3 = tick(pwf.new_state(), req([row(5, acked_at="²")]), t0)
    assert dec3.action == "wake"


def test_28_malformed_state_and_pending_entries_do_not_crash():
    for state in ([], "bad", {"pending": None, "last_seq": 3}, {"delivered": "x"}):
        dec, sent = tick(state, req([row(1)]), NOW)
        assert dec.action == "wake" and len(sent) == 1, (state, dec)
    bad = {"rows": "bad", "task_ids": 7, "branches": "b"}
    asks = (("mailbox", req([row(1)])), ("nudge", nudge("b")),
            ("task", {"kind": "task", "session": "s", "owner": "o", "task_id": "T"}),
            ("human", {"kind": "human", "session": "s", "owner": "o"}))
    for kind, ask in asks:
        for junk in ({}, bad, {"rows": [1], "task_ids": [None], "branches": [{"branch": "x"}, {"branch": ["y"], "signature": ""}, 4]}):
            entry = {"wake_kind": kind, "mailbox": ask.get("mailbox"), "owner": ask["owner"], **junk}
            state = pwf.new_state()
            state["pending"] = {ask.get("session") or ask["owner"]: [entry]}
            dec, sent = tick(state, ask, NOW)
            assert dec.action == "wake" and len(sent) == 1, (kind, junk, dec)


def test_29_queued_payloads_survive_a_failed_send():
    human = {"kind": "human", "session": "s1", "owner": "owner-a", "rows": ["stop", {"text": "go"}]}
    task = {"kind": "task", "session": "s1", "owner": "owner-a", "task_id": "T"}
    task2 = {**task, "task_id": "T2"}
    # the retry never repeats the first payload, so only the queue can supply it
    for ask, retry, kept in (
            (human, {**human, "rows": ["later"]}, lambda w: w.rows == ["stop", {"text": "go"}, "later"]),
            (task, task2, lambda w: w.task_ids == ["T", "T2"] and w.rows == [task, task2]),
            (nudge("b"), nudge(), lambda w: w.branches == nudge("b")["branches"]),
            (req([row(1)]), req([]), lambda w: w.rows == [row(1)])):
        state = pwf.new_state()
        tick(state, ask, NOW, ok=False)
        dec, sent = tick(state, retry, NOW)
        assert dec.action == "wake" and kept(sent[0]), (ask, sent)


def test_30_task_id_without_its_row_is_queued_again():
    task = {"kind": "task", "session": "s1", "owner": "owner-a", "task_id": "T"}
    state = pwf.new_state()
    state["pending"] = {"s1": [{"wake_kind": "task", "owner": "owner-a", "task_ids": ["T"], "rows": "bad"}]}
    dec, sent = tick(state, task, NOW)
    assert dec.action == "wake" and sent[0].rows == [task] and sent[0].task_ids == ["T"]


def test_31_nudge_foreign_recipient_reports_only():
    ask = {**nudge("b"), "recipient": "s2"}
    dec, sent = tick(pwf.new_state(), ask, NOW)
    assert dec.action == "report" and dec.reason == "owner_mismatch" and not sent
    for recipient in ("s1", "owner-a"):
        dec, sent = tick(pwf.new_state(), {**nudge("b"), "recipient": recipient}, NOW)
        assert dec.action == "wake" and len(sent) == 1, recipient


def test_32_pending_row_updated_by_sequence_not_duplicated():
    state = pwf.new_state()
    d1, _ = tick(state, req([row(5, kind="decision_request")]), NOW, ok=False)
    dec, sent = tick(state, req([row(5, kind="decision_request", note="new")]), NOW + 1)
    assert not d1.wakes and dec.action == "wake"
    assert [[r["sequence"] for r in w.rows] for w in sent] == [[5]] and "s1" not in state["pending"]
    state = pwf.new_state(); state["last_wake_ts"]["s1"] = NOW - 100
    tick(state, req([row(6)]), NOW)
    dec, sent = tick(state, req([row(6, kind="BLOCKER")]), NOW + 10)
    assert [[r["sequence"] for r in w.rows] for w in sent] == [[6]] and "s1" not in state["pending"]


def test_33_human_foreign_recipient_or_registry_owner_reports_only():
    human = {"kind": "human", "session": "s1", "owner": "owner-a", "rows": ["stop"]}
    dec, sent = tick(pwf.new_state(), {**human, "recipient": "s2"}, NOW)
    assert dec.action == "report" and dec.reason == "owner_mismatch" and not sent
    dec, sent = tick(pwf.new_state(), {**human, "registry_owner": "owner-b"}, NOW)
    assert dec.action == "report" and dec.reason == "owner_mismatch" and not sent
    for extra in ({"recipient": "s1"}, {"recipient": "owner-a"}, {"registry_owner": "owner-a"}):
        dec, sent = tick(pwf.new_state(), {**human, **extra}, NOW)
        assert dec.action == "wake" and len(sent) == 1, extra


TESTS = [v for n, v in sorted(globals().items()) if n.startswith("test_")]
if __name__ == "__main__":
    failed = 0
    for test in TESTS:
        try:
            test()
        except Exception as exc:
            failed += 1; print(f"FAIL {test.__name__}: {exc!r}")
    if failed: raise SystemExit(f"pre-wake filter: FAIL ({failed}/{len(TESTS)})")
    print(f"pre-wake filter: PASS ({len(TESTS)}/{len(TESTS)} tests)")
