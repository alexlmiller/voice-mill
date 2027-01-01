"""Experimental list layout for a single punctuated paragraph."""
import re

_ORDINALS = "first second third fourth fifth sixth seventh eighth ninth tenth".split()
_COUNTS = "one two three four five six seven eight nine ten".split()
_MARKER = re.compile(rf"({'|'.join(_ORDINALS)}|number (?:{'|'.join(_COUNTS)}|10|[1-9]))[,:]? +(\S.*)", re.I | re.ASCII)
_COUNT = re.compile(rf"\b({'|'.join(_COUNTS[1:])}|[2-9]|10|a couple of|a few) "
                    r"(things|items|questions|steps|tasks|points|issues)\b", re.I | re.ASCII)
_INTRO = re.compile(r"\b(here(?:['’]s| is| are)|"
                    r"we (?:still )?need|I (?:have|need|wrote down)|there are|the following)\b", re.I)
_EXIT = re.compile(r"(?:thanks|thank you|let me know|if (?:we|you|that)|that(?:['’]s| should)|"
                   r"can you|could you|I(?:['’]m|['’]ll| think| can)|we can|anyway|separately)\b", re.I)


def _value(word):
    return int(word) if word.isdigit() else _COUNTS.index(word) + 1


def _capitalize(body):
    # Leave mixed-case product names, URLs, identifiers and flags alone.
    word = body.split(maxsplit=1)[0].rstrip(".,?!")
    return body[0].upper() + body[1:] if word.isascii() and word.isalpha() and word.islower() else body


def _render(parts, start, end, items):
    intro = " ".join(parts[:start])
    if intro and not intro.endswith(("?", "!")):
        intro = intro.removesuffix(".").removesuffix(":") + ":\n"
    elif intro:
        intro += "\n"
    tail = "\n\n" + " ".join(parts[end:]) if end < len(parts) else ""
    return intro + "\n".join(items) + tail


def _ordered(parts, markers):
    start = markers[0][0]
    cue = start and _COUNT.search(parts[start - 1])
    items = []
    last = markers[-1][0] + 1
    end = next((i for i in range(last, len(parts)) if _EXIT.match(parts[i])), len(parts))
    if last < len(parts) and end == len(parts):
        return None
    for n, (index, match) in enumerate(markers, 1):
        word, body = match[1].lower(), match[2]
        explicit = word.startswith("number ")
        number = _value(word[7:]) if explicit else _ORDINALS.index(word) + 1
        if number != n or not (explicit or cue or match[0][len(word)] in ",:"):
            return None
        stop = markers[n][0] if n < len(markers) else end
        body = " ".join([body, *parts[index + 1:stop]])
        items.append(f"{n}. {_capitalize(body)}")
    return _render(parts, start, end, items)


def format_lists(text: str) -> str:
    if "\n" in text or "\r" in text or any(q in text for q in ('"', '“', '”', "`")):
        return text
    if re.search(r"\b(?:Mr|Dr|Ms|Mrs|Prof|[A-Z])\. +", text):
        return text
    if not text or text != text.strip():
        return text
    parts = re.split(r"(?<=[.!?:]) +", text)
    markers = [(i, m) for i, p in enumerate(parts) if (m := _MARKER.fullmatch(p))]
    if len(markers) == 1:
        return tasks(text) or text
    if markers:
        return _ordered(parts, markers) or text

    for start, intro in enumerate(parts[:-1], 1):
        cue = _COUNT.search(intro)
        if not _INTRO.search(intro) or not (cue or re.search(
                r"\b(list(?=[:.]?$)|the following|what(?:['’]s| was| is) (?:left|on|required|needed))\b", intro, re.I)):
            continue
        questions = cue and cue[2].lower() == "questions"
        count = None
        if cue and cue[1].lower() != "a few":
            count = 2 if cue[1].lower() == "a couple of" else _value(cue[1].lower())
        end = start
        for p in parts[start:]:
            if questions:
                if not p.endswith("?"):
                    break
            elif _EXIT.match(p) or p.endswith("?"):
                break
            end += 1
        if end == start + 1 and not questions and re.search(
                r"(?i)\b(?:list|what was on it|the following)\b", intro):
            fragments = parts[start].split(", ")
            if (len(fragments) >= 3 and (not count or len(fragments) == count)
                    and all(1 <= len(f.split()) <= 8 and not _EXIT.match(f) for f in fragments)
                    and not re.search(r"(?i)\b(?:and|or|who|which|but|then|because|when)\b", parts[start])):
                return _render(parts, start, end, ["- " + _capitalize(f.rstrip(".")) + "." for f in fragments])
        if count and end - start != count:
            continue
        if end - start < (2 if count or questions else 3):
            continue
        return _render(parts, start, end, ["- " + p for p in parts[start:end]])
    return text


_TASK = re.compile(r"\b(?:I|[Ww]e) (?:(?:definitely|also|still|probably) )?(?:need|have) to [a-zA-Z]")
_WRAP = re.compile(r"(?<=[.!?]) +(?=(?:Once (?:I|we|that|those)|After (?:that|we|I)|"
                   r"When (?:I|we|that)|That should|Thanks|Let me know|Finally,? (?:I'd|we'd))\b)")


def tasks(text):
    """One ordinal followed by repeated obligations, sometimes in a run-on."""
    first = re.search(r"(?:^|(?<=[.!?]) )First, +(?=(?:I|[Ww]e) )", text)
    if not first:
        return None
    intro = text[:first.start()].strip()
    body = text[first.end():]
    cut = _WRAP.search(body)
    tail = body[cut.end():] if cut else ""
    body = body[:cut.start()] if cut else body
    starts = list(_TASK.finditer(body))
    if len(starts) < 3 or starts[0].start() or not any(
            body[:m.start()].endswith((". ", ". And ")) for m in starts[1:]):
        return None
    if not cut and re.search(r"[.!?] +", body[starts[-1].start():]):
        return None
    items = []
    for n, m in enumerate(starts, 1):
        end = starts[n].start() if n < len(starts) else len(body)
        item = body[m.start():end].rstrip()
        if n < len(starts) and item.endswith(". And"):
            item = item[:-4]
        if n < len(starts):
            item = item.removesuffix(",")
        if item.endswith((":", ";", "-")):
            return None
        if not item.endswith((".", "!", "?")):
            # Abstain when the next obligation could be an embedded clause.
            if re.search(r"(?i)\b(that|what|if|when|how|why|whether|because|know|think|say|and|or|but|before|after|so|until)$", item):
                return None
            item += "."
        items.append(f"{n}. {_capitalize(item)}")
    prefix = intro.removesuffix(".") + ":\n" if intro else ""
    return prefix + "\n".join(items) + ("\n\n" + tail if tail else "")
