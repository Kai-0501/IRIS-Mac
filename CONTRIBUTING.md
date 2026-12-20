# Contributing

Start with [AGENTS.md](AGENTS.md) and the [security contract](SECURITY.md). Keep one observable behavior per change. Add an offline regression that fails on the old behavior. Run make test demo and, on macOS, make mac-test. CI performs no model downloads or permissioned desktop tests.

For a new adapter document its exact target, authority boundary, gesture, expected precondition and postcondition, interruption path, error handling and manual fallback. Include a disposable fixture and a test in which the target changes before approval. A helpful refusal is preferable to guessing.

For a new model report the exact source and license, hash, quant recipe, prompt format, run conditions and error breakdown on both the existing cases and new held-out examples. Keep calibration and evaluation disjoint. Never commit model weights, signing data, transcripts, private screenshots or logs containing real user content. For security matters follow SECURITY.md.
