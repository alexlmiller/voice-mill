# Offline tap decoder comparison

Keep build 33’s automatic repairs. **Test the additional readings as suggestions first.** Using tap positions and one following word helped across three phone studies. Even the stricter policy changed six extra deliberate abbreviations in the simulated edge test, including `tbd` → `the`. Only the practice comparison runs on the phone.

## Duo practice replay

Run `make shadow-parity` for the native practice tests and the comparison with the pinned release and Python search. No downloads are needed. The Swift version traverses the mapped, double-folded trie and also protects personal spellings. The parity cases sample this search and do not prove equivalence on every input.

Both readings add proposals only where the release kept the literal token. Practice records the source index of each split during replay. Both readings preserve the split and use the original tap offsets for surrounding words. Unexplained boundary changes invalidate the comparison. The frozen offline benchmark lacks split metadata and keeps the whole release result on boundary changes. Practice estimates pitch from interior W/E and W/S centers so the outside margins affect only edge targets. `supplement` uses one following word and a 1.5 score margin. `gated` also requires a dictionary miss and a tap cost below 4.5. The experimental search checks a 100 ms deadline between words. Neither reading feeds suggestions or learning.

Sum each policy’s `errors` over the same `units` as `baselineErrors` for letter-and-space error rates. `evaluatedWords` counts unchanged source tokens eligible for proposals. `protectedSplits` counts source tokens expanded by the release. `changes` counts additional token replacements. `gainedWords` and `lostWords` count target positions matched only after or only before each overlay. Review losses even when total errors fall. `replayMS` and `decoderMS` time the control and the shared search separately. The equality check uses a round-specific digest in the temporary reply. The saved comparison contains only counts and times.

## Reproduce

The snapshot includes the differing build 33 sources under `Build33/`. The reference script checks those and the shared inputs against a manifest before running. Demo names and app identifiers are anonymized.

Run from the repo root on macOS with Xcode and Python 3.10 or later.

```sh
make decoder-lab-test
make decoder-lab-fetch
make decoder-lab
make decoder-lab-verify
```

The first command runs the offline release and decoder tests. The fetch step downloads the public test corpora. To include both optional challengers, run the last three commands with `EXTRAS=1`. This needs uv and an installed Python 3.12. Allow about 2 GB of scratch space with extras. Only the fetch step needs the network. It installs into a local environment and leaves app dependencies unchanged.

The last step compares `.build/decoder-33/results.csv` with the [reference run](results.csv). The default run omits `tiny` and `symmetric`. All downloads, the extracted reference, per-phrase output and fit diagnostics are disposable under `.build/decoder-33`. Save the aggregate CSV before cleaning that directory. No phone text is required.

## Results

Each cell counts remaining character edits in the same phrases. Lower is better.

| Replay | Phrases | Build 33 | Joint, one word ahead | Add to build 33 | Require touch evidence |
| --- | ---: | ---: | ---: | ---: | ---: |
| Phone, explicit space | 480 | 1,238 | 1,107 | **1,078** | 1,169 |
| Phone, excluding control prompts | 380 | 953 | 856 | **826** | 898 |
| iPhone pilot | 898 | 2,737 | **1,704** | 1,834 | 2,379 |
| iPhone sighted | 266 | 213 | **140** | 147 | 181 |
| Later Google blocks | 537 | 759 | **489** | 521 | 596 |
| Missing-space stress | 940 | 4,912 | **4,593** | 4,610 | 4,784 |
| Clean mail, York and practice | 1,032 | 5 | **0** | 5 | 5 |
| Clean abbreviations and rare words, simulated touches | 1,092 | **13** | 88 | 100 | 20 |

On the 480 phone trials (24 participants, 14,869 units), `supplement` reduced the character error rate from 8.33% to 7.25%. It improved 109 phrases, worsened eight and left two participants worse overall. `gated` reached 7.86%, improved 41 phrases, worsened one and left no participant worse overall. Paired 95% intervals for the reductions were 0.64–1.57 and 0.25–0.72 percentage points. These are exploratory comparisons with multiple variants, without correction for model selection.

The iPhone cohorts were evaluated after freezing the shortlist. Excluding prompts present in the earlier cohorts left 415 pilot and 130 sighted trials. The stricter policy reduced errors from 1,009 to 889 and from 81 to 70, respectively. No phrases regressed on those subsets. The full pilot includes one regression. Studies have different tasks, keyboards and repeated prompts. Keep their scores separate.

## What helped

- **Coordinates.** With the same native candidates and context, replacing hard key labels with relative tap costs cut phone errors from 1,228 to 1,148. Searching prefixes for alternative letters and a missing or mistapped space cut that to 1,123. Without coordinates that search got 1,222.
- **Timing.** Ranking the current token with zero, one or two following raw words yielded 1,132, 1,123 and 1,125 errors. Jointly decoding the corresponding windows yielded 1,126, 1,107 and 1,109. Waiting for two words showed little additional value. Merging two tokens helped simulated extra spaces (375 → 177) but made no difference on the main phone set.
- **Search.** On 244 wrong tokens with unchanged boundaries, native lookup and [SymSpellSwift](https://github.com/gdetari/SymSpellSwift/tree/88c49ac41624cd69ce7bcb14ce5a3164aaf417b4) both supplied 234 intended words. SymSpell had 1,149 errors versus 1,148 native. One Mac process run over 6,286 unique inputs including startup, dictionary setup and output took 2.87 s and 150 MB peak RSS versus 0.72 s and 14 MB native. These are batch costs. SymSpell used distance two and native search also allows restricted distance three.
- **Language.** A dictionary character trigram scored 1,123. [BERT-Tiny](https://huggingface.co/google/bert_uncased_L-2_H-128_A-2/tree/30b0a37ccaaa32f332884b96992754e246e48c5f) scored 1,122 and broke three words in clean mail and York. It reranked single-wordpiece candidates among the top eight with up to ten preceding and two following words. This only tests that frozen model and scorer.
- **Learning.** Fitted weights and margin yielded 1,109 but broke one correct phone word. Relaxing the margin alone also yielded 1,109. At a fixed 1.5 margin learned weights scored 1,121. The larger gain on familiar Google prompts (530 → 449) did not carry over. Personal offsets reduced Google errors from 530 to 469. Only that study supplied earlier calibration blocks.

## Method and limits

- [Build 33](Reference.swift) uses the unmodified `duo-1.0-33` Swift `Words.replay` and `PracticeDiff.typing`, default profile and simulated end-of-input flush. Both paths start with the same hard key stream. Only the spatial variants additionally see coordinates. Neither simulates UIKit, device dictionaries, manual choices or unsent edits.
- [Decoder](decoder.py) keeps the original word, ranks substitutions, transpositions and single gaps, and searches up to 32 prefix states. Joint search keeps eight local alternatives plus the literal, commits once and bounds the suffix at two tokens. `supplement` applies one-word-delayed proposals only where raw and release spans still correspond and the release left the word alone. `gated` additionally requires actual coordinates, an unknown word and tap cost below a nominal adjacent-key substitution. It falls back to the release on text-only samples. The stand-alone decoder skips capitalized tokens and rejects a whole input containing non-prose characters, so it cannot replace the keyboard’s capitalization and contraction handling.
- [Google Tap Typing](https://github.com/google-research-datasets/tap-typing-with-touch-sensing-images/tree/b7a6d7fb3d2ce9f8d5bb24ec492a720636da7bd4) ([CC BY 4.0](https://creativecommons.org/licenses/by/4.0/)) uses the first aligned touch at every position. The reference reproduced 1,400 edits in 29,063 units. Pairwise logistic fitting used 367 early trials from 12 users, then 139 from four other users for margin selection. Only aligned, same-boundary tokens supplied ranking labels. All 537 later trials repeat earlier prompts. Personal centers use early blocks only.
- [Vertanen and Kristensson’s Noisy Typing, IUI 2023](https://www.keithv.com/pub/noisytyping/) ([archive](https://zenodo.org/records/24225302)) uses first observations in surviving chunks of unaligned test sentences with unlocked taps. Primary `vt_exp2/space` has zero prompt overlap with Google and 100 with clean controls. `vt_exp3/normal` has about half the target spaces and is reported separately. Confirmation uses `vt_pilot1` and sighted `eyesfree_exp1`. Disjoint rows compare normalized phrases. Prior exposure in language-model pretraining is unknown.
- Clean controls use [mobile mail](https://www.keithv.com/software/enronmobile/), [York](https://www.yorku.ca/mack/phrases2.txt) and the active practice deck. Synthetic cases vary two nearby letters, omit a space or add one. The deliberate abbreviation and rare-word set is repeated with uniform simulated touches inside the correct keys. These adversarial cases do not estimate daily error rates.
- [Metrics](evaluate.py) count letters and spaces for character error rate. `clean` counts zero-error phrases, `exact` also requires case and punctuation after trimming. `broken` and `repaired` compare aligned word positions with raw input. `lost_vs_33` and `gained_vs_33` use the release instead. Repeated words can admit multiple alignments. Rank diagnostics cover only wrong words with identical token spans. Intervals resample participants 2,000 times with a fixed seed.

Before enabling automatic changes, compare both decoders on fresh Duo practice taps with the release alone editing text. Measure false changes, undo, latency and memory by layout. Test key spacing separately with real typing. Replaying recorded touches cannot measure how a different visual layout changes aim.
