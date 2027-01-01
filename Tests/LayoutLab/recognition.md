# Test vocabulary without changing the app

On macOS 26 with Xcode, Python 3.10+, Samantha and Daniel installed, run from the repo root. Omit any model directories you don't have.

```sh
runner=$(bash Tests/LayoutLab/build-replay.sh --speech) &&
models=(.build/models/{parakeet,fluid-speech-mini,fluid-speech-pro}) &&
python3 -B Tests/LayoutLab/recognition_probe.py "$runner/speech" "${models[@]}" &&
python3 -B Tests/LayoutLab/recognition_probe.py --names "$runner/speech" "${models[@]}" &&
python3 -B Tests/LayoutLab/recognition_probe.py --held-out "$runner/speech" "${models[@]}"
```

The [probe](recognition_probe.py) gives Parakeet, Fluid Speech Mini and Fluid Speech Pro the same audio. Scores count transcripts containing the expected term, ignoring case. Each column covers 12 clips replayed on three models. The last three rows simulate edits after recognition.

## Initial examples

The first two runs synthesize 36 clips. We chose the exact phrases after seeing examples.

| Method | Target | Ordinary usage | Ordinary usage with both cues |
| --- | ---: | ---: | ---: |
| Raw speech recognition | 23/36 | 36/36 | 21/36 |
| Always replace the alias | 33/36 | 0/36 | 0/36 |
| Require both topic words anywhere | 33/36 | 36/36 | 0/36 |
| Require an exact phrase | 33/36 | 36/36 | 21/36 |

Raw recognition got 23 of 24 technical terms and none of the 12 custom spellings. Nine gains came from joining words in project names. One fixed “printer cue” to “printer queue.” Both topic words can appear in unrelated speech, as in “An empty printer tray is my cue to get more paper.”

## Held-out sentences

The final run keeps the six entries and scoring rules fixed. Two voices read 24 new sentences. Each first target keeps the exact phrase and omits a topic word. Each reworded target keeps both topic words and breaks the phrase. Three of the six ambiguous controls contain an exact phrase.

| Method | Target with phrase | Reworded target | Ordinary usage | Ambiguous usage |
| --- | ---: | ---: | ---: | ---: |
| Raw speech recognition | 24/36 | 22/36 | 34/36 | 24/36 |
| Always replace the alias | 36/36 | 36/36 | 0/36 | 0/36 |
| Require both topic words anywhere | 24/36 | 36/36 | 34/36 | 13/36 |
| Require an exact phrase | 36/36 | 22/36 | 34/36 | 12/36 |

Exact phrases corrected 12 targets and broke 12 previously correct controls. For example, a generic “night owl app to track birds” became a specific product name. Topic words corrected 14 targets and broke 11 controls. These synthetic stress tests cannot estimate accuracy on spontaneous speech.

Try user-approved multiword [dictionary rules](../../Shared/Correction.swift) first. Validate them on natural recordings with ordinary uses and ambiguous phrases. Separately compare identical audio with and without [Apple hints](../../Shared/Offline.swift). The [iPhone](../../Speech/Channel.swift) and [Mac](../../Mac/Engine/MacSpeechEngine.swift) Parakeet and Fluid decoders currently receive audio alone.
