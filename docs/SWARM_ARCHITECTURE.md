# Swarm architecture and plan to ship it in CRSS

Status: design note. The swarm currently lives beside the launcher ledger; this describes
how it works, how it relates to the delegate skill, the routing and survival designs, and
the sequence for moving it into CRSS.

## 1. How the swarm works today

- One host service owns a flat state directory: `queue/`, `taken/`, `done/`, `out/`,
  `work/`, `STATUS.tsv`, `landed.txt`, `STUCK.md`, plus small helper scripts and timers.
- Briefs are markdown files in `queue/`. Header lines name `cwd`, `lane` (`any` or a
  lane), and optional `where`, `run`, `collect`, `paths`, `model`; the remaining text is
  the task. Briefs are added by the `swarm add` CLI, which validates and caps size.
- A single Python process (`run.py`) starts one worker thread per configured lane slot.
  Each lane has a tool, model, gateway, privacy tier, cap and time limit loaded from a
  JSON routing file at service start. Total concurrent jobs, start spacing and host
  load limits also come from that file.
- Lane workers take the oldest eligible brief. Eligibility checks the requested lane,
  privacy tier against the repo's public/safe/private classification, per-repo
  serialization (one work brief per repo unless sandboxed), review-only lanes, and
  whether the lane has already been tried for that task.
- Git briefs get a worktree under `work/<id>` and branch `lane/<id>-swarm`; the live
  checkout is never touched. Non-git folders run in place.
- Each job runs under `nice`/`ionice` and a per-job memory cgroup scope, with thread and
  build concurrency caps in the environment. The lane command is provider-specific:
  OpenCode, Devin, Grok or SubQ, with the brief plus worktree, time-limit, Python and
  test instructions appended.
- While a job runs, the runner polls its process and snapshots worktree HEAD, dirty paths
  and mtimes. Recent work extends the deadline inside a hard limit. A timeout, OOM,
  failure, rate limit, quota response or provider outage becomes an outcome row rather
  than a silent kill.
- Failures commit dirty work as WIP, write a `<id>-cont` brief pointing at the branch
  and worktree, and requeue on another lane. Failures are tracked per base id; after
  four lanes a brief is marked `stuck` and appended to `STUCK.md`. Quota responses pause
  the whole gateway with exponential backoff; provider outages pause the gateway and
  return the brief unchanged. Devin free-model rate limits retry the same job after the
  reset delay.
- Successful receipts count commits and dirty files. Non-review jobs enqueue an `rv-<id>`
  review brief; `rv` briefs are restricted to small diffs or read-only work and prefer a
  different model family. New commits get a canonical `Co-Authored-By` trailer for the
  lane and model actually used; `STATUS.tsv` records the model id.
- `where: sandbox` briefs run in a Devin cloud sandbox instead of on the host. Sandbox
  errors retry on a fresh sandbox, own-code errors may requeue once, and a sandbox job
  never falls back to the host unless the brief says `sandbox-or-local`.
- Graceful stop (`SIGTERM`/`SIGINT`) saves WIP for every live job, queues continuations,
  kills process groups and exits. On startup, briefs left in `taken/` are recovered:
  dirty or committed worktrees become continuations, untouched briefs return to queue.
- Helper timers cover tick/parking/refill, landing readiness and nudging; lane
  benchmarks and meter files inform caps and Devin pauses. `swarm` is one CLI over the
  same files for status, add, caps, model, drain/resume, doctor, land, nudge and tick.

## 2. Relationship to the delegate skill

The delegate skill is the human- and orchestrator-facing policy: which task goes to
which lane or model, the quota ladder, stop rules for provider errors, review rules,
sandbox and Devin recipes, and the warning to judge output rather than price. The swarm
is the unattended execution engine for that policy: it turns lane commands, model ids,
privacy tiers, caps, failure fallbacks and review generation into queued, retried jobs
with worktrees and receipts.

The overlap is intentional, but it is currently split across prose and code:

- Lanes, models, costs, privacy tiers, fallback ladders (`kinds`), quota stops and
  schedule limits exist in both the skill/staffing prose and the routing file or runner
  constants. The runner reads lanes and schedule but does not yet use `kinds` to pick or
  escalate a lane.
- The skill carries knowledge the swarm does not encode: per-kind ladders and quality
  expectations, provider quota pools and floors, hard stop on the first 429/503, model
  escalation after a failed check, DispatchBench evidence and "unlisted models are not
  cleared", user-facing taste rules, second-opinion rules, and specialized commands
  outside the queue (media models, Colab, direct Codex/Gemini/Claude lanes).
- The swarm knows things the skill does not: worktree and WIP recovery, per-repo
  serialization, attempt ceilings, sandbox retry ladders, commit trailers, review
  generation, lane health parking and meter-driven pauses.
- The skill treats the swarm as an opaque sink for Devin and sandbox jobs; it cannot
  inspect or edit the swarm's queue policy. Its prose drifts from the routing file
  because the routing file is not the generated source of truth for the skill.
- The skill assumes a specific host's staffing file and quotas. A shipped CRSS version
  needs a portable per-user config; the skill should point at CRSS's generated routing
  summary rather than restating host ladders.

The target is one machine-readable policy (the routing file) owned by the user, with the
delegate skill and generated docs reading from it and the runner consuming the same
ladders and quota rules.

## 3. Single per-user routing config design

- One file per user: `$CRSS_HOME/routing.json` (`CRSS_HOME` defaults to the CRSS config
  directory). Tests and migration may set `SWARM_ROUTING` to an explicit file, but normal
  operation has exactly one path and loader. Missing or invalid config stops the swarm
  with a clear error; there are no code defaults.
- The real file lives in the user's host overlay, not in the public repo. The repo ships
  `examples/crss-overlay/routing.example.json` with placeholder paths and emails and a
  checked schema test; private repo names, host folders and real trailers stay in the
  overlay. Credentials never appear in the file; lanes name the gateway/tool and the
  runner reads keys from its existing secret/environment convention.
- Top-level sections are lanes, kinds, repos, quota, schedule, sandbox, tick and limits.
  Lanes define tool, model, gateway, privacy tier, cap, time limit, cost note and commit
  trailer (including per-model trailers for Devin). Kinds are ordered fallback ladders;
  the runner must consume the kind ladder as the single source for default lane choice
  and retry order instead of its current lane-any logic. Repos classify workspace,
  public, safe, private, shared and extra-private paths; a public-only lane (privacy
  `public` or `safe`) refuses anything outside the allowed lists.
- Quota describes gateway meter sources, stop percentages, pause and backoff bounds, and
  which lanes are never parked. Schedule and limits hold total concurrency, per-lane
  ramp step, spacing, poll interval, soft/hard timeouts, progress window, memory cap and
  load gates. Sandbox holds the host repo and run timeout. Tick holds refill/park
  thresholds and Devin stop percentage.
- The loader validates types, required keys, privacy values, known lane references in
  kinds, absolute repo paths and non-empty model/tool fields before the service starts.
  CLI mutations (`crss swarm caps`, `model`, add) write atomically, keep a backup, run
  the same validation, and trigger a graceful service restart when asked.
- Generated documentation and the delegate skill's routing summary are derived from the
  file (a checked doc generator or schema test), so adding a lane is one edit in the
  user's config. The swarm status output should show the active config path and a hash so
  drift is visible.
- Config changes take effect at the next graceful restart; the service never hot-reloads
  half a file. Validation failures keep the previous service state and print the exact
  bad key.

## 4. Restart, timeout and code-change survival design

- State is authoritative on disk: a brief is pending in `queue/`, owned in `taken/`,
  parked in `done/`, or referenced by a continuation in `queue/<id>-cont.md`. The runner
  must hold a single-instance lock so two services cannot consume the same queue.
- Graceful stop (`SIGTERM`/`SIGINT`, used by restarts and code changes): stop taking new
  briefs, WIP-commit every live worktree, write a continuation with branch, worktree and
  original brief, move the original brief to `done/`, kill each job's process group and
  exit zero. The service unit gets a stop timeout long enough for these commits and uses
  mixed kill mode so children are signalled together.
- Hard kill, crash or reboot: startup runs recovery before any worker starts. Every brief
  in `taken/` is inspected: if its worktree has a WIP/new commit or uncommitted changes,
  those are committed and a continuation is queued; if the worktree is untouched, the
  brief returns to `queue/`; original files move to `done/` only when a continuation
  exists. Recovery is idempotent and must tolerate a worktree removed by the user.
- Timeouts: each lane has a soft limit and the config has an absolute hard limit. While
  worktree activity changes inside the progress window, the deadline extends up to the
  hard limit; otherwise the job is stopped. Timeout, OOM and non-quota failures WIP-commit
  and requeue as a continuation on a lane not yet tried. Quota pauses the gateway and
  outage returns the brief unchanged without marking the lane tried; rate-limit retries
  stay on the same lane.
- Attempts must survive restarts: persist the per-base-id set of tried lanes (for example
  in a small append-only ledger or by deriving it from dated `STATUS.tsv` rows) so a
  crash loop cannot exceed the four-attempt ceiling or repeat the same lane forever.
  Continuation ids must not lose their base id, and `stuck` rows are written once with the
  last error and attempt list.
- Code changes are ordinary graceful restarts. Edit and validate code or config, restart
  the service; live jobs save WIP and continue after the new process recovers. There is no
  in-process hot reload, so every job runs under one code version and one config version.
  A failed new version can be rolled back by restoring the previous file and restarting
  again, with continuations resuming from committed WIP.
- Survival must be proved without providers: a stub lane that edits a file and commits
  exercises SIGTERM mid-job, hard-kill recovery, timeout continuation, quota pause,
  privacy refusal, cap enforcement and attempt ceiling. The public repo's leak test and
  the host denylist test run against the moved code.

## 5. Ship inside CRSS

### File list and line budget

Production code target is about 530 lines (hard ceiling 600); tests, config data and docs
are listed separately.

| File | Role | Budget |
|---|---|---|
| `swarm/run.py` | runner: take, worktree, run, outcomes, recovery, workers | 330 |
| `swarm/routing.py` | strict per-user config loader and validator | 35 |
| `swarm/trailer.py` | canonical commit trailer rewriting | 25 |
| `swarm/sandbox.py` | Devin sandbox job wrapper, unchanged in spirit | 60 |
| `scripts/crss-swarm.py` | CLI: status, add, caps, model, drain/resume, doctor, tick/land/nudge hooks | 65 |
| `scripts/crss.sh` | thin `crss swarm ...` dispatch | +10 |
| `systemd/crss-swarm.service`, tick service/timer | service and helper timers | 25 |
| `examples/crss-overlay/routing.example.json` | portable template, data not code | existing |
| `examples/crss-overlay/README.md`, `README.md`, `SKILL.md` | config, deploy table, quickstart, generated routing pointer | docs |
| `tests/test-swarm.sh` | stub-lane acceptance and survival suite | test |
| `tests/test-routing-example.sh` | schema/consistency test for the example | test |
| `docs/SWARM_ARCHITECTURE.md` | this design note | docs |

State moves under a configurable CRSS state directory (with an environment override so
the host can keep its existing state folder); host paths, secret file names and private
repo lists are removed from code. The host overlay supplies `$CRSS_HOME/routing.json` and
the private denylist; systemd units in the repo are installed by the documented deploy
path. Helper scripts that remain host-only stay outside CRSS; the runner depends on none
of them for a job, only the CLI's optional tick/land/nudge verbs.

### Five atomic steps (one swarm brief each)

1. **Routing loader and template.** Add `swarm/routing.py` with the strict schema and
   fail-closed errors, update the example config to include every section the runner
   reads, and extend the example/schema test. No runner behavior change.
2. **Move runner and helpers into the repo.** Move `run.py`, `trailer.py` and
   `sandbox.py` into `swarm/`, replace host literals with `$CRSS_STATE`/config values,
   give `STATUS.tsv` a date column while keeping old-row readers working, persist the
   tried-lane ledger, and point systemd units at the new entrypoint. Keep the existing
   queue state readable through the state override.
3. **Survival hardening with stub-lane tests.** Add the stub lane and tests for graceful
   SIGTERM continuation, hard-kill startup recovery, timeout continuation and attempt
   ceiling; fix any gaps in `on_term`, recovery and stale-worktree handling. Run the
   narrowest relevant test plus the leak test.
4. **CRSS CLI and service integration.** Add `scripts/crss-swarm.py` and the `crss swarm`
   verb for status/add/caps/model/drain/resume/doctor and optional tick/land/nudge, wire
   atomic config validation and graceful restart, add systemd units and update the deploy
   table and docs with the routing example quickstart.
5. **Privacy, quota and end-to-end acceptance.** Complete the stub-lane suite for privacy
   refusals, lane caps, quota pause/backoff, outage requeue and review chaining from queue
   through worktree to commit and ready; update `tests/test-routing-example.sh`, run the
   public leak test and the host denylist check, and record any deferred host-only helper
   in the PR body.

Each step is independently mergeable, keeps the queue format compatible with the previous
step, has one narrow test as its finish line, and can be run as one brief under about
twenty minutes.

Branch: `lane/plan-swarm-architecture-543-1217-swarm`
