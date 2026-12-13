# 0020 — Proof of Work evidence: agent-captured in the run loop, workspace-scoped lifetime, PR attachment via template placeholder

## Status

Accepted (2026-12-11). Iteration 1 (this ADR's scope: the storage seam,
the `evidence add`/proof-status CLI and API, lifecycle wiring) is
implemented. Iteration 2 (browser-capture tooling, the execute-prompt
instruction, the Review tab's Proof section) and iteration 3 (PR
attachment via an `{{evidence}}` template placeholder) are designed but
not yet built.

## Context

A reviewer checking an agent's work today has three sources: the diff,
the agent's own review, and the live preview. None of them show *the
agent demonstrating* that a user-visible change works — the reviewer
has to click through the preview themselves or trust the diff reads
correctly. The product brief ("Proof of Work in the Review step") asks
for a fourth, optional source: screenshots or short screen recordings
the agent captures of its own work, at the end of an execute run,
while its container is still warm.

Three product decisions were fixed going in (not open for revision by
this ADR):

- Evidence is optional and best-effort — it never blocks a task, and
  there is no required gate.
- Only the latest run's evidence is ever valid — no history across
  runs, and it is replaced wholesale when a task goes back for rework.
- Evidence must live outside the git worktree, so it can never end up
  in a commit, and must stay distinguishable from human-provided task
  files (`FrontSeat.Images`).

A fourth constraint emerged during reconciliation against the
codebase: browser automation needs process isolation `LocalSubprocess`
has no story for, and container execution (ADR-0009) is already the
one licensed feature (`:container_execution_env`). Evidence capture is
therefore scoped to container-executed tasks only
(`task.target == :repo and task.execution_env == :container`) — a
technical constraint that happens to put the whole feature behind the
same license gate as container execution itself.

## Decision

- **Evidence is a new, parallel storage seam — `FrontSeat.Evidence`,
  `FrontSeat.EvidenceStore` — not a repurposing of `FrontSeat.Images`.**
  Images are human-uploaded, Planning-only, and staged *into* the
  workspace for the agent to read; evidence is agent-produced, run-only,
  and must stay *outside* the workspace so it is never committed. A
  shared `kind` column on one table would have blurred that distinction
  at the one layer (the filesystem) where it has to hold absolutely;
  two separate storage roots (`evidence_storage_path` next to but never
  inside `image_storage_path`) keep it structural rather than
  convention-based.
- **`Evidence.Attachment` has a direct `task_id` FK, not a join table.**
  `FrontSeat.Images.Image`/`TaskImage` split ownership into a join row
  specifically to avoid a polymorphic owner column on an otherwise
  ownerless `Image`. Evidence only ever belongs to the one task that
  produced it, so that indirection buys nothing here.
- **`proof_status`/`proof_reason` live directly on `tasks`**, written
  only by `FrontSeat.Tasks.set_proof_status/3`, never in a human
  changeset — the same rule `pr_url` already follows, because only the
  latest run's status is ever valid, same as the evidence rows
  themselves.
- **One reset point, `Evidence.clear_task_evidence/1`, for both
  evidence and proof status**, called at every execute dispatch (fresh
  run and rework re-dispatch alike — this is what makes "replaced on
  rework" true with no special-cased call site) and at every teardown
  path (cancel, reject, approve, abandon). An hourly Oban worker is a
  safety net for whatever a crash mid-teardown missed, not the primary
  path.
- **A stateless, self-verifying per-run credential (`Phoenix.Token`),
  not a human personal access token.** The agent's own CLI calls back
  into FrontSeat mid-run to register evidence — a capability nothing in
  the runtime had before (no MCP tools are registered, ADR confirmed at
  `lib/front_seat/agent_driver/acp.ex`). A DB-backed, revocable token
  would mirror `FrontSeat.Accounts.ApiToken`, but a run has no identity
  worth persisting past its own lifetime. The new `/api/v1/runs/*`
  routes run through their own pipeline, not `FrontSeatWeb.ApiAuth` —
  this credential carries no `Scope` and must not be subject to
  `:api_access` licensing.
- **The token binds to a run, not just a task.** `task.target`/
  `task.execution_env` — what `Evidence.capturable?/2` alone checks —
  are static for the task's whole life, so a token keyed only on
  `task_id` would go on authorizing writes through Review, Done, and
  even a *later, unrelated* run of the same task (rework, retry) until
  its own `max_age` ran out. `FrontSeat.Evidence.start_run/1` mints a
  fresh `task.evidence_run_id` at every dispatch and
  `clear_task_evidence/1` nulls it at every teardown;
  `FrontSeat.Evidence.RunToken` embeds it, and `FrontSeatWeb.RunAuth`
  checks it against the task's *current* `evidence_run_id` **and**
  `run_state == :executing` on every call — so a stale or leaked token
  stops working the moment either the run ends or a different one
  starts, not only after `max_age`.
- **The container reaches FrontSeat by reusing
  `FrontSeat.PreviewGateway.Address`'s docker-bridge-gateway
  detection, lifted into a shared `FrontSeat.Executor.BridgeGateway`.**
  That module already solves the mirror-image problem (FrontSeat
  dialing *into* a task container's published preview port); the same
  bridge address works in reverse by ordinary docker networking
  symmetry. `FrontSeat.Evidence.CallbackAddress` pairs it with the
  app's own listen port (`app_port`, sourced from `PORT` — not
  `URL_PORT`, which only matters to an externally advertised reverse
  proxy).
- **The agent CLI (`cli/frontseat-cli`) gets `evidence add` and
  `evidence set-status`, not a new tool.** Its existing config
  resolution already treats `FRONTSEAT_URL`/`FRONTSEAT_TOKEN` env vars
  as the highest-priority source, so injecting the run credential that
  way needed no change to how the CLI finds its instance — only new
  subcommands. This follows ADR-0018's standing decision against an
  MCP-server surface.

## Rejected alternatives

- **Replaying agent-written scripts.** Letting FrontSeat itself re-run
  a script the agent wrote would turn evidence into a second,
  unsandboxed execution path with its own failure modes, for a feature
  that is explicitly best-effort. The agent capturing evidence inside
  its own already-sandboxed run is strictly simpler.
- **A human-defined proof plan.** The brief is explicit that the agent
  derives what to show from the task's existing description/spec/diff;
  a dedicated human field would duplicate information that already
  exists (and the refinement step stays optional either way).
- **An evidence git branch.** Storing evidence as commits would put it
  inside the one place the fixed constraint says it must never be —
  the repository history — and would need its own cleanup lifecycle
  independent of the task's.
- **Keeping evidence beyond workspace teardown.** The brief scopes
  durability to "while the workspace exists, plus whatever a PR
  attachment preserves" (iteration 3). Anything longer would need its
  own retention policy this feature doesn't need.

## Consequences

- **Video-duration enforcement (~60s cap) is a minimal, read-only EBML
  reader (`FrontSeat.Evidence.WebmDuration`), not `ffprobe`.** Shelling
  out would add a new system dependency; this reads only
  `\\Segment\\Info\\{TimecodeScale,Duration}`, walking past whatever
  else it finds (`SeekHead`, `Tracks`, ...) by each element's own
  declared size, and handles `Segment` itself being written with an
  *unknown* size — the common case for streamed encoders, browser
  `MediaRecorder` output included. Any WebM it cannot confidently read
  a duration from is rejected (`:duration_unknown`) rather than let
  through unchecked — consistent with the byte-size cap
  (`evidence_max_bytes`, kept under GitHub's ~10MB free-tier video
  attachment limit) being a hard gate, not a best-effort one.
- **The global multipart/JSON body size limit went up** (Plug.Parsers'
  `length`, `lib/front_seat_web/endpoint.ex`, 8MB default → 12MB — just
  enough headroom over `evidence_max_bytes`'s 9MB for multipart
  boundary/header overhead, deliberately not raised further) to admit
  an evidence upload. Plug has no per-pipeline scoping once the body
  starts parsing, so this raises the ceiling for every endpoint, not
  only `/api/v1/runs/evidence` — acceptable on a self-hosted,
  authenticated app.
- **A license that lapses mid-run stops new evidence/status writes
  immediately** (`FrontSeatWeb.RunAuth` re-checks
  `Evidence.capturable?/2` on every call), even though the run itself
  keeps executing — consistent with the project's rule that a gated
  feature is checked at the authoritative server-side action, not only
  at the point a token was issued.
- **Iteration 2 and 3 build on this seam without changing it**: the
  execute-prompt instruction and Review tab read what this iteration
  stores; the `{{evidence}}` PR placeholder attaches what this
  iteration keeps on disk, then the uploaded forge URLs become the only
  part of this feature that outlives teardown.
