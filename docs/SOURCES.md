# Evidence register

Checked 15 December 2026, Singapore time. Vendor comparisons are attributed. Proposed thresholds, model selections and design choices belong to IRIS. No published result substitutes for the local evaluation.

## Product

- [OpenAI launch article, 14 December 2026](https://openai.com/index/meet-skydive/) covers interaction, audio/video streaming, comparisons, usage estimates and limitations.
- [Mac user guide](https://help.openai.com/en/articles/20001745-using-skydive-on-your-mac) describes the consent flow, shortcuts, annotations, interruptions, settings and shared usage.
- [Rate card](https://help.openai.com/en/articles/12642688-chatgpt-rate-card-plus-and-pro-plans) explains the listening meter and purchased credits. [ChatGPT Learn](https://learn.chatgpt.com/docs/features/skydive) describes switching input modes and live guidance.

## Models and runtimes

- [Qwen3.5-4B model card](https://huggingface.co/Qwen/Qwen3.5-4B), [model config](https://huggingface.co/Qwen/Qwen3.5-4B/blob/main/config.json) and [ggml-org GGUF files](https://huggingface.co/ggml-org/Qwen3.5-4B-GGUF/tree/main). The manifest pins content by SHA-256. The Qwen resolve URLs use main and fail verification on drift. Review Apache-2.0 and notices before redistributing any derivative.
- Upstream SHA-256 fields for [BF16](https://huggingface.co/ggml-org/Qwen3.5-4B-GGUF/blob/main/Qwen3.5-4B-BF16.gguf), [Q4_K_M](https://huggingface.co/ggml-org/Qwen3.5-4B-GGUF/blob/main/Qwen3.5-4B-Q4_K_M.gguf), [Q8_0](https://huggingface.co/ggml-org/Qwen3.5-4B-GGUF/blob/main/Qwen3.5-4B-Q8_0.gguf) and [vision projector](https://huggingface.co/ggml-org/Qwen3.5-4B-GGUF/blob/main/mmproj-Qwen3.5-4B-Q8_0.gguf). They are distinct from Xet object identifiers.
- [llama.cpp b13144](https://github.com/ggml-org/llama.cpp/releases/tag/b13144), [source commit](https://github.com/ggml-org/llama.cpp/commit/279ba5e94eafd82b0ef120dcfae8ba09af4ddc12), [argument handling](https://github.com/ggml-org/llama.cpp/blob/b13144/common/arg.cpp), [server schema](https://github.com/ggml-org/llama.cpp/blob/b13144/tools/server/README.md), [quantization](https://github.com/ggml-org/llama.cpp/blob/b13144/tools/quantize/README.md), [importance matrix](https://github.com/ggml-org/llama.cpp/blob/b13144/tools/imatrix/README.md) and [build](https://github.com/ggml-org/llama.cpp/blob/b13144/docs/build.md).
- [whisper.cpp v1.9.4 CLI](https://github.com/ggml-org/whisper.cpp/blob/v1.9.4/examples/cli/cli.cpp), [build and format](https://github.com/ggml-org/whisper.cpp) and [small Q5_1 file](https://huggingface.co/ggerganov/whisper.cpp/blob/c521a4b02f422512d734391fdf08bb08c0862f68/ggml-small-q5_1.bin). Local Whisper inference requires no hosted Whisper service.
- [Offstage macOS grounding v2 MLX 8-bit](https://huggingface.co/exla-ai/offstage-macos-ground-v2-4b-mlx-8bit) provides the publisher's benchmark sets, hardware, coordinate convention and runtime notes. [GUI-Owl-1.5-4B-Instruct](https://huggingface.co/mPLUG/GUI-Owl-1.5-4B-Instruct) is an optional comparison. Review upstream licenses, base weights and redistribution terms separately.

## Native interfaces

- [AX trust](https://developer.apple.com/documentation/applicationservices/1459186-axisprocesstrustedwithoptions), [attribute reads](https://developer.apple.com/documentation/applicationservices/1462085-axuielementcopyattributevalue), [AX actions](https://developer.apple.com/documentation/applicationservices/1462091-axuielementperformaction).
- [ScreenCaptureKit filters](https://developer.apple.com/documentation/screencapturekit/sccontentfilter), [single screenshots](https://developer.apple.com/documentation/screencapturekit/scscreenshotmanager), [streaming](https://developer.apple.com/documentation/screencapturekit/scstream), [Vision bounding boxes](https://developer.apple.com/documentation/vision/boundingboxproviding/boundingbox).
- [Event monitoring](https://developer.apple.com/library/archive/documentation/Cocoa/Conceptual/EventOverview/MonitoringEvents/MonitoringEvents.html), [microphone use description](https://developer.apple.com/documentation/bundleresources/information-property-list/nsmicrophoneusagedescription), [AVAudioNode](https://developer.apple.com/documentation/avfaudio/avaudionode). Verify symbol availability, entitlement requirements and permission presentation in the target SDK before packaging.
