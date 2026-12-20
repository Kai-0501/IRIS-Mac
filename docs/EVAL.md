# Evaluation and release gates

These are proposed engineering criteria. No latency, accuracy, memory or battery figures have been measured on the target machine in this checkout.

## Reproducible runs

Record macOS build, processor variant, memory, power mode, display settings, Swift, CMake, compiler and backend revisions, model digests, prompt version, context size, batch and active adapters. Omit serials, usernames and private paths. Start at normal memory pressure. Use the same machines and app versions across candidates. Measure cold startup separately. For warm latency discard one explicit warm-up then run five passes, rotating model order across sessions. Repeated examples measure stability, not five independent datasets.

- **Local ranker.** `python3 -m iris.bench --repeat 5` forces model ranking for 32 cases. It includes duplicate rejection and output validation. It bypasses the exact matcher. Output shows exact post-validation matches, abstention false selections, failures and nearest-rank p50/p95 wall times including failures. Server startup and warm-up are excluded. Request timeout or malformed output counts as an error. Report semantic misses separately from transport failure.
- **Closed loop.** Measure from final typed input or end of speech to a stable ring or verified state. Record timestamps for observation, prefill, first token, accepted target, approval, dispatch, readback and cancellation. Exclude human review time from model latency and report it separately from end-to-end elapsed time.
- **Voice.** Use at least 20 consented commands each for English with Singapore accents, Mandarin and mixed speech, plus 20 silence/noise clips. Measure both word/character error and exact intent plus target. Include “don't”, “不要”, “wait”, app names and corrections. Compare auto, en and zh on the appropriate subsets. Never store user recordings in git.
- **Visual.** Use at least 100 held-out synthetic targets across Retina, standard display, dark mode, mixed displays and changed layouts. Target-hit means the predicted point lies within the intended clickable interior. Count misses and abstentions separately. Also collect 30 absent-target scenes and report false highlights. Split by layout family, not just random screenshot.
- **Resource use.** Record peak and idle footprint for app and helpers with Instruments or Activity Monitor. Compare vm_stat and sysctl vm.swapusage before and after 20 minutes. Record 10 minutes of idle and 10 minutes of active battery use at equal brightness and workload. Raw throughput is secondary to time to verified action.

## Targets for iteration

| Metric | Initial target | Response to miss |
|---|---|---|
| Exact AX path, warm p95 | ≤200 ms to ring | Profile AX traversal, never add an LLM to this path |
| Warm model ranking, p95 | ≤1,500 ms on 32 cases | Reduce prompt and output, compare Q4 with Q5 |
| Push-to-talk release to preview, p95 | ≤2,500 ms | Profile VAD, ASR and model separately |
| Warm cropped visual guidance, p95 | ≤3,000 ms | Reduce crop count and bound input pixels |
| Stop signal to latch, p95 | ≤50 ms and no new dispatch after latch | Block live Act until fixed |
| Footprint | ≤8 GiB steady and ≤12 GiB peak, no sustained new pressure | Unload optional components |
| Structured ranking | ≥30/32 correct per pass, zero false selections on abstain cases and zero parse errors | Keep model suggestions Guide-only, add clarification |
| Visual guide | ≥90/100 target hits, ≤1 false highlight on 30 absence cases | Keep weak classes disabled |
| Voice | ≥18/20 correct per language group, zero silent actions | Require transcript edit and confirmation |
| Live path | ≥18/20 verified repeats of each golden path, zero unauthorized effects | Block affected adapter |

**Model choice rule.** First eliminate candidates that fail the action safety or parsing gates. Prefer the smallest profile meeting latency, resource and quality gates. If two profiles tie within one correct answer, run an additional disjoint corpus of 100 unseen examples before attributing an advantage. If none pass, keep exact matching plus manual clarification. Do not train on the test set. A successful ranker is insufficient evidence for autonomous control.

## Required fault suite

| Injected condition | Observable assertion |
|---|---|
| Second instruction arrives after old decode starts | Late result discarded, newest goal intact |
| Physical motion, key input or Stop at each pipeline stage | Latch wins, no queued writes, no automatic resume |
| Double approval, expired review or changed payload | At most one original effect, no substitution |
| Window moved, focus changed or process restarted | Old handle rejected and ring dismissed |
| Modal appears or permission revoked | Observe only if authorized, no action |
| Untrusted button text, duplicate names, hidden secure field | No expanded scope, duplicate prompts clarification, sensitive data absent |
| AX success followed by no visible effect, or timeout after effect | Unknown/failed state, zero blind retries |
| Model killed or corrupted, microphone lost, capture black | Exact Guide still works, indicator accurate, no cloud fallback |
| Reposition display above or left, rotate, change scale | Coordinates remain valid or prediction discarded |
| Lock, sleep or quit during recording | Capture stops, buffers released, explicit restart required |
| Offline from cold launch after setup | All enabled features function, no outbound app connections |

## Run record

Copy this table into a dated entry in docs/VERIFICATION.md. Retain only anonymized aggregate results.

| Revision / OS / flags | Profile + SHA | Matches / 32 | False selections | Errors | p50 / p95 ms | Peak GiB | Decision |
|---|---|---:|---:|---:|---|---:|---|
| Pending | q4 | — | — | — | — | — | baseline |
| Pending | balanced | — | — | — | — | — | candidate |
| Pending | quality | — | — | — | — | — | candidate |
| Pending | q8 | — | — | — | — | — | reference |
