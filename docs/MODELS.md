# Model and quantization workshop

## Decision for the 32 GB M5

Start with **one Qwen3.5-4B model**, a 4,096-token context, one slot and thinking disabled. Use text-only ranking over accessible controls. Bind the matching projector only for image experiments. Run Whisper small multilingual separately. First custom candidate is Q5_K_M with Q8_0 embeddings. Measure before promoting it. No local model is needed to outline an exact match.

| Role | Asset / recipe | Approximate file size | Reason and exit condition |
|---|---|---:|---|
| Baseline | ggml-org Qwen3.5-4B Q4_K_M | 3.03 GB | First integration and low-memory option. Retain if faster with equivalent task outcomes. |
| Balanced candidate | BF16 → Q5_K_M, imatrix, Q8_0 token embeddings and output where present | measure | Give common weights more precision than Q4. Test short labels and close alternatives. |
| Quality candidate | BF16 → Q6_K, same overrides | measure | Compare if Q5 loses on mixed language, ambiguity or structured output. |
| Reference | ggml-org Q8_0 | 4.48 GB | Practical high-precision comparison, still quantized. BF16 source weighs 8.42 GB. |
| Optional screen input | matching mmproj Q8_0 | 367 MB | Keep vision projection high precision. Only relevant when images are supplied. |
| Voice | multilingual Whisper small Q5_1 | 190 MB | Low footprint, English and Mandarin candidate. Compare against unquantized small and larger multilingual models on real accents. |
| Specialist trial | exla-ai/offstage-macos-ground-v2-4b-mlx-8bit | 4.8 GB per model card | Only if OCR and Qwen fail on icon-heavy apps. Load on demand and evaluate separately. |

Sizes above are decimal upstream file sizes, not resident memory. Q4 + projector + speech total approximately **3.59 GB** on disk. Q8 + projector + speech total approximately **5.04 GB**. KV state, recurrent state, image tokens, Metal workspaces, runtime allocations, the UI and OS compete for unified memory. Do not add model file size to process footprint a second time. Suggested initial targets are ≤8 GiB steady combined app and helpers and ≤12 GiB transient. Compare physical footprint, system pressure and swap deltas, avoiding double counting shared pages. Close the specialist first, disable vision next, then use Q4 or exact Guide. No assumption of 32 GB free.

### Why these models

Qwen3.5 supports text and images and has published GGUF language and vision components. Its accessible-control work is mostly choosing among short, unambiguous strings. A larger planner only makes sense if it fixes a measured class of multi-step errors. A 35B-A3B MoE still needs resident or paged expert weights. At an ideal four bits per parameter, 35 billion parameters alone are 17.5 GB before metadata, non-4-bit tensors and runtime state. Do not make that the always-on path for a productivity laptop.

The Offstage model card reports 71/73 hits on its native macOS set, 125/150 on third-party apps and 50/80 on difficult high-resolution tasks. Its hardware was an M5 Max. Those are publisher results for grounding, not a forecast for this Mac or complete task success. Use its published MLX weights as-is. Avoid re-quantizing an 8-bit derivative. For a comparison, isolate mlx-vlm from the GGUF service, load a reviewed local snapshot, use a single sequence and no vision cache, reproduce the card's 0–1000 prompt contract and return only validated points. Keep it out of the release until the additional memory and dependency cost is justified.

The GUI-Owl-1.5-4B-Instruct family is a second candidate for unfamiliar UIs. Evaluate upstream preprocessing, processor and prompt conventions separately. Do not attach a Qwen projector to a different checkpoint. MLX is a reasonable alternative backend on Apple silicon. The first path uses llama.cpp because one runtime supplies a quantizer, calibration, constrained generation and Metal. Run competing backends one at a time.

## Build exactly two custom candidates

Follow [START.md](START.md) to build the pinned runtime. Stop any inference process and check disk space. The script consumes a published BF16 GGUF, avoiding a Transformers conversion and avoiding compression of an existing low-bit quant. No network call occurs during the quantization step.

```sh
python3 tools/weights.py get bf16 q8
python3 tools/weights.py check bf16 q8
bash tools/quantize.sh balanced
bash tools/quantize.sh quality
cat .local/models/balanced.gguf.build
cat .local/models/quality.gguf.build
```

The exact procedure lives in tools/quantize.sh. Its essential operations are:

```sh
# Illustrative expansion, after setup. Use the script to retain provenance.
bin=.local/llama.cpp/build/bin
src=.local/models/Qwen3.5-4B-BF16.gguf
python3 -m iris.calibration > .local/calibration.txt
"$bin/llama-imatrix" -m "$src" -f .local/calibration.txt -c 512 --chunks 80 -ngl 99 -o .local/imatrix.gguf
"$bin/llama-quantize" --imatrix .local/imatrix.gguf --token-embedding-type q8_0 --output-tensor-type q8_0 "$src" .local/example.gguf Q5_K_M 4
```

- **Mixed precision.** K-quants already vary by tensor. Keep token embeddings in Q8_0 as an accuracy hypothesis for short identifiers and multilingual labels. Qwen3.5-4B declares tied embeddings. A separate output tensor may not exist. The output override applies only if present. Inspect the actual tensor summary before crediting a precision change. Keep norms, recurrent tensors and other exceptions at the backend's supported defaults.
- **Calibration.** The generator emits 400 deterministic synthetic examples across navigation, media, formatting and Chinese labels, including abstentions. It uses the ranking prompt. The 80 × 512 token cap is a pilot. Inspect processed chunk counts and warnings. It is text-only, and cannot establish visual accuracy. Never use the held-out eval file, personal transcripts or desktop captures for calibration. For a serious comparison, add a disjoint native fixture corpus, vary label order and distractors, and compare with an otherwise identical non-imatrix build. The script rebuilds the matrix for each candidate. Compare recorded hashes and reuse a verified matrix for controlled ablations if numerical variation appears.
- **Validation.** Confirm the BF16 checksum before reading. Check the quantizer's tensor inventory, embedding type, finite outputs, model family, stop tokens and chat template. Save compiler, SDK, build flags, runtime SHA, input/calibration/matrix hashes and output hash. The script records core hashes beside each output. Add toolchain data to the run record. A reproducible recipe does not guarantee bitwise identical Metal reductions.
- **Fallback.** If imatrix fails on a backend operation, capture the failure. Try CPU calibration with -ngl 0, then compare an explicitly labeled no-imatrix build if necessary. Never rename a stock file to pass a profile gate. Do not enable re-quantization. Too little disk space means stay on Q4 until space is available.
- **Speech precision.** Start with the pinned multilingual Q5_1 instead of a custom voice model. Measure command accuracy per language first. If speech errors dominate, compare original small before increasing model size. Do not apply GGUF K-quant flags to whisper.cpp's GGML format.

## Compare before adoption

```sh
# Terminal A, one profile per run. Stop with Ctrl-C between profiles.
bash tools/serve.sh balanced
# Terminal B, from this checkout
python3 -m iris.bench --repeat 5 > .local/balanced-run.json
```

Repeat for q4, quality and q8. The output file name is a human label. Verify the actual server startup path and digest. Repeat with the vision argument and the two synthetic images. See [EVAL.md](EVAL.md) for acceptance tests. Do not declare Q5 superior based solely on bits per weight, a general leaderboard or a fast token/s result.

## Ship without a server

The developer harness uses a fixed local port, local key and developer-selected model. It is for synthetic requests. For release link a pinned llama.cpp XCFramework or audited local C wrapper. Keep one worker with a serial queue per loaded model, no external endpoints. Load checked local files through a user-selected models directory. Reuse a fixed system prefix only within an approved scope. Tokenize via the embedded template, disable reasoning for ranking, enforce a grammar generated from eligible IDs, and cap output at 32 tokens. Invalidate the cache on scope and model change. Poll cancellation between decode batches. Use a separate whisper.cpp wrapper, avoid duplicate GGML symbol linkage by isolating speech in a signed local helper if necessary. Publish original software separately from weights.
