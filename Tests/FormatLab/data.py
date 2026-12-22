"""All candidates see the same Swift cleanup output. Targets never enter inference."""
import json
import re
import subprocess
from replay import messages, ROOT, LAB


def practice():
    code = (ROOT / "source/Shared/Calibration.swift").read_text()
    body = code.split("private static let messages:", 1)[1].split("private static let names", 1)[0]
    pairs = re.findall(r'\(\s*"([^"]+)",\s*"([^"]+)"\s*\)', body)
    assert len(set(pairs)) == len(pairs) == 128
    for i, (left, right) in enumerate(pairs):
        gold = left + " " + right
        yield "clean", i, gold, gold
        next_word = right.split()[0]
        following = right if next_word in ("I", "I'm", "I'll", "I've") else right[0].lower() + right[1:]
        yield "missing", i, left[:-1] + " " + following, gold
        parts = right.split()
        j = 2 + (i * 17) % (len(parts) - 4)
        parts[j-1] = parts[j-1].rstrip(",") + "."
        parts[j] = parts[j][0].upper() + parts[j][1:]
        yield "extra", i, left + " " + " ".join(parts), gold


def rows(audio=False):
    for group, i, text, target in practice():
        yield dict(group=group, i=i, text=text, target=target)
    for i, (left, right) in enumerate(messages()):
        target = left + " " + right
        yield dict(group="flat", i=i, text=target.replace("\n\n", " "), target=target)
        noisy = left + ". " + right[0].upper() + right[1:]
        noisy = re.sub(r"[.?]\n\n([A-Z])", lambda m: " " + m[1].lower(), noisy)
        yield dict(group="mixed", i=i, text=noisy, target=target)
    for i, text in enumerate([
            "The lab is on the left.", "No thanks.", "Ready?", "See you then!",
            "We can start. Then we can stop.", "I will. You can too.",
            "My code is AB12. Is yours ready?", "Send it to hello@example.org.",
            "Go to https://example.org/hello?a=2. It works.",
            "The score is 3.14.", "Dr. Green is here. Can you let her in?",
            "We use a U.S. address.", "I bought it for $4.50 yesterday.",
            "The answer is no. I mean it.", "I said new paragraph. Keep that literal.",
            'The word is "period".', "Bring two things. A pen and a pad.",
            "We met on Friday. We work at NASA.", "Do you want tea? Or coffee?",
            "The path is /tmp/example.txt.", "The name is BlueBird.", "This is iOS.",
            "I will meet you at 5:30 p.m.", "We're leaving. Don't wait up."]):
        yield dict(group="control", i=i, text=text, target=text)
    for i, (text, target) in enumerate([
            ("Um, I found it period new paragraph thanks.", "I found it.\n\nThanks."),
            ("Please call me period new paragraph new paragraph talk soon.", "Please call me.\n\nTalk soon."),
            ("I need a pen new line and a pad.", "I need a pen\nand a pad."),
            ("I like voice mill.", "I like Voice Mill."),
            ("I opened blue bird today.", "I opened BlueBird today."),
            ("Um, the answer is yes.", "The answer is yes.")]):
        yield dict(group="command", i=i, text=text, target=target,
                   dictionary={"blue bird": "BlueBird"} if i == 4 else {})
    # New proper-name controls and missing stops with surviving capital letters.
    for i, text in enumerate((LAB / "capitals.txt").read_text().splitlines()):
        yield dict(group="names", i=i, text=text, target=text)
        yield dict(group="capital", i=i, text=text.replace(". ", " ", 1), target=text)
    if audio:
        for sample in json.loads((ROOT / "audio.json").read_text()):
            yield dict(group="pause" + str(sample["gap"]), i=sample["index"], **sample)
        for sample in json.loads((ROOT / "long.json").read_text()):
            yield dict(group="lead" + str(sample["lead"]), i=sample["index"], **sample)


def clean(records):
    payload = "".join(json.dumps(dict(text=r["text"], dictionary=r.get("dictionary", {})))
                      + "\n" for r in records)
    result = subprocess.run([ROOT / "baseline"], input=payload, capture_output=True,
                            check=True, text=True)
    for row, line in zip(records, result.stdout.splitlines(), strict=True):
        row.update(json.loads(line))


def panel(row):
    # Fixed subset for slow devices. Use the very same rows for all head-to-head scores.
    if row["group"] in ("names", "capital"):
        return False
    if row["group"] in ("clean", "extra", "missing"):
        return row["i"] % 16 == 0
    return True
