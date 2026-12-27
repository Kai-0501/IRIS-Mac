# IRIS

**Intelligent Reasoning & Interface System** — a local-first macOS assistant for Apple silicon.

[Website](https://iris-for-mac.vercel.app) · [Public repository](https://github.com/Kai-0501/IRIS-Mac)

> **Source status:** The verified M13 SwiftPM source is available in [`mac/verified-m13/`](mac/verified-m13/). The historical starter tree remains unchanged. Independent offline tests passed 260/260; no downloadable release is published here.

## Verified baseline — M13 (0.13.0, build 28)

- **M13:** Longer spoken dictation into Chrome, preserving surrounding Unicode text and placing the caret correctly. One matching input receipt. Speech recognition output can vary. **260/260** independent clean Release regression tests passed.
- **M12:** Spoken text insertion at the caret on an ordinary local Chrome webpage.
- **M11.3:** Controlled Chrome native input, with exact text and a matching trusted event receipt after macOS permission was granted.
- **M10:** Live insertion into saved and unsaved TextEdit documents, preserving existing text and formatting; 175 regression tests passed.
- **Earlier verified features:** Globe/Fn foreground-window snapshot and OCR, local voice interaction, silent response pill and menu-bar integration.

Current validation is scoped to supported text-entry targets. General browser navigation, arbitrary websites, and hands-free wake-word activation are not yet verified.

---

## Historical starter documentation

The original documentation below describes the existing starter checkout, not M13.

### IRIS starter

**Intelligent Reasoning & Interface System**

[Upgrading an existing checkout](docs/START.md#upgrading-an-existing-checkout)

**A local Mac copilot you can interrupt.** Ask where a control is, see it highlighted, then choose whether IRIS may use it. The intended product runs on Apple silicon without an account, cloud fallback or metered inference.

[Start on a Mac](docs/START.md) · [Agent handoff](AGENTS.md) · [Product research](docs/PRODUCT.md) · [Build sequence](docs/PLAN.md) · [Custom quants](docs/MODELS.md) · [Test plan](docs/EVAL.md)

## What works in this tree

| Surface | Included | Status |
|---|---|---|
| Python 3.10+ | Exact matching, model adapter, one-use approvals, cancellation, geometry and synthetic replay | Runs without model downloads. See [verification](docs/VERIFICATION.md). |
| Swift package | Practice window with Guide and Act, local ranking on misses, read-only TextEdit diagnostic, XCTest | Ready for first macOS build. No live clicks. |
| Model workshop | Checksummed weight manifest, Metal build scripts, two mixed precision recipes, 32 ranking cases, synthetic image test, WAV transcription | Requires Mac validation. No weights shipped. |
| Live desktop | Detailed design for AX, overlays, event handling, screen crops, speech and scoped multi-app actions | Implementation backlog. Start with [M1](docs/PLAN.md#m1--a-real-guide). |

This is an implementation starter and research repository. It does not yet listen to the mic, capture the desktop, or operate another application. The only real application inspection is the separately launched, read-only AXProbe. There is no assertion of Skydive speed or capability parity.

## Try it

From the repository root, with Python 3.10+ and Make installed:

```sh
make test demo
python3 -m iris "click Grid" --act
python3 -m iris "click Send" --act
```

The first command highlights n3. The second asks before simulating a change. The third returns manual. The demo stores no state across invocations.

On an Apple silicon Mac with macOS 14+ and a compatible Xcode toolchain:

```sh
make mac-test
make lab
```

Start in Guide. Try **show Cards**. Switch to Act, try **click Grid**, inspect the preview, then Apply. Press Escape to discard a proposal. These four practice tiles belong to IRIS. For a real local model, follow [the installation steps](docs/START.md#2-add-local-ranking).

## Why this design

“Show the sidebar” can often be solved by reading a handful of labeled controls. Keep the model out of that path. When wording is ambiguous, let a small model pick an ID from a bounded list. When a graphic has no label, use an opt-in image crop. Only a native controller may authorize a side effect. Common commands should work when the model is unloaded.

| Layer | First choice |
|---|---|
| UI and execution | SwiftUI, AppKit, Accessibility, ScreenCaptureKit, Vision |
| Planning | Qwen3.5-4B on Metal via llama.cpp, custom Q5_K_M with Q8_0 embeddings as the leading candidate |
| Optional vision | Matching Q8_0 projector, separate macOS grounding specialist only after comparison |
| Speech | Multilingual Whisper small Q5_1 with whisper.cpp, push to talk first |
| Privacy | No cloud keys, no telemetry or content logs. Development server binds only to loopback. Ship an embedded runtime. |

## Map for maintainers

- [M13 source sync verification](docs/M13-SOURCE-SYNC.md) specifies the audited source-only allowlist, exclusions, and additive `mac/verified-m13/` subproject layout.
- [Architecture and wire contracts](docs/ARCHITECTURE.md) define ownership, session epochs, framing and geometry.
- [Privacy and action policy](SECURITY.md) specifies permissions, confirmations, boundaries and test cases.
- [Milestones](docs/PLAN.md) map each user story to files and acceptance checks.
- [Bench protocol](docs/EVAL.md) separates product speed, accuracy and failure severity.
- [Sources](docs/SOURCES.md) links first-party references and separates measurements from hypotheses.
- [Contributing](CONTRIBUTING.md) covers changes, evidence and privacy.

Independent implementation inspired by publicly documented behavior. No OpenAI code, branding assets, account tokens or proprietary models are included. [MIT](LICENSE) covers this repository's original code. External models and runtimes keep their own licenses.
