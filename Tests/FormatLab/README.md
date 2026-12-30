# Dictation formatting against build 37

This is a local experiment after Stop. The app, its dependency graph and the installed recognition model are unchanged. [Aggregate scores](results.csv) are the only saved benchmark outputs.

## Findings

**Try `edge-cue` in shadow mode on the phone first.** It fixed 6 of 7 false stops at 1,200 ms pauses. No false stops occurred at the same 16 gaps at 100 ms. It preserved all 128 clean practice messages, 32 name controls and 30 protection/command cases. It found 13 of 32 missing stops before surviving capitals, but none in the 128 practice cases with the next word normalized. It made no improvement on the 16 longer recordings. The small model weighs 7.5 MB, excluding its vocabulary and runtime.

| Method | Sentence errors on 48 recordings | Fixed / newly broken | Errors on common panel | Clean practice messages changed | Audio p95 ms |
|---|---:|---:|---:|---:|---:|
| Build 37 | 13 | 0 / 0 | 57 | 0 | 1.9 |
| Edge | 68 | 9 / 64 | 138 | 85 | 11.5 |
| FullStop | 32 | 8 / 27 | 65 | 63 | 39.5 |
| SaT | 54 | 10 / 51 | 83 | 33 | 45.0 |
| Three-model agreement | 10 | 7 / 4 | 27 | 10 | 97.6 |
| `edge-cue` | 7 | 6 / 0 | 42 | 0 | 12.6 |
| `pair-supported` | 7 | 6 / 0 | 34 | 0 | 52.6 |
| Apple full text | 9 | 6 / 2 | 21 | subset only | 2,134 |
| Apple hybrid | 9 | 4 / 0 | 44 | subset only | 2,146 |

`pair-supported` recovered 30 of the 128 missing practice boundaries. It needed about 622 MiB peak process memory versus 87 MiB for `edge-cue`, with no additional audio repairs. Simply raising the context threshold to 100× fixed only one of the seven false stops and still joined a real sentence. Requiring a three-word phrase retained six fixes and protected that sentence.

**Keep paragraphing optional.** Apple’s break-only projection found 11 of 32 reference breaks in audio with zero false breaks. It found 5 of 12 in the 16 text-only flat messages. On the entire panel it added one incorrect break. The midpoint and SaT-ranked alternatives produced 34 and 28 false breaks respectively on audio. The faster numbered prompt yielded 73 invalid choices on 80 attempts. Full-text Apple had the lowest panel error count, but introduced four sentence errors and changed five previously exact messages. Of 114 eligible panel cases, 13 rejected proposals and three failures fell back to build 37. The hybrid also lost two otherwise valid audio repairs to its all-or-nothing fallback.

Measured on an M1 Pro running macOS 27.2.1. Results are exploratory. The injections exaggerate error frequency, the recordings use synthetic voices, and paragraph labels reflect one editorial choice. Before enabling any automatic edits, collect consented human examples with real pauses and intentional short sentences, measure cold and warm costs on the Duo, and compare clean-message regressions, commands and user preference against build 37.

## Reproduce

From the repository root on macOS, use Xcode with the Swift compiler, Python 3.12+, full Git history and the matching Parakeet model. The optional Apple runner uses the macOS 27 SDK and requires an available on-device system language model. The audio tests use the installed Samantha and Daniel voices.

~~~sh
make format-lab-verify      # check committed totals, no downloads
make format-lab-test        # pinned cleanup, fixtures and local baselines
make format-lab-fetch       # optional network step, uv with a local Python 3.12
make format-lab APPLE=1     # omit APPLE=1 to skip the system model
~~~

`FORMAT_MODEL=/path/to/parakeet` overrides the primary checkout’s `.build/models/parakeet`. The fetch step installs binary wheels in an isolated environment and verifies the download hashes in [fetch.sh](fetch.sh). Allow about 2 GiB of free space in addition to the existing recognition model. Inference uses local files. No microphone, dictation history, device preferences or network service is needed.

Inspect `format-37/full/scores.csv` under the directory printed by `python3 scripts/apple-storage.py root` and per-method JSONL there before retaining a new aggregate snapshot. Never commit the scratch directory. Once finished, remove only that `format-37` directory, including synthesized audio, model responses, the environment and downloads.

## Protocol

* [build.sh](build.sh) compiles the checksum-verified sources from the sanitized build 37 snapshot `1f20cd2`. Swift runs `Cleanup.apply` with fresh release defaults plus the fixture dictionary where specified. The audio pass checks the release model manifest and uses the release Core ML backend, 200 ms tail and segment joining. It omits capture and insertion.
* Every non-Apple method gets **558 cases**. The release supplies 128 two-sentence examples, each clean, with one extra stop and with one missing stop. There are 16 longer messages with paragraph marks removed and another 16 with injected boundary errors, 24 controls and 6 command/dictionary examples. A later challenge adds 32 proper-name examples, each clean and with a period removed before an intact capital.
* The **48 recordings** use 24 invented passages. In [messages.txt](messages.txt) the vertical bar marks an internal pause and the slash an intended paragraph. Concatenate identical waveform halves with 100 or 1,200 ms of silence. In [long.txt](long.txt) the internal pause is 850 ms in both copies. Prepend 1,500 ms of silence to one copy to shift speech across the recognizer’s 15-second windows. Each passage uses one voice. The 48 observations are paired across two synthetic voices.
* **Panel** is the same 134 cases for all approaches, including Apple. It contains every sixteenth practice example in each of its three forms, both versions of the 16 messages, controls, commands and all recordings. The later name challenge is outside the panel. The Apple runs reuse one response per distinct eligible prompt. The input has no target, prompt ID, pause position or expected break. Results for groups overlap, so do not add the aggregate rows together.
* A sentence error is a missing or extra internal stop (`.?!`). `fixed` and `broken` count changes against build 37 at the same gaps. `mark_error` includes wrong stop types and commas. `case_error` compares the next word. Paragraphs require a blank line at the annotated gap. Only consecutive word pairs aligned to the reference ignoring case count. The final mark affects exact match only. `damaged` counts exact messages that changed, even a comma. Do not use exact match alone to judge readability.
* `p50_ms` and `p95_ms` measure elapsed time per non-bypassed case including failures. Build 37 times cleanup. Others time the extra pass, excluding model initialization. Apple includes request round trip, reweighted for duplicates. The hybrid adds the measured small-model time to cached Apple latency. `process_mib` is peak macOS process RSS including Python and libraries, unavailable for Apple services. Phone memory and end-to-end latency remain unmeasured.

## Candidates and safeguards

All candidates start from release cleanup. The guard bypasses hard line breaks, mixed-case tokens, digits, URLs, the product name and unsupported text. Failures and rejected proposals keep the original. The validator enforces the same words in the same order ignoring case. It cannot guarantee proper-name casing or preserved meaning.

* `context` compares the next two words with and without left context using the release keyboard trigram model. `balanced` adds one break near the middle of long messages with at least four sentences and 12 words per side.
* `edge` uses [Edge-Punct-Casing](https://huggingface.co/frankyoujian/Edge-Punct-Casing) via sherpa-onnx int8. `fullstop` reads [English FullStop](https://huggingface.co/1-800-BAD-CODE/punctuation_fullstop_truecase_english) post-punctuation labels at word ends. `sat` uses [SaT-3l-sm](https://huggingface.co/segment-any-text/sat-3l-sm) at 0.25. All three get lowercase words with punctuation removed and project marks onto the original words with shared sentence casing. This leaves truecase predictions unused.
* `pair` requires Edge and FullStop agreement. `unanimous` also requires SaT. `pair-balanced` and `pair-sat` add either the midpoint or the highest SaT score above 0.5 at an eligible sentence end. The SaT score estimates sentence boundaries, with no topic training here.
* `edge-guard` and `pair-guard` additionally require a 10× context margin. `edge-join` only removes periods. `edge-strict` increases the join margin to 100×. `edge-supported` and `pair-supported` require an observed three-word phrase spanning each join at 10×. `edge-cue` adds stops to the supported joiner only where Edge agrees with an existing capital, excluding common protected words. These refinements were exploratory after inspecting earlier results.
* `apple` requests the complete formatted text from the local system model with greedy decoding. `apple-breaks` projects only validated blank lines at existing stops. `apple-index` asks for a sentence number or zero. `apple-hybrid` combines `edge-cue` with that full-text paragraph projection on long inputs, reverting the whole proposal if validation fails. The hybrid operates on the same original input for both decisions.
