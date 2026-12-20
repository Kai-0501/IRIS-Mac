# Verification ledger

## 2026-12-15 SGT · implementation starter

Tested code revision **06e071eb730e97484663ce41809d6b11feb0137c** on Linux with Python 3.12.16. The next commit adds this ledger. Recheck HEAD and any later changes before relying on these results.

| Check | Result |
|---|---|
| make test demo | 23 Python tests passed, shell syntax checks passed, demo printed highlight n3 |
| click Grid in practice Act | Asked for affirmative review and simulated n1 once |
| click Send in practice Act | Returned manual |
| Calibration generator | Two runs identical. SHA-256 e63b2e6d065a26b303ff0fb5731c5d8758b2292257d1d9fb794f5294695107aa |
| Benchmark scoring | Synthetic expected answers exercised 32 cases including 11 abstentions. No model was evaluated. |
| File and command-line plumbing | A throwaway clone with a space in its path, fake downloads and stub binaries exercised the downloader, both quant scripts and all four launch profiles with and without vision. Local key mode 0600 verified. No real weights or GPU involved. |
| Runtime source review | Checked pinned llama.cpp arguments, server response schema, quantizer options, and whisper.cpp CLI flags. Actual builds are pending. |
| Mac build and XCTest | Not run. This host lacks Swift, the Apple SDKs, Metal and access to a Mac desktop. |
| Model files and latency | Published SHA-256 values recorded. Actual downloads, hash verification against downloaded bytes, custom quantization, speech quality, vision, latency, battery and footprint remain unmeasured. |
| Live control | Not implemented. No actual user application was controlled. |

**Resume.** Run [START.md](START.md) section 1 on the M5. Verify the native practice app first. Continue with [M1](PLAN.md#m1--a-real-guide) on a disposable fixture. Real permission grants, publication and app distribution are outside this verification. No GitHub Actions run is claimed.
