# First session on the Mac

Use a regular user account. The commands assume the working directory is the root that contains Makefile. If unpacking the supplied ZIP, keep the hidden .git directory. If an extractor omitted it, clone the enclosed history from the **parent** directory using the actual bundle path, for example `git clone IRIS/IRIS.bundle IRIS-work`, then enter IRIS-work. The bundle is an export artifact, absent from normal clones.

## 1. Verify the environment and demo offline

```sh
git status --short --branch
git log -3 --oneline
uname -m
sw_vers
sysctl -n hw.memsize
xcode-select -p
xcrun swift --version
python3 --version
df -h .
make test demo
make mac-test
make lab
```

Require arm64 for the proposed model build, Swift 5.9 or later with macOS 14+ SDK and Python 3.10+. Install Xcode or its command line tools if missing. Select the proper Xcode in Settings → Locations if the SDK is missing. Use a native terminal session outside Rosetta. No microphone, screen, Accessibility, Homebrew, Hugging Face login or model is required for the demo. If Make is absent, the targets are short shell commands in Makefile.

1. Guide → show Cards → Run. Expect a ring on Cards, with List still active.
2. Act → click Grid → Run. Expect a preview with Grid unchanged. Escape cancels. Repeat and press Apply once to toggle Grid.
3. Preview Cards, edit the query or switch apps, then return. No stale Apply button should work. Wait ten seconds on a new preview and check expiry.
4. Act → click Send. Expect manual only. Nothing is sent.
5. Quit the app. The practice state is intentionally ephemeral.

**Optional read-only diagnostic.** Open a blank, disposable TextEdit window. Run `make probe`, wait for the focus instruction, then focus TextEdit within four seconds. Without Accessibility permission expect exit 2. With previously granted permission expect aggregate role counts. Exit 3 means wrong app, 4 no window, 5 focus changed. This diagnostic does not prompt. Do not grant broad terminal access just for this probe. Prefer a signed application for ongoing AX tests. No permission is needed for the rest of this section.

## 2. Add local ranking

This step downloads source dependencies and a 3.03 GB model. Ensure Git, curl, CMake, clang, shasum and lsof are available. With Homebrew already installed, `brew install cmake` supplies CMake. Use a trusted network for setup. Review tools/build.sh and models/weights.json first. Reserve roughly 10 GB free for baseline work, 35 GB for all experiments and intermediate files.

```sh
make setup
bash tools/serve.sh q4
```

Wait for the local server to report readiness. In a second terminal at the same root:

```sh
python3 -m iris "switch to a card layout please" --local
python3 -m iris.bench --repeat 1
make lab
```

The CLI should suggest n3 or abstain. In the app enable **Local model on miss** and try the same paraphrase in Guide. The model path is opt-in. Exact commands bypass it. The developer API uses a randomly generated local bearer token in .local/session.key. No OpenAI client, internet endpoint or account is needed. Do not paste keys into prompts or bug reports. Use synthetic goals only. Ctrl-C stops the server. Stop the previous instance before switching profiles. Try the warmed-up demo with Wi-Fi disconnected.

## 3. Add individual experiments

```sh
python3 tools/weights.py get vision
bash tools/serve.sh q4 vision
# In the second terminal
python3 -m iris.vision
```

This checks two generated red/blue frames. It says nothing about GUI accuracy. Stop the server before building a quant.

```sh
bash tools/build.sh voice
python3 tools/weights.py get voice
# For a disposable, already recorded clip only
bash tools/transcribe.sh /absolute/path/to/mono-16k-pcm16.wav auto
```

Output is a transcript to review, never an instruction to execute. For optional conversion with an existing ffmpeg installation use `ffmpeg -i input.m4a -ar 16000 -ac 1 -c:a pcm_s16le sample.wav`. Do not commit audio. For custom quantization see [MODELS.md](MODELS.md).

## 4. Troubleshooting and rollback

| Symptom | Check and response |
|---|---|
| Toolchain or framework error | Run xcrun --show-sdk-path and swift package --package-path mac describe. Build natively before changing package targets. |
| Build pin or option mismatch | Inspect the checkout revision and binary --help. Record the difference and update the pinned build and tests together. Do not silently use a different build. |
| HTTP 401 / port occupied | Close the previous development instance normally. Check the working copy and listener with lsof -nP -iTCP:18374 -sTCP:LISTEN. Never forward this port. |
| Digest mismatch | Keep the file out of inference. Compare the manifest to the upstream SHA256 field, distinct from the Xet hash. Inspect upstream history before intentionally updating. |
| Invalid answers / reasoning tokens | Check model, template and --reasoning off. Verify the response schema on one synthetic request. Reject extra output and timeouts. |
| Slow prefill / memory pressure | Unload the vision projector, stop competing runtimes, use Q4, reduce candidates and remeasure. Do not raise the context to the model maximum. |
| Blank AX tree | Check trust, foreground process and AX window. Retry once after UI settles. Degrade to manual guidance or a permitted crop. |

There is no login item or system service. Quit the lab and stop any server. Remove only the build outputs you no longer need under .local and mac/.build after inspecting them. Revoke any test permissions in System Settings → Privacy & Security. Never reset all privacy permissions to troubleshoot one app.

## Upgrading an existing checkout

IRIS stands for Intelligent Reasoning & Interface System. The Make targets stay the same. Run Python commands from this repository root so Python finds the bundled `iris` package. No package installation is required.

| Previous entry point | Current entry point |
|---|---|
| `swift run --package-path mac Kaidive` | `swift run --package-path mac IRIS` or `make lab` |
| `mac/.build/debug/Kaidive` | `mac/.build/debug/IRIS` after rebuilding |
| `python3 -m kaidive` | `python3 -m iris` |
| `kaidive.bench`, `kaidive.calibration`, `kaidive.vision` | `iris.bench`, `iris.calibration`, `iris.vision` |
| `KAIDIVE_KEY_FILE` | `IRIS_KEY_FILE` takes precedence. The Swift ranker accepts the old variable when the new one is absent. |

Update direct launcher paths and Python imports before use. There is no legacy executable or Python shim. A previous build may leave an obsolete binary in the build directory. This tree ships no installer, managed launcher or application preference migration. The lab window ID stays `lab`. Existing `.local` assets and session-key paths stay in place. Do not assume Accessibility trust carries over to a renamed build.

The development server and both clients now use model alias `iris`. Restart an old server with the updated serving script before optional model tests. The synthetic practice identity changed from `local.kaidive.lab` to `local.iris.lab`. Recreate old in-memory scenes and approvals. The gate accepts only the current identity.

For older ZIP exports the bundle path may still be `Kaidive/Kaidive.bundle`. The original copyright attribution in LICENSE is preserved.
