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

## Replay the prototype

On a Mac with the macOS 26 SDK, run from the repo root. This tests Swift cleanup followed by punctuation, list and paragraph rules. The baseline uses default dictionary entries. Neither path runs the full shipping app.

```sh
python3 -B -m unittest discover -s Tests/LayoutLab
runner=$(bash Tests/LayoutLab/build-replay.sh --speech) &&
python3 -B Tests/LayoutLab/prototype.py "$runner"
```

For speech replay, use an existing Parakeet model and installed Samantha and Daniel voices. This synthesizes the 32 newer invented examples, transcribes them locally and removes temporary audio. Use fresh output paths.

```sh
python3 -B Tests/LayoutLab/synthetic.py "$runner/speech" .build/models/parakeet > "$runner/synthetic.json" &&
python3 -B Tests/LayoutLab/prototype.py "$runner" --synthetic "$runner/synthetic.json" --ballot /tmp/speech.html
```

For private text, pipe a JSON array of strings to `python3 -B Tests/LayoutLab/prototype.py "$runner" --stdin`. It reports counts only and disables ballot export. Keep private text out of command arguments, synthetic fixtures and ballots. Add `--apple` to try punctuation suggestions from the on-device system model on eligible inputs.

Counts measure changes. Check the actual item boundaries and meaning before judging quality. The prototype assumes sentence punctuation, leaves existing multiline layout alone and can misread embedded obligations or ordinary commas as lists. The rules were developed with these fixtures. Use fresh speech to assess generalization.

## Time the three candidates

Use a Mac with an available Apple system model and the macOS 26 SDK. Input is a JSON array of objects with unique string `id` and `rawText`. Set `privateDir` to an existing private directory. Use invented samples or a private file outside Git. **The new output file contains formatted transcripts.** Keep it private and delete it when finished.

```sh
runner=$(bash Tests/LayoutLab/build-bench.sh) &&
python3 -B Tests/LayoutLab/benchmark.py "$runner" --out "$privateDir/results.jsonl" < "$privateDir/input.json"
```

The runner creates the output with owner-only permissions. It prints progress and aggregate times.

All candidates apply Mac spoken commands, a default product name rule and narrow correction rules. Existing line breaks bypass the next stage.

- Rules applies the second deterministic prototype.
- Apple formats the whole passage on device.
- Hybrid runs Rules first and asks Apple to format only the longest remaining block if it contains at least 55 words and no internal line break.

Both model paths fall back on errors or changes to words or numeric quantities. The check allows case changes, sequential numbered list prefixes and other punctuation edits and cannot guarantee meaning or correct formatting. The rules also make assumptions about spoken commands, restarts and list structure.

The script warms each path and shuffles three passes. Timings include the local Swift process round trip, formatting, validation and fallbacks. They exclude startup, speech recognition, insertion and file writes. Compare median and nearest-rank p95 on the same inputs. Live dictation can process segments while recording, so recorded app times measure a different interval.

## Compare cleanup without rewriting

Run the same benchmark with `--fidelity`. It compares the previous Rules prototype with Clean, which checks the layout against the cleaned words and numbers. Neither candidate requests model inference. Use the same runner and a new output path.

```sh
python3 -B Tests/LayoutLab/benchmark.py "$runner" --fidelity --rounds 10 \
  --out "$privateDir/fidelity.jsonl" < "$privateDir/input.json"
```

Add `--vocabulary "$privateDir/context.json"` to include Context. Each entry needs one unambiguous occurrence of the heard phrase and all cue phrases in the same dictation. For example, a private vocabulary could contain

```json
[{"heard":"signal","write":"Signal","cues":["chat","messages"]}]
```

The checks start after spoken commands, explicit correction rules and optional vocabulary. List markers and connectors at item boundaries may change. Quoted or repeated speech can bypass cleanup. Inspect wording, especially uncertainty, names and numbers, before judging readability. A matching word sequence alone cannot establish that the intended meaning survived.
