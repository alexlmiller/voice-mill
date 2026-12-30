# Tap decoder evaluation

Run `make shadow-parity` from the repo root to check the practice decoder against the [build 33 reference](reference.sh) and [Python search](decoder.py). This runs offline with Xcode and Python 3.10+.

## Reproduce the benchmark

```sh
make decoder-lab-fetch
make decoder-lab
make decoder-lab-verify
```

Only [fetch](fetch.sh) needs the network. It downloads public typing data, including Google Tap Typing (CC BY 4.0), Noisy Typing, mobile email and York phrases. To include SymSpellSwift and BERT-Tiny, add `EXTRAS=1` to all three commands. These optional tests require uv, Python 3.12 and about 2 GB of scratch space.

Verification compares the checkout’s scratch file `decoder-33/results.csv` with the [reference results](results.csv). Keep individual traces and downloads out of commits.

## Interpret the results

Both experimental decoders reconsider words the keyboard left unchanged. `supplement` uses tap positions and one following word. `gated` also requires an unknown word and strong touch evidence.

| Remaining character errors | Build 33 | `supplement` | `gated` |
| --- | ---: | ---: | ---: |
| 480 phone trials | 1,238 | 1,078 | 1,169 |
| 1,092 simulated abbreviation and rare-word trials | 13 | 100 | 20 |

Both improved the phone results but damaged deliberate spellings. They run only in practice and never edit the field or train personalization.

For a phone comparison, enable **Autocorrect** and **Typing shortcuts → Use next word for corrections** in **Dictate**. Complete [Test → Type](../../README.md#calibrate-and-share-results) without editing or switching layouts. In `signals.decoderComparison`, compare each policy’s total `errors` with `baselineErrors` over the same `units`. Check `lostWords` and `decoderMS` by layout. `signals.decoderSkipped` explains excluded phrases.
