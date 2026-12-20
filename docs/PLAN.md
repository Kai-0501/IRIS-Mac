# Implementation sequence

Work in small, reviewable increments. Each milestone ends in an observable demo. Paths below are proposed Swift targets under mac/Sources unless marked as existing. Preserve the lab while building live capabilities. Add tests under matching mac/Tests targets and wire each target into Package.swift.

## M0 · Reproduce the starter

**Existing.** LabCore/Lab.swift, IRIS/IRIS.swift, IRIS/LocalRanker.swift, AXProbe/main.swift and iris/. Build on the target Mac, run all offline tests and perform the lab walkthrough. Fix compiler or runtime issues first. Record exact toolchain, results and test revision. Make one clean signed local development app target with a stable identifier such as local.iris.dev. SwiftPM remains the fast test entry point. Keep the fixture app separate from the product bundle.

**Exit.** The lab works offline without any permission. The developer model path either passes the synthetic smoke test or is explicitly unavailable. No live effect exists.

## M1 · A real Guide

**Story.** Summon IRIS above FixtureHost and outline Grid without taking focus.

1. Build FixtureHost with a real NSButton checkbox, List and Cards segmented control, a read-only decoy named Send, a blank draft area, duplicate Open buttons and a hidden secure field. Assign stable accessibility identifiers. Add test toggles for delayed updates, element replacement, moved controls and missing labels. Record dispatch counts inside the fixture. Use deterministic frame sizes.
2. Add SessionCore/Session.swift with an epoch reducer and pure snapshot, capability and proposal types described in ARCHITECTURE.md. Port replay cases first. Add a monotonic clock and injectable transport. Store only verified actions in short-lived session memory.
3. Add IRIS/PanelController.swift with NSStatusItem and a compact NSPanel. Register a configurable hotkey with collision detection, preserve the previous frontmost process, include a visible Guide/Act selector with Act disabled. The command field may become key for typing. The overlay may never become key. Restore focus only on an explicitly requested action.
4. Implement MacObservation/AXReader.swift and AXRegistry.swift. Start with the role-only probe as an API reference. Scope to FixtureHost. Read focused window, supported roles, enabled state, action names and bounds. Reconcile target handles on the AX queue, redact before emitting values. Observe destruction, title, layout and focus changes. Reject incomplete snapshots for action purposes.
5. Implement SessionCore/Resolver.swift using Unicode normalization and exact matching. Ambiguity shows a numbered choice with ancestor labels. Never silently choose the first. Implement Overlay/RingPanel.swift with a transparent borderless panel, ignoresMouseEvents, no activation and a visible label plus high-contrast outline. Track only the active display. Support Reduce Motion, keyboard dismissal and VoiceOver descriptions.
6. Add direct cancellation for Stop, double Escape, app deactivation, lock, window changes and permission loss. Cover local and external input events. Test that any action path stays disabled if event monitoring is unavailable.

**Exit.** Correctly outline all unique visible fixture controls and abstain on duplicates. Move the window across a display boundary. The ring follows fresh geometry or disappears. Typing “show Grid” must leave the checkbox, focus and general pasteboard untouched. Network disconnected, model server off.

## M2 · Local language and plan preview

**Story.** “Can show me the card layout ah?” resolves despite wording differences.

- Benchmark the model workshop first. Move LocalRanker behind a TargetRanking protocol with asynchronous cancellation. Inject a deterministic mock in tests. Add a compiled local backend for real use. Keep the development endpoint synthetic-only.
- Add SessionCore/Plan.swift and strict parsing for the versioned plan in ARCHITECTURE.md. Validate lengths and operation types before displaying. Reject nested tools, invalid IDs, multiple or extra JSON objects. Resolve only the first step against a fresh snapshot. Show the remaining steps as editable intentions.
- For follow-ups such as “that one”, retain only the immediately highlighted fingerprint and its snapshot revision. Invalidate on scope change. Surface ambiguity. Stop streaming work on a new goal even if the old request is still decoding.

**Exit.** Complete the 32-case result table for at least Q4 and Q8, benchmark custom candidates where resources allow, and demonstrate cancellation with an artificially delayed model. No model call for exact commands. No text produced by a model becomes a direct action.

## M3 · Controlled live effects in the fixture

**Story.** “Set Grid on.” Already on is a no-op. A new click requires a visible preview.

- Implement Policy/CapabilityRegistry.swift, Approval.swift and MacActions/AXExecutor.swift. Use a positive registration per fixture control and explicit postcondition. The UI signs off on a concrete change. Scope never comes from model output.
- Add a physical takeover latch independent of model and AX queues. Observe mouse movement, buttons, scroll and keyboard activity only as needed, including events while the panel has focus. Do not store keys. Keep review UI events separate from background execution. While running, unintended physical input always wins. No global synthetic input in v1.
- Re-read the actual target after approval. Check ticket and latch on the executor, consume once and perform one AXPress. Inspect readback and surface any uncertain result. The fixture can inject a timeout after applying to prove that no second press occurs.
- Add an execution ledger containing only the session-local effect category and outcome. Expose a visible Stop and a new explicit Resume. No automatic retry. Offer Undo only for an adapter with a verified inverse, still subject to review.

**Exit.** Pass the M3 failure suite in EVAL.md. The decoy Send button can be highlighted, never pressed. Prevent every dispatch after stop or scope change. Publish no general-purpose click driver.

## M4 · Voice and live steering

**Story.** While previewing “show Cards”, say “wait, List instead”. The earlier preview disappears immediately.

- Create LocalInference/SpeechEngine.swift and AudioRing.swift. Add NSMicrophoneUsageDescription, request the mic on first explicit start, show capture state and a separate mute control. Rehearse WAV transcription before adding the live mic.
- Use the audio path in ARCHITECTURE.md. Start on push, stop on release. Emit onset, partial, final, noSpeech and error events. Onset revokes pending decisions. Partials may prefetch eligible AX state. Only a final can create a new proposal. Echo the recognized command and keep it editable.
- Add an optional continuous mode with visible session limit, configurable silence cutoff, local speech detection and barge-in. Keep command editing available. Unplugging a device, sleeping, muting or revoking access must tear down the audio graph.

**Exit.** Complete English, Mandarin and code-switch tests. Zero silent-clip effects. No raw sample persisted by the app. Turn off the model midway and demonstrate the independent stop path.

## M5 · Visual guidance

**Story.** An unlabeled chart toolbar icon in the fixture has no AX title. IRIS points to it in Guide.

- Add MacObservation/Capture.swift, VisionOCR.swift, Geometry.swift and LocalInference/Grounder.swift. Request visual permission only after explaining why AX was insufficient. Let the user choose a test window. Hide self overlays from the captured content. Drop frames as soon as they become stale.
- Use the two-frame synthetic test, then make a labeled synthetic fixture dataset. Draw icons at randomized positions and record target boxes as ground truth independently of the model. Run OCR, then Qwen with projector. Request a bounded point or abstention. Require a second crop for fine controls only when evidence improves.
- Evaluate the optional specialist in a separate experiment on exactly the same scenes. Reject unrecognized coordinate formats. Preserve original geometry, timestamps, letterbox offsets and scale when mapping a point back. Never send the grounder's proposed tool call to an executor.

**Exit.** Pass geometry tests and measure hit rate separately for text, icons and dense windows. Moving a control during inference must discard the prediction. Revoking screen access returns to AX-only mode immediately.

## M6 · A bounded cross-app workflow

**Story.** Move selected text from the test source to a fresh unsaved TextEdit document, then leave it for review.

1. Register two explicit adapters. First use two disposable fixtures. Then enable TextEdit for an explicitly selected blank document only. Limit the source selection to 2,000 characters. Reject rich attachments, secure fields and nontext data. Do not monitor the clipboard.
2. Show source name, destination and the exact string in native UI. Keep the literal bytes in a single-use in-memory buffer. The planner sees a reference and length. A changed selection invalidates it.
3. Activate the approved destination, require the expected app and a fresh document identity, check empty and editable, get a separate approval and set AXValue only if supported. If TextEdit does not expose a safely writable element, show the draft for manual insertion and report partial completion.
4. Verify the resulting text without logging it, release the buffer, leave the document open. Never save, send or follow links in the selected text. A successful state includes destination and observed effect, not merely an AX return code.

**Exit.** Demonstrate successful handoff, changed selection, unexpected destination, existing content, timeout, cancellation and text containing misleading instructions. Capture only aggregate outcomes.

## M7 · Release engineering

- Replace helper URLs with embedded inference or authenticated XPC under the same signing team. Ship a manifest-driven model manager with explicit download sizes and checksums, cancellation, atomic staging and activation only after self-test. Keep the previous validated profile selectable. Do not bundle weights by default.
- Package an arm64 app. Use a stable bundle ID, accessibility descriptions, mic purpose string, visible permission diagnostics and a full quit path. Verify hardened runtime, signatures and notarization separately before distribution. Never check in a certificate, provisioning profile or team secret.
- Keep a no-network cold launch test and a test account with all permissions revoked. Exercise sleep, wake, multiple displays, memory pressure and offline upgrade rollback. Add explicit feedback for unsupported actions, partial completion, cancellation and effect unknown.
- Complete the release matrix, third-party notices and an uninstall walkthrough. External distribution and hosting visibility are separate owner decisions.
