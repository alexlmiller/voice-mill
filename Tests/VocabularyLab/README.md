# Vocabulary lab

Run two separate checks on a Mac with macOS 26+, Xcode, Python 3.10+, the Samantha and Daniel system voices, and locally installed speech assets. Use the repo root. Adjust model paths for your checkout or omit unavailable engines. The scripts do not install models or change app settings.

```bash
set -e
python3 -B Tests/VocabularyLab/test_score.py
d=$(bash Tests/VocabularyLab/build.sh)
"$d/insertion" Tests/VocabularyLab/case.txt
panel=$(mktemp -d "$d/vocab.XXXXXX")/audio
python3 -B Tests/VocabularyLab/capture.py "$panel"
for model in fluid-speech-mini fluid-speech-pro parakeet; do
  "$d/speech" ".build/models/$model" <"$panel/paths" >"$panel/$model.jsonl"
done
"$d/apple" <"$panel/paths" >"$panel/apple.jsonl"
python3 -B Tests/VocabularyLab/score.py "$panel" "$panel"/*.jsonl
```

Use synthetic inputs only. The speech command receives text on its command line. Audio and transcripts stay in checkout build storage. See [cleanup guidance](../../AGENTS.md).

## Recognition

[The panel](panel.json) has 20 development and 40 test sentences. Keep both voices for a sentence in the same split. Tune on development cases. Replace test cases before tuning on any observed failures. The voices share prompts, so 80 test clips represent 40 distinct sentences.

The [offline replay](../FormatLab/Speech.swift) adds its standard silence tail. [Apple replay](AppleReplay.swift) requires the SpeechTranscriber route. These measure individual engines before Smart Clean, dictionary corrections or cursor polish. They cannot establish real-world accuracy, latency or the winner of a live race between engines.

Read the JSON lines by engine, split and category. Scoring ignores punctuation except internal apostrophes and normalizes curly apostrophes.

- `clean` counts identical word sequences including case. `edits` counts word insertions, deletions and substitutions. `lexical` ignores case. Contractions and compound word spacing can count as errors.
- `exact` and `folded` count annotated token sequences found anywhere in the clip with and without case sensitivity.
- `proposed` and `case_pass` repeat the case-sensitive edit and term counts after restoring known lowercase phrases from [the list](case.txt). `improved` and `harmed` compare per-clip edit counts. Only seven test prompts contain applicable terms when lowercased. None of the ambiguity controls exercise this rule.

## Insertion

[The probe](Insertion.swift) feeds already correct names to the [final formatter](../../Shared/Formatting/FormatterPipeline.swift) after “Meet in ” and separately at the start of a Very Casual message. It compares an empty dictionary with protecting the first word of a matched phrase. It checks near matches and ordinary prose separately. This isolates capitalization loss in one stage. It does not measure how often these cursor contexts occur.

## Daily use

Keep scripted challenges separate from typical dictations. For opt-in [iPhone feedback](../../Shared/Feedback.swift), report observable words, unchanged spans and lost follow-up separately. Edits per 100 observable words include intentional rewrites. The current counters group capitalization and punctuation together. Mac history ends before user edits. A future evaluation should distinguish case, punctuation and word changes and compare fresh speech across days and tasks before enabling substitutions.
