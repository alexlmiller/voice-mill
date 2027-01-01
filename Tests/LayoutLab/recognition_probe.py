"""Compare installed Parakeet-family models on the same synthetic phrases."""
import argparse
import json
from pathlib import Path
import subprocess
import tempfile
import wave

from fidelity import literal, vocabulary

# Heard form, desired form, phrase, cues, target, ordinary control, distractor with both cues.
# The distractor deliberately tests overcorrection even with topical context.
HOMOPHONES = [
    ("cash", "cache", "browser cash", ["browser", "clear"],
     "Please clear the browser cache before refreshing the page.",
     "Leave the cash in the top drawer until tomorrow.",
     "The browser shows a clear picture of the cash on the table."),
    ("cue", "queue", "printer cue", ["printer", "empty"],
     "The printer queue should be empty by now.",
     "The drummer gave me a cue to start singing.",
     "An empty printer tray is my cue to get more paper."),
    ("sequel", "SQL", "sequel query", ["database", "query"],
     "Can you run the SQL query against the test database?",
     "The sequel is even better than the original movie.",
     "Use the database query to find the title of the sequel."),
    ("palate", "palette", "color palate", ["color", "design"],
     "The color palette really makes the design stand out.",
     "The soup is too spicy for my palate.",
     "The color and design of the menu appeal to my palate."),
]
# Read the alias aloud. The project spelling is only expected on target clips.
NAMES = [
    ("night owl", "NightOwl", "night owl app", ["update", "app"],
     "Install the night owl app after the update.",
     "I have always been a night owl.",
     "As a night owl I can update the app after midnight."),
    ("paper trail", "PaperTrail", "paper trail project", ["open", "project"],
     "Open the paper trail project on the laptop.",
     "Keep a paper trail of all the transactions.",
     "Keep a paper trail for every open project."),
]
# Unseen sentences for the frozen entries above. For each alias, test a target
# keeping the phrase, a reworded target, a control and an ambiguous control.
HELD_OUT = {
    "cash": (
        "The browser cache filled up again overnight.",
        "Clear the cache in your browser before signing in.",
        "Does the machine still take cash after dark?",
        "Make it clear in the browser that we only accept cash."),
    "cue": (
        "My report is stuck in the printer queue again.",
        "Could you empty the queue for the downstairs printer?",
        "Wait for my cue before raising the curtain.",
        "An empty sheet coming out of the printer was our cue to stop."),
    "sequel": (
        "Which SQL query failed during the migration?",
        "The database team wrote a query in SQL last week.",
        "Would you watch a sequel to that comedy?",
        "The film database lists the sequel query under frequently asked questions."),
    "palate": (
        "I prefer a warmer color palette for the bedroom.",
        "The design team wants a palette with one bright color.",
        "That bitter taste lingered on my palate.",
        "The color of the plate and its design can fool your palate."),
    "night owl": (
        "Has anyone tried the night owl app on a tablet?",
        "The latest app update broke sync in night owl.",
        "My oldest kid is a night owl during the summer.",
        "Volunteers built a night owl app to track birds after sunset."),
    "paper trail": (
        "Access to the paper trail project expires tomorrow.",
        "Please open the project folder called paper trail.",
        "We left a paper trail of receipts for the inspector.",
        "For our history class we did a paper trail project on old records."),
}
VOICES = ("Samantha", "Daniel")


def clips(directory, panel, kinds):
    """Render each phrase once per voice for every decoder to share."""
    wav = directory / "sample.wav"
    for heard, write, _, _, *phrases in panel:
        for kind, phrase in zip(kinds, phrases, strict=True):
            expected = write if kind in ("target", "reworded") else heard
            for voice in VOICES:
                subprocess.run(["say", "-v", voice, "-r", "168", "-o", wav,
                                "--data-format=LEI16@16000", phrase], check=True)
                path = directory / f"{heard}-{kind}-{voice}.pcm"
                with wave.open(str(wav)) as f:
                    if f.getparams()[:3] != (1, 2, 16000) or not 0 < f.getnframes() < 59 * 16000:
                        raise ValueError("Invalid synthetic sample")
                    path.write_bytes(f.readframes(f.getnframes()))
                yield kind, expected, path


def candidates(raw, entries):
    unconditional = scoped = raw
    for entry in entries:
        pattern = literal(entry["heard"])
        unconditional = pattern.sub(entry["write"], unconditional)
        scoped = literal(entry["phrase"]).sub(
            lambda match: pattern.sub(entry["write"], match.group()), scoped)
    return raw, unconditional, vocabulary(raw, entries), scoped


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("speech", type=Path, help="SpeechReplay executable")
    parser.add_argument("models", nargs="+", type=Path, help="Installed local model directories")
    suite = parser.add_mutually_exclusive_group()
    suite.add_argument("--held-out", action="store_true", help="Test all six entries on new sentences")
    suite.add_argument("--names", action="store_true", help="Test custom spellings instead of homophones")
    args = parser.parse_args()
    panel = NAMES if args.names else HOMOPHONES
    kinds = ("target", "control", "distractor")
    if args.held_out:
        kinds = ("target", "reworded", "control", "distractor")
        panel = [(h, w, p, c, *HELD_OUT[h]) for h, w, p, c, *_ in HOMOPHONES + NAMES]
    entries = [dict(heard=h, write=w, phrase=p, cues=c) for h, w, p, c, *_ in panel]
    with tempfile.TemporaryDirectory(dir=args.speech.parent) as tmp:
        rows = list(clips(Path(tmp), panel, kinds))
        paths = "".join(f"{p}\n" for _, _, p in rows)
        for model in args.models:
            run = subprocess.run([args.speech.resolve(), model], input=paths, text=True,
                                 stdout=subprocess.PIPE, check=True, timeout=300)
            counts = {k: [0, 0, 0, 0] for k in kinds}
            for (kind, expected, path), line in zip(rows, run.stdout.splitlines(), strict=True):
                raw = json.loads(line)
                if not raw.strip():
                    raise ValueError("Empty transcript")
                for i, text in enumerate(candidates(raw, entries)):
                    counts[kind][i] += bool(literal(expected).search(text))
                print(model.name, path.stem, raw)
            print(model.name, "correct out of", len(panel) * len(VOICES),
                  "[raw, unconditional, contextual, phrase]", counts, flush=True)


if __name__ == "__main__":
    main()
