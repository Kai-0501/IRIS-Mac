# Native implementation contract

## Ownership

One macOS process owns UI, permissions, session state, policy and the only executor. Use AppKit for panels and the screen overlay, SwiftUI for settings and command editing, an actor for the session, and dedicated serial queues for AX and inference. The Python lab models a single decision. It never receives live AX handles. Keep runtime protocols separate so a later inference engine can implement the same narrow interface.

| Proposed directory under mac/Sources | Responsibility | Must never do |
|---|---|---|
| IRIS | menu, shortcut, session indicator, transcript editor, preview, accessibility labels | call an AX mutation directly |
| SessionCore | value types, epochs, budgets, cancellation, state transitions | store AX objects, audio or pixels in history |
| MacObservation | AX snapshot, window IDs, capture and OCR, coordinate transforms | infer user authority from content |
| LocalInference | local rank, plan, ground, transcribe, cancellation, resource admission | click, activate apps, interpret a permission |
| Overlay | nonactivating ring, arrow, badge, status | intercept clicks over the target |
| Policy | capability registry, approval matching, scope, manual-only rules | accept risk labels produced by a model |
| MacActions | re-resolve and verify a single operation | execute freeform scripts or unbounded event sequences |
| FixtureHost | deterministic native controls and failure injection | touch user files or the network |

## Session lifecycle

```mermaid
stateDiagram-v2
    [*] --> Idle
    Idle --> Observe: explicit start
    Observe --> Resolve: fresh snapshot
    Resolve --> Guide: read only
    Resolve --> Review: permitted proposal
    Resolve --> Paused: unclear or unsupported
    Review --> Commit: approved and revalidated
    Commit --> Verify: single dispatch
    Verify --> Observe: next approved step
    Verify --> Paused: effect unknown
    Guide --> Observe: new request
    Paused --> Observe: explicit resume
    Observe --> Idle: stop
    Review --> Idle: stop
    Guide --> Idle: stop
```

**Global transition overrides every arrow.** Stop or lock immediately increments epoch, disarms the executor, drops proposals and frames, stops capture and audio, cancels tasks, clears the overlay and returns to Idle. Physical takeover increments epoch and pauses, never auto-resumes. An edit or new utterance invalidates older work at onset, before decoding the new goal. Nothing already dispatched can be recalled. For a partially applied action report “effect unknown” until read back. Never replay blindly.

Use a single reducer with events Start, Partial, Final, Observe, Candidate, Approve, Cancel, PhysicalInput, FocusChanged, Verify, Timeout and Revoke. A ticket holds session UUID, monotonic epoch, scope generation, snapshot revision, PID, bundle, window ID, goal digest, mode and monotonic deadline. Retain one request per generation and a single in-flight effect. Every async callback checks the ticket after each await, including permission prompts and progress callbacks. A stale callback cannot cancel a newer ticket.

**Commit ordering.** An actor alone is reentrant across await. Perform slow AX lookup outside the critical section, return to the serial executor, recheck a synchronous cancellation latch and fresh target evidence, consume approval, then issue one bounded dispatch with no suspension in between. Input monitoring sets the latch independently of inference. Never hold a lock for the duration of an AX call. A focus change after the last check is a residual race. Prefer targeted AX actions over synthesized events, never use coordinate-only writes in v1, verify the postcondition and pause on uncertainty.

## Observe only what is needed

1. Snapshot NSWorkspace.frontmostApplication before showing the panel. Authorize bundle plus actual process identity and window, excluding IRIS. Resolve AXUIElementCreateApplication(pid), kAXFocusedWindowAttribute and the focused element. Subscribe to supported AXObserver events for focus, window movement, resize, element destruction and value changes. Rebuild on app activation or PID change. Poll only when necessary during active work.
2. Run bounded breadth-first traversal on one serial queue. Begin with 128 nodes, 8 levels, 150 ms messaging timeout, cooperative 250 ms scan budget. Abort after a timed-out call. Page children with AXUIElementCopyAttributeValues. A truncated snapshot is incomplete, never infer uniqueness for Act. Deduplicate objects and detect cycles. Prioritize focused subtree and visible controls.
3. Map handles to per-snapshot n1…n32 after filtering by visible frame, role, enabled state and supported actions. Keep raw handles on the AX queue only. Model input includes role and sanitized label up to 64 characters. No AXValue, nearby document, browser URL or text-field contents by default. Reject sensitive scopes before traversing. Use full labels internally for duplicate detection. A normalized duplicate requires clarification, even if only one is in the short list.
4. Record a stable fingerprint of process launch identity, window, AX identifier when present, role, normalized accessible label, ancestor path, rounded frame, enabled state and action set. Relocate through fresh AX reads and compare the actual element before committing. Nodes never carry across revisions. A UUID or fingerprint alone proves no authority.
5. If semantics are absent, request a user-selected window/crop. Use ScreenCaptureKit SCShareableContent and SCContentFilter(desktopIndependentWindow:), then SCScreenshotManager on supported macOS. Prefer single frames. For motion use SCStream with queueDepth 3 and discard all but newest complete frame. Test a starting 3 fps, maximum 8 fps during navigation. No system audio. Exclude self, hidden windows, secure surfaces and unapproved apps. If a surface cannot be safely isolated, return manual.
6. Inspect only changed regions. Hash a downsampled grayscale copy locally. Skip identical frames. Require two stable samples before visual guidance except for explicitly static screenshots. Run Vision VNRecognizeTextRequest with accurate recognition for small text, English and Simplified Chinese where supported. Treat OCR as labels only. Never keep cross-session frame caches.

## One model decision

Current Python protocol, also implemented for fixed IDs in the native lab:

```json
{"goal":"Switch to the card view","controls":[{"id":"n2","role":"tab","label":"List"},{"id":"n3","role":"tab","label":"Cards"}]}
```

The only permissible answer is one key, for example `{"target":"n3"}`. An empty string means abstain. Generate the schema per snapshot using exactly the permitted IDs plus empty. Reject additional fields, repeated keys, malformed or incomplete replies, oversized responses, stale generations, duplicate labels and unknown controls. A parse failure ends the step. Match simple literal command grammar before invoking a model. No fuzzy auto-commit or confidence threshold grants permission.

**Future planning protocol, version 1.** Separate goal decomposition from target selection. Return a strict object with version = 1 and steps, an array of one to four objects. Each has exactly op and subject. op belongs to locate, press, setToggleOn, setToggleOff, focus, insertApprovedText, scrollUp, scrollDown, activateAllowedApp. subject is a display-only description of at most 80 characters. Reject unknown keys, invalid UTF-8, control characters and non-string subjects. Never accept coordinates, app IDs, literal text payloads or code from this output. Resolve subject against the current scene one step at a time. User-confirmed text comes from a separate native buffer. Activation uses a locally selected app capability. Plans have no executor access. Show the interpreted plan before acting.

## Screen geometry

Use a single top-left, global point space for AX and Quartz. Capture metadata must include a content rect in global points, actual buffer pixels, display ID, clipped image region and timestamp. Do not assume a 2× backing scale or use NSScreen.main as the global origin. Derive ratios from the captured content rect and buffer. Remove padding and letterboxing before remapping.

For a point (u,v) normalized to [0,1000) in a crop (a,b,w,h) expressed as fractions of window content, map to (left + width × (a + w × u/1000), top + height × (b + h × v/1000)). Vision OCR boxes use bottom-left normalized origin. Convert their top edge to 1 − y − height before applying the crop. Convert to AppKit global y for a ring with primaryScreenMaxY − quartzY − ringHeight. Align by display ID. Test negative origins, vertically stacked displays, mixed 1×/2×, Spaces, full screen and moving windows. Reject nonfinite/out-of-bounds data. Never clamp a bad prediction into a valid button. See the executable map_point in iris/core.py.

Candidates derived only from pixels are Guide-only. For any future promotion, use AXUIElementCopyElementAtPosition and resolve an allowed, unambiguous element. A second model vote is insufficient.

## Execution adapters

| Operation | Precondition | Dispatch and readback |
|---|---|---|
| Point | Fresh eligible frame | Click-through NSPanel outline, expire on movement or after 10 s. No activation. |
| Set toggle | Known read state differs from desired state, registered fixture action | AXPress once. Observe value in the same window. Already desired means no-op. |
| Change view | Unique registered tab with expected container | AXPress once. Confirm selected tab or known content marker. |
| Insert draft | Fresh, empty, editable, nonsecure destination. Exact preview approved. | AXUIElementIsAttributeSettable then set value on that element only. Verify equality in memory. Do not press Return. |
| Scroll | Explicit permitted scroll area and direction | Prefer a registered native increment action. Limit one step and verify changed value. Unsupported surfaces stay manual. |
| Switch | User-selected allowed application, contract permits foreground change | Activate a known NSRunningApplication. Wait for the expected PID, discard all old IDs and re-observe. Unexpected app means pause. |

Verify by notification or bounded re-read after 80, 200 and 500 ms, final deadline 1.2 s. For long app loads show Waiting and require explicit continuation after 5 s. Never repeat an effect on timeout. Stop after four planned effects, two consecutive observations without progress, any denial or 30 s without user interaction.

## Speech and interrupt path

Use AVAudioEngine's input node and a tap in its native format. Copy into a bounded ring, resample off the realtime callback with AVAudioConverter to mono 16 kHz Float32. For whisper.cpp feed the library directly. Start with a 20 ms frame, 250 ms pre-roll, adaptive noise floor, 450 ms silence for end of turn, 15 s cap. Reset on device changes. No disk audio. A rolling 2–4 s partial decode can update the transcript every 400 ms, preserving only stable prefixes. Never dispatch from a partial, silence-only clip, low-confidence transcription or background voice. Preview mixed-language text for correction. Keep push-to-talk release and the visible Stop path independent of ASR. Evaluate English, Mandarin and code switching independently.

For continuous mode, require explicit opt-in with persistent mic indicator, silence timeout, immediate mute and an on-device speech-onset pause. On a correction, cancel the prior candidate before final transcription. “Stop” can only reduce authority. Use a global shortcut registration for summon and local plus global event handling for Escape and physical takeover. Do not store key content. If event observation is unavailable or fails mid-session, disable live Act, keep a clickable Stop. No hidden background capture.
