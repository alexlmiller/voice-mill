"""Conservative Smart Clean experiment. No generative rewrite."""
import re

from benchmark import preserves_words, quantities, repairs, words
from flow import flow
from lists import _MARKER, _ORDINALS, _value
from rules_v2 import improve


def literal(phrase):
    return re.compile(r"(?<![\w'’-])" + re.escape(phrase) + r"(?![\w'’-])", re.I)


def vocabulary(text, entries):
    # Match against the unmodified text so replacements cannot trigger others.
    spans = []
    for entry in entries:
        if not entry["cues"] or not all(cue and literal(cue).search(text) for cue in entry["cues"]):
            continue
        if not all(re.fullmatch(r"[A-Za-z]+(?: [A-Za-z]+)*", entry[k]) for k in ("heard", "write")):
            continue
        hits = list(literal(entry["heard"]).finditer(text))
        if len(hits) == 1:
            spans.append((*hits[0].span(), entry["write"]))
    end = len(text)
    result = text
    for start, stop, value in sorted(spans, reverse=True):
        if stop > end:
            return text
        result = result[:start] + value + result[stop:]
        end = start
    return result


def layout(text):
    proposed = improve(text)
    if preserves_words(text, proposed):
        return proposed
    # Allow spoken list markers and conjunctions to become list boundaries.
    # Retain emphasis and hedges, including a second shopping instruction.
    if "\n- " in proposed:
        extra = re.search(r"(?<=[.!?]) ((?:(?:we|I) )?(?:(?:also|definitely) )?need) (\w+)", text, re.I)
        if extra:
            prefix = extra[1]
            proposed = re.sub(r"(?m)^- " + re.escape(extra[2]) + r"\b",
                              lambda _: "- " + prefix + " " + extra[2], proposed, count=1, flags=re.I)
    ordered = bool(re.search(r"(?m)^1\. ", proposed))
    if not ordered and "\n- " not in proposed:
        return text
    source = text
    if ordered:
        source = re.sub(r"\b(I|We) number (?:1|one) (?=want to )", r"\1 ", source, count=1)
        # Use the list parser's marker vocabulary and verify the sequence.
        chunks = re.split(r"(?<=[.!?:]) +", source)
        expected = 1
        for i, chunk in enumerate(chunks):
            marker = _MARKER.fullmatch(chunk)
            if marker:
                label = marker[1].lower()
                value = _value(label[7:]) if label.startswith("number ") else _ORDINALS.index(label) + 1
                if value != expected:
                    return text
                chunks[i] = marker[2]
                expected += 1
        source = " ".join(chunks)
    # Only allow a missing connector immediately before an actual item.
    parts = re.split(r"(?m)^(?:\d+\. |- )", proposed)
    if len(parts) < 3:
        return text
    tokens = words(source)
    pos = 0
    for n, part in enumerate(parts):
        target = words(part)
        if n and tokens[pos:pos+1] in (["and"], ["so"]) and tokens[pos:pos+1] != target[:1]:
            pos += 1
        if tokens[pos:pos + len(target)] != target:
            return text
        pos += len(target)
    if pos != len(tokens):
        return text
    # Compare numeric punctuation separately from the structural markers.
    if quantities(source) != quantities(" ".join(parts)):
        return text
    return proposed


def clean(raw, ask, entries=()):
    # Avoid interpreting quotations, literal mentions and emphatic repetitions
    # as commands or stutters in the existing desktop command parser.
    if re.search(r"(?<!\w)['’](?!cause\b)|\b(?:word|phrase|say|saying|said|write|typed?) .{0,25}"
                 r"\b(?:new line|new paragraph|bullet|scratch that|question mark)\b", raw, re.I):
        return raw, "protected"
    if re.search(r'["“”‘`/@_\n\r]|\bbullet\w+|\b(?:word|say|said|type|write|called|literal) '
                 r'(?:new|next|bullet|period|scratch|question|comma)\b', raw, re.I):
        return raw, "protected"
    for match in re.finditer(r"\b([a-z]+)(?:,? +)\1\b", raw, re.I):
        if match[1].lower() not in {"i", "we", "the", "a", "it"}:
            return raw, "protected"
    for hit in re.finditer(r"\bbullet\b(?! point\b)", raw, re.I):
        if not re.search(r"\b(?:next|new) $", raw[:hit.start()], re.I):
            return raw, "protected"
    text = repairs(ask("commands", raw))
    if "\n" in text:
        return text, "commands"
    fixed = vocabulary(text, entries)
    # Only a parenthetical hesitation directly between an adverb and
    # an ongoing activity. Leave comparisons and approximations alone.
    speech = re.sub(r"\b(just|still|already), like, (?=be [a-z]+ing\b)", r"\1 ", fixed)
    formatted = layout(speech)
    final = flow(formatted)
    if not preserves_words(formatted, final):
        return formatted, "blocked"
    return final, "vocabulary" if fixed != text else "clean"
