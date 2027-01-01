# Compare dictation layouts

From the repo root, run with Python 3.10 or newer. Choose unused output names.

```sh
python3 -B Tests/LayoutLab/test_lab.py
python3 Tests/LayoutLab/lab.py --ballot /tmp/layout.html
open /tmp/layout.html
```

Pick the version you'd send. The page groups identical versions, skips unanimous cases and reveals methods at the end. Reference is one editorial choice. Copy the results before reloading. Use `--suite design` or `--suite legacy` for other samples.

## Optional Apple comparison

Use Xcode with the macOS 26 SDK or newer and an available on-device system model. The two runners process invented text locally. Keep the JSONL files for replay.

```sh
runner=$(bash Tests/LayoutLab/build.sh) &&
python3 Tests/LayoutLab/lab.py --run "$runner" --model /tmp/labels.jsonl --prose /tmp/prose.jsonl --ballot /tmp/apple-layout.html
```

Omit `--run "$runner"` and choose a new ballot path to replay saved responses. If interrupted, keep incomplete output separate and retry with fresh paths.

## Reading the scores

The 20 design samples informed the rules. The 12 challenge samples were written independently after the rules were frozen. The 24 earlier [FormatLab](../FormatLab/README.md) passages test paragraphing on prose. All inputs already have punctuation and candidate boundaries. Pauses are invented for the first two sets. This isolates layout from recognition, segmentation and insertion.

- Flat joins with spaces. Conservative uses explicit cues, requests, email conventions and consecutive ordinals. Broad adds looser pivots and list cues. Pause splits at 1.8 seconds.
- Apple labels asks for one separator per gap, falling back to spaces on invalid answers. Apple prose runs the earlier paragraph prompt on flat text. It copies only blank lines at candidate boundaries when the word sequence matches ignoring case and punctuation.
- All renderings keep the original text. Numbered items keep their spoken ordinals on separate lines. Bullets add a hyphen. The scorer distinguishes ordinal items from plain lines even when they look identical.

Exact counts messages matching all labels. Correct counts intended non-space separators placed with the right type. Extra counts breaks at spaces. Missed counts spaces at breaks. Wrong type counts the remaining mismatches. Timings cover each local request and response, including the first request. Single-fragment messages skip inference.
