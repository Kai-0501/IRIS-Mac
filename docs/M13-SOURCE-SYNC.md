# Verified M13 Source Synchronization (Additive `mac/verified-m13/`)

This document defines the audited, source-only allowlist and layout for staging the verified M13 SwiftPM package (`0.13.0`, build 28) into this repository as an **additive subproject** at `mac/verified-m13/`, without modifying the legacy starter tree (`mac/`), existing `LICENSE`, `Makefile`, or `.github/workflows/check.yml`.

> **Current status:** Exact M13 source synchronized into `mac/verified-m13/`. Independent offline verification: 238 IRISTests + 22 synthetic smoke tests passed (260/260). No release archive or app binary published.

## Why an additive `mac/verified-m13/` subproject

1. **Preserves legacy CI and starter builds:** Existing `.github/workflows/check.yml` runs `make test demo` on `ubuntu-latest` and `make mac-test` (`swift test --package-path mac` / `swift build --package-path mac`) on `macos-latest`. Because `mac/Package.swift` targets default `mac/Sources/` and `mac/Tests/`, placing the M13 package in a sibling directory `mac/verified-m13/` avoids modifying `mac/Package.swift`, `Makefile`, or CI workflows.
2. **SDK / toolchain isolation:** Verified M13 unconditionally imports `FoundationModels` (macOS 26+ SDK) in `ImageGuideReasoner.swift` and references `kAXTrustedCheckOptionTargetBundleIdentifier` under `#available(macOS 27.3, *)` in `ImageGuideChromeFixture.swift` and `ImageGuideTextEdit.swift` (validated on Apple Swift 6.4.4, arm64 macOS 27.3). Keeping it isolated prevents breaking older macOS runners and local macOS 14/15 checkouts.
3. **Preserves internal source-boundary guards:** `Tests/IRISSyntheticSmokeTests/SyntheticSmokeTests.swift` (`SyntheticSmokeBoundaryTests`) asserts exact file membership in `Sources/IRIS/ImageGuide` (18 files) and `Sources/IRISSyntheticSmoke` (3 files), exact `Package.swift` target/product counts, and `Resources/IRIS-Background-Info.plist` (`LSUIElement = true`). A self-contained `mac/verified-m13/` root keeps all relative `#filePath` lookups intact.
4. **License compatibility:** All allowlisted Swift, HTML, and plist sources have zero third-party package dependencies (only Apple system frameworks and public signing identifiers for `com.apple.TextEdit` and `com.google.Chrome`), zero private data, and zero M14 scope. Existing MIT `LICENSE` remains unchanged.

## Exact allowlisted layout (`mac/verified-m13/`, 39 pure-text source files plus one pinned synthetic PNG test fixture)

Normalize permissions to `0644` (files) and `0755` (directories) and strip macOS extended attributes when staging.

### Package manifest, plist fragment, and HTML fixtures (4 files)

- `mac/verified-m13/Package.swift`
- `mac/verified-m13/Resources/IRIS-Background-Info.plist`
- `mac/verified-m13/Fixture/greeting.html` (SHA-256 `5d62b19a3047a8ec5f9c01d58bbe51009ac4a99b94fad054e4af197eca77710f`)
- `mac/verified-m13/Fixture/m13.html` (SHA-256 `27389193129e24576cf59e670c6edc2569c092462e169eda04ad5a0791f2befb`)

### Production sources — `Sources/IRIS/ImageGuide/` (18 files)

- `mac/verified-m13/Sources/IRIS/ImageGuide/ImageGuideApp.swift`
- `mac/verified-m13/Sources/IRIS/ImageGuide/ImageGuideBackground.swift`
- `mac/verified-m13/Sources/IRIS/ImageGuide/ImageGuideCapture.swift`
- `mac/verified-m13/Sources/IRIS/ImageGuide/ImageGuideCard.swift`
- `mac/verified-m13/Sources/IRIS/ImageGuide/ImageGuideChromeFixture.swift`
- `mac/verified-m13/Sources/IRIS/ImageGuide/ImageGuideController.swift`
- `mac/verified-m13/Sources/IRIS/ImageGuide/ImageGuideGlobe.swift`
- `mac/verified-m13/Sources/IRIS/ImageGuide/ImageGuideHost.swift`
- `mac/verified-m13/Sources/IRIS/ImageGuide/ImageGuideInput.swift`
- `mac/verified-m13/Sources/IRIS/ImageGuide/ImageGuideLive.swift`
- `mac/verified-m13/Sources/IRIS/ImageGuide/ImageGuideMenuBar.swift`
- `mac/verified-m13/Sources/IRIS/ImageGuide/ImageGuidePNG.swift`
- `mac/verified-m13/Sources/IRIS/ImageGuide/ImageGuidePillSession.swift`
- `mac/verified-m13/Sources/IRIS/ImageGuide/ImageGuideReasoner.swift`
- `mac/verified-m13/Sources/IRIS/ImageGuide/ImageGuideSnapshot.swift`
- `mac/verified-m13/Sources/IRIS/ImageGuide/ImageGuideTextEdit.swift`
- `mac/verified-m13/Sources/IRIS/ImageGuide/ImageGuideVoice.swift`
- `mac/verified-m13/Sources/IRIS/ImageGuide/ImageGuideWorker.swift`

### Synthetic smoke harness sources — `Sources/IRISSyntheticSmoke/` (3 files)

- `mac/verified-m13/Sources/IRISSyntheticSmoke/SyntheticSmokeApp.swift`
- `mac/verified-m13/Sources/IRISSyntheticSmoke/SyntheticSmokeFixture.swift`
- `mac/verified-m13/Sources/IRISSyntheticSmoke/SyntheticSmokeHost.swift`

### Offline test sources — `Tests/` (13 files)

- `mac/verified-m13/Tests/IRISSyntheticSmokeTests/SyntheticSmokeTests.swift`
- `mac/verified-m13/Tests/IRISTests/ImageGuideBackgroundTests.swift`
- `mac/verified-m13/Tests/IRISTests/ImageGuideChromeFixtureTests.swift`
- `mac/verified-m13/Tests/IRISTests/ImageGuideChromeTypingTests.swift`
- `mac/verified-m13/Tests/IRISTests/ImageGuideControllerTests.swift`
- `mac/verified-m13/Tests/IRISTests/ImageGuideGlobeTests.swift`
- `mac/verified-m13/Tests/IRISTests/ImageGuideInputTests.swift`
- `mac/verified-m13/Tests/IRISTests/ImageGuideMenuBarTests.swift`
- `mac/verified-m13/Tests/IRISTests/ImageGuideSnapshotTests.swift`
- `mac/verified-m13/Tests/IRISTests/ImageGuideTextEditTests.swift`
- `mac/verified-m13/Tests/IRISTests/ImageGuideVoiceSetupTests.swift`
- `mac/verified-m13/Tests/IRISTests/M11FixtureTyping.swift`
- `mac/verified-m13/Tests/IRISTests/M13ChromeEvidenceTests.swift`

## Reviewed test dependencies and exclusions

| Export path | Disposition | Reason |
|---|---|---|
| `Resources/IRISAppIcon.icns` | **Hard exclude** | ~1.1 MB binary macOS icon of unverified ownership/provenance; unreferenced by `Package.swift`, sources, and tests. |
| `M13-HANDOVER.md` | **Hard exclude** | Internal session handover referencing non-exported workspace directories, scratch temp paths, and build-environment diagnostics. |
| `Sources/IRISSyntheticSmoke/Resources/IRISM1SmokeFixture.png` | **Included test fixture** | Exact pinned synthetic image, visually reviewed and metadata verified (only color and dimensions). Required by the original tests. |

## Known standalone test dependencies for reviewer verification

Before claiming a clean 260/260 offline test run on `mac/verified-m13/`, note two standalone test dependencies identified during audit:

1. `ChromiumProof/Sources/ChromiumProofCore/LaunchGate.swift` is included verbatim as a pinned, pure-text test dependency.
2. The original synthetic PNG fixture is included verbatim; no application icon or compiled binary is included. Local non-symlinked, non-synced checkout required.
3. Independent Release tests on the identical source tree: 238 + 22 = 260 passing, zero failures. The historical starter CI remains unchanged.

## Offline verification commands (for independent reviewer on macOS 27.3+)

Run after staging `mac/verified-m13/` (do not sign, install, launch GUI products, or touch Git remotes):

```sh
# 1. Existing starter checks remain green
make test demo
make mac-test

# 2. Additive verified-m13 checks (requires Swift 6.4+ / macOS 27.3+ SDK)
plutil -lint mac/verified-m13/Resources/IRIS-Background-Info.plist
swift build --package-path mac/verified-m13 -c release --disable-automatic-resolution
swift test --package-path mac/verified-m13 -c release --disable-automatic-resolution --disable-swift-testing
```
