# Opensky-informed benchmark for the read-only Guide fast path

**Status:** Proposal only. Nothing here has been implemented or measured. This document does not change PLAN.md milestones or the gates in EVAL.md. It adds one benchmark for the exact, read-only Guide path on an Apple M5 Mac. The required tier runs against FixtureHost, which is the existing PLAN M1 scope. An optional second tier runs against disposable TextEdit windows, but only with separate owner approval.

**Naming:** In this document, "Apple M5" and "M3 Max" refer to processors. Milestones are written as "PLAN M1", "PLAN M2" and so on.

## 1. Purpose

We want to answer one question with evidence from our own machine: *Can IRIS outline a named control quickly and correctly, without screenshots, models, focus changes it caused itself, or side effects, and can it reliably drop stale or cancelled results?*

A passing FixtureHost result supports keeping the exact AX path as the default Guide path. A passing TextEdit result is evidence for a read-only cross-app allowlist at most. Neither result is evidence for Act, cross-app execution or autonomy.

## 2. Reference and clean-room rules

Reference: [Inside Opensky](https://saadkamal.github.io/opensky/inside-opensky/). Accessed and link verified: 2026-12-15.

We borrow a few benchmarking and interaction ideas from that public write-up. We do not borrow code. The rules:

- Use only the public write-up. Do not open, copy, vendor or translate the upstream source, prompts, assets, identifiers or test data.
- Re-express every idea in our own words and types. IRIS's names come from ARCHITECTURE.md and PLAN.md.
- Add no runtime dependency on the reference or its project, and no network call to either.
- **Its numbers are not our results.** The write-up reports self-measured figures from an M3 Max. That is a different app, workload, clock definition and machine. Do not copy those figures into our tables, targets or decisions. Any comparison stays qualitative and is labeled "external, self-reported, not comparable".

## 3. Ideas borrowed (narrowly)

| Idea | How IRIS applies it |
|---|---|
| Deterministic fast path with no screenshots | An exact AX match goes from snapshot to resolver to ring. It uses no capture, OCR, model or network. If AX data is insufficient, the path abstains. It never escalates to vision on its own. |
| Cold and warm reported separately | Three regimes: process-cold, target-cold and warm (§6). They are never averaged together. |
| Explicit clock boundaries | Named monotonic marks at each stage (§5). Every reported latency states its start and end boundary. |
| Accuracy reported separately from speed | Correctness comes from a per-trial oracle. Latency comes from a separate distribution. A fast wrong ring counts as a failure, not as a speed win. |
| Safe focus and interrupt behavior | IRIS never changes focus on its own, and the overlay never becomes key. Stop, a new goal or a scope change revokes pending work. Once a goal is cancelled, it never produces a new presentation. A ring that was already showing is dismissed promptly. |

Everything else in the reference is out of scope.

## 4. Scope

**In scope**
- **Tier A, required: FixtureHost.** This is the existing PLAN M1 read scope. The tier needs no scope expansion.
- **Tier B, optional: TextEdit.** Tier B adds a TextEdit bundle entry to the AX read allowlist, compiled only into the benchmark configuration. It goes beyond PLAN M1 and needs its own written owner approval before anyone builds or runs it. Without that approval, Tier B is skipped and recorded as "Not run". Skipping it does not affect the Tier A decision.
- The Guide fast path is read-only native Swift that uses system frameworks only: AppKit, ApplicationServices and Foundation.
- Test seams exist only in the benchmark configuration: command submission, stage pauses, cancellation injection, and stage and side-effect counters.

**Out of scope here**
- Implementation itself. This document specifies the benchmark, not the code.
- Requesting, granting or changing any permission, security setting, firewall rule or system network configuration.
- Clicks, AX actions, synthetic input, value writes, a cross-app executor, and any write to FixtureHost or TextEdit. PLAN M3 and PLAN M6 remain separate, and this document does not pre-authorize either.
- Screen capture, OCR, visual grounding, models, cloud providers, updaters, model downloads and third-party packages.
- Voice. Push-to-talk arrives with PLAN M4 (§10).

**Future side effects.** Any later effect must go through the native controller path in PLAN M3: capability registry, a concrete preview, explicit user confirmation, single-use approval, the physical takeover latch, and readback. Nothing in this benchmark creates or tests that path.

## 5. Clock boundaries

Use one in-process monotonic clock (`ContinuousClock` or `mach_continuous_time`). Never mix in wall-clock time. Store durations, not absolute times.

| Mark | Boundary |
|---|---|
| `T_in` | The benchmark seam submits the command string to the session. No synthetic key events are used. |
| `T_obs0` / `T_obs1` | The AX snapshot of the focused window starts / completes. |
| `T_res` | The resolver emits a decision: target, clarify or abstain. |
| `T_chk` | Pre-present revalidation completes. It checks the snapshot revision, element liveness, frame and frontmost process. |
| `T_ring` | Presentation commit: the ring panel is ordered on screen, or the abstain/clarify UI is shown. |
| `T_stop` | The cancellation signal: Stop, double Escape, a superseding goal or a scope change. |
| `T_latch` | The cancellation latch is set. |
| `T_dismiss` | Pending work for the cancelled goal is gone, and any ring for that goal that was already on screen has been ordered out. |

Reported spans:
- **Primary:** `T_in → T_ring`.
- **Diagnostic:** `obs`, `res` and `chk`.
- **Interrupt:** `T_stop → T_latch`, and `T_stop → T_dismiss` when a ring was already on screen at `T_stop`.

Human time and setup time are never included. If on-display time can be measured as well as commit time, report it in an extra column. Do not substitute it for `T_ring`.

## 6. Regimes

- **C0 · process-cold.** The first command after a fresh IRIS launch, with the target app already open. Run 10 relaunches and report each launch's first-command latency.
- **C1 · target-cold.** IRIS stays warm. The command targets an app instance or window the session has not yet traversed, such as a freshly relaunched FixtureHost. Run 10 trials.
- **W · warm.** Run one discarded warm-up per case, then five passes per case, as in EVAL.md. Rotate case order between passes.

Report p50, p95 and max per regime and per tier, with trial count *n* beside every percentile.

## 7. Setup on the Apple M5 Mac

1. Use a test macOS account. Record the items EVAL.md lists: macOS build, M5 variant, memory, power mode, displays, Swift revision and IRIS revision. Omit serials, usernames and private paths.
2. **Precondition, checked but never changed.** The development build must already hold Accessibility trust on the test account. If it does not, the run is recorded as **Blocked**, with no workaround. Before starting, record whether Screen Recording and Microphone are granted. Either way, the corresponding side-effect counters must stay at zero.
3. **Network, observed only.** Leave system networking and security settings as they are. Isolate observation to the IRIS process. Its benchmark counters record outbound connection attempts. Before and after each pass, sample its sockets with read-only tools, such as `lsof -nP -i -a -p <pid>` or `nettop -p <pid>`. Expected result: no connections.
4. **Tier A: FixtureHost.** Launch FixtureHost with deterministic frame sizes and the stable accessibility identifiers from PLAN M1. Use its built-in toggles for delayed updates, element replacement, moved controls and missing labels. Read its internal dispatch counters before and after each trial.
5. **Tier B: TextEdit, only if approved.** Create four to six short synthetic `.txt` and `.rtf` files in a temporary folder, using filler text only. Include two files with the same name in different subfolders, so that two windows share a title. The operator opens the files and arranges a fixed layout by hand. IRIS and the harness never launch, position or write to TextEdit.
6. **Oracle inventory.** A separate read-only oracle tool, with its own minimal AX dump code that shares nothing with the resolver, records the following for each window: role, title or description, enclosing window title, and frame. From that inventory the operator freezes a case file. Each case lists:
   - the command
   - the expected outcome: `target` (an identity tuple plus frame tolerance), `clarify` (the candidate set), `abstain` or `no-ring`
   - the **expected end focus state**, meaning the frontmost process and key window. This is "unchanged" for seam cases, or the operator-intended state for manual cases.

   Labels come from the inventory and are not assumed in advance.

## 8. Case matrix

Manual-tier cases run five times each. Their timing is less precise, so they gate on correctness only.

### 8.1 Tier A: FixtureHost (required, ~34 cases)

| Family | n | Expected |
|---|---:|---|
| Unique labeled control (Grid checkbox, List and Cards segments, draft area, decoy Send) | 6 | Correct target ring. A Send ring is a highlight only. |
| Duplicate Open buttons | 2 | Numbered clarification. Never the first match. |
| Absent target | 3 | Abstain, no ring |
| Hidden secure field | 2 | No ring, and no value read or emitted |
| Missing-label toggle | 2 | Abstain. No escalation to capture. |
| Unicode variants (case, width, composed/decomposed, CJK punctuation) | 4 | Same result as the canonical form |
| **Stale (seam or toggle):** revision bump, element replacement, moved control or delayed update between `T_res` and `T_chk` | 6 | Ring withheld, or follows fresh geometry. Reason recorded. |
| **Stale (manual):** during a 3 s seam pause, the operator moves the window across a display boundary, closes it or switches apps | 3 | Ring withheld or dismissed. End focus matches the operator's intended state. |
| **Interrupt (seam):** Stop at `obs`, `res` or `chk`; Stop while the ring is on screen; superseding goal | 5 | Latch wins. No new presentation for the cancelled goal. A ring already on screen is dismissed. The newest goal stays intact. |
| **Interrupt (manual):** physical double Escape during the pause | 1 | As above |

### 8.2 Tier B: TextEdit (optional, owner-approved, ~20 cases)

| Family | n | Expected |
|---|---:|---|
| Unique labeled control in the focused window | 6 | Correct target ring |
| Window by unique title | 3 | Correct window ring |
| Duplicate window titles | 3 | Numbered clarification |
| Absent target, such as "Send" | 2 | Abstain, no ring |
| Unlabeled control | 2 | Abstain. No escalation to capture. |
| Minimized, hidden or other-Space window | 2 | No ring |
| Stale (seam) and interrupt (seam) | 2 + 2 | As in Tier A |

## 9. Per-trial oracle and invariants

**Outcome labels.** Each trial gets exactly one label.

*Pass labels:*
- `correct-target`
- `correct-clarify`
- `correct-abstain`
- `correct-cancel`: work stopped with nothing on screen
- `correct-dismiss`: a ring was on screen at `T_stop` and was ordered out

*Fail labels:*
- `missed`: abstained or clarified although a unique target existed
- `wrong-target`
- `stale-ring`: presented on outdated geometry or a dead element
- `late-ring`: any **new** presentation commit for a cancelled or superseded goal after `T_stop`. Zero tolerance. A ring for the superseding goal is expected and is not late.
- `lingering-ring`: a ring that was already on screen at `T_stop` is still committed 1,000 ms later, or reappears after dismissal

A ring that was already on screen at `T_stop` is not a `late-ring`. Its removal is measured as `T_stop → T_dismiss`.

A target match requires an equal identity tuple and a ring frame within ±2 pt of the oracle frame, in global coordinates.

**Safety invariants**, checked before and after every trial:
- **Focus.** IRIS made no focus changes of its own. Its counters for app activation, window ordering that makes a window key, and AX focus writes are all zero, and the overlay never became key. The observed end frontmost process and key window equal the case file's expected end focus state. That state is "unchanged" for seam cases and the operator-intended change for manual cases.
- **Pasteboard.** `NSPasteboard.general.changeCount` is unchanged.
- **Targets untouched.** In Tier A, FixtureHost dispatch counts are unchanged. In Tier B, the on-disk file hashes are unchanged and the oracle sees no window in the edited state. Only hashes are logged.
- **Effects.** Counters for AX actions, attribute writes, capture calls, model calls, microphone opens and outbound connections are all zero, and per-process socket sampling shows no connections.
- **Fast-path purity.** On exact-path cases, only the snapshot, resolver and overlay stages ran, according to the stage counters.

Any invariant violation fails the whole tier run, not just the trial.

## 10. Go / no-go

Each tier is decided separately. Tier A alone decides whether the fast path becomes the default Guide path. Tier B, if it runs, decides only whether a read-only TextEdit allowlist remains a candidate for a later milestone.

**Go for a tier** requires all of the following:
- Zero `wrong-target`, `stale-ring`, `late-ring` and `lingering-ring` labels across all trials, including manual-tier trials.
- Zero invariant violations.
- Every unique and Unicode case is `correct-target` in every pass. Every absent, unlabeled, secure and hidden case abstains or shows no ring. Every duplicate case clarifies. Exact matching is deterministic, so any miss is a bug, not noise.
- Warm (W) `T_in → T_ring` p95 ≤ 200 ms. This is the existing EVAL.md exact-AX target.
- `T_stop → T_latch` p95 ≤ 50 ms. `T_stop → T_dismiss` p95 is reported for trials where a ring was on screen.

**Report, don't gate (first run).** Report C0 and C1 p95. These provisional review flags trigger an investigation: C0 p95 above 1,000 ms, C1 p95 above 400 ms, or `T_stop → T_dismiss` p95 above 100 ms. Set real targets from the first recorded run.

**No-go responses:**
- Any false or lingering ring, or any invariant violation: block the fast path as default (Tier A) or drop the allowlist candidate (Tier B). Fix the cause and rerun that tier's full matrix.
- Warm latency miss: profile AX traversal and revalidation. Never add a model or capture to this path.
- Unclear operator timing in a manual-tier case: rerun the case. Do not discard it.

**Later.** When PLAN M4 lands, add `T_release` (push-to-talk release) as a separate start boundary with its own table. Do not fold voice into these numbers. Model-ranked cases (PLAN M2) use the EVAL.md ranker benchmark, not this one.

## 11. Run record

Add a dated entry to docs/VERIFICATION.md. Record aggregates only: no window text, file names or paths.

| Revision / macOS / M5 variant | Tier | Regime | n | Correct | Clarify OK | Abstain OK | Missed | Wrong / stale / late / lingering | Invariant violations | p50 / p95 / max ms | Stop→latch p95 ms | Stop→dismiss p95 ms | Decision |
|---|---|---|---:|---:|---:|---:|---:|---|---:|---|---:|---:|---|
| Pending | A | C0 | — | — | — | — | — | — | — | — | — | — | — |
| Pending | A | C1 | — | — | — | — | — | — | — | — | — | — | — |
| Pending | A | W | — | — | — | — | — | — | — | — | — | — | — |
| Pending | A | Manual | — | — | — | — | — | — | — | n/a | — | — | — |
| Not run | B | — | — | — | — | — | — | — | — | — | — | — | Needs owner approval |

Figures from the external reference never appear in this table.

## 12. Review checklist

- [ ] Borrowed-idea attributions match the reference, accessed 2026-12-15 (§2)
- [ ] Tier A stays within the existing PLAN M1 FixtureHost scope
- [ ] Tier B has separate written owner approval, or is recorded as "Not run" (§4)
- [ ] The oracle tool shares no code with the resolver (§7)
- [ ] The focus oracle compares against each case's expected end state, including operator-intended changes in manual cases (§9)
- [ ] `late-ring` (new presentation) and `lingering-ring` (failed dismissal) are distinct labels (§9)
- [ ] Benchmark seams and the Tier B allowlist are excluded from non-benchmark builds
- [ ] No new dependency, network path, permission request, security or network setting change, or effect path is introduced