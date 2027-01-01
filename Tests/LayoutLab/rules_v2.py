"""Deterministic candidate for the local formatting benchmark."""
import re

from lists import _capitalize
from prototype import stages


_PROTECTED = re.compile(r'''[\r\n\u2028\u2029"`“”@_/\\{}=<>]|[A-Za-z]\.[A-Za-z]|--\w|\b(?:Mr|Dr|Ms|Mrs|Prof|[A-Z])\. ''')
_CONTINUES = re.compile(r"(?<=[a-z])\. (?=(?:and|or|but|with|to|from|through|at|in|on|for|especially) )")
_CLOSE = re.compile(r"(?i)(?:thank(?:s| you)|let me know|(?:I )?look forward|talk to you|see you|"
                    r"once (?:we|I|that)|after that|please|could you|can you)\b")
_INTENT = re.compile(r"(?:^|(?<=[.!?]) |,? and |, so )"
                     r"((?:Then (?:of course )?)?(?:I|[Ww]e)(?:['’](?:m|re))? "
                     r"(?:number (?:1|one) )?(?:also )?(?:going to )?(?:want|need|have) to )")
_BUY = re.compile(r"(?i)^(?:(?:let['’]s|please|we need to|I (?:want|need) to) )?"
                  r"(?:go ahead and )?(?:buy|pick up|grab) (.+)$")
_EXTRA = re.compile(r"(?i)^(?:(?:we|I) )?(?:also |definitely )?need (?!to )(.+)$")


def _layout(intro, items, tail, ordered=False):
    head = intro.rstrip(".:") + ":\n" if intro else ""
    lines = [(f"{i}. " if ordered else "- ") + _capitalize(item)
             for i, item in enumerate(items, 1)]
    return head + "\n".join(lines) + ("\n\n" + tail if tail else "")


def _intent_list(text):
    starts = list(_INTENT.finditer(text))
    if len(starts) < 3:
        return None
    first = starts[0]
    if first[0].startswith((",", " and ")) and "number " not in first[1]:
        return None
    intro = text[:first.start()]
    items = []
    for n, match in enumerate(starts):
        end = starts[n + 1].start() if n + 1 < len(starts) else len(text)
        item = text[match.start(1):end]
        if not n:
            item = re.sub(r"^(I|We) number (?:1|one) ", r"\1 ", item)
        pieces = re.split(r"(?<=[.!?]) +", item)
        if len(pieces) == 2 and pieces[0].endswith(".") and pieces[1] in {"As usual.", "For now."}:
            item = pieces[0].removesuffix(".") + ", " + pieces[1].lower()
        elif len(pieces) > 1:
            if n + 1 != len(starts) or not _CLOSE.match(pieces[1]):
                return None
            return _layout(intro, items + pieces[:1], " ".join(pieces[1:]), True)
        items.append(item if item.endswith((".", "!", "?")) else item + ".")
    return _layout(intro, items, "", True)


def _shopping_notes(parts):
    # In longer notes, keep qualifications with the preceding purchase.
    lead = re.match(r"(?i)^(?:for |about )?(?:grocery shopping|groceries|shopping|the shopping list), ", parts[0])
    if not lead:
        return None
    items = []
    for i, part in enumerate([parts[0][lead.end():], *parts[1:]]):
        if re.search(r"(?i)\b(?:need(?:ed)?|pick up|buy|grab)\b", part):
            items.append(part)
        elif items and re.match(r"(?i)(?:also )?(?:ideally|especially|preferably|if possible)\b", part):
            items[-1] += " " + part
        elif len(items) >= 3:
            return _layout(lead[0][:-2], items, " ".join(parts[i:]))
        else:
            return None
    if len(items) >= 3:
        return _layout(lead[0][:-2], items, "")


def _shopping(parts):
    first = _BUY.match(parts[0])
    extra = _EXTRA.match(parts[1]) if len(parts) > 1 else None
    if not first or not extra or first[1].count(", ") < 2:
        return None
    if len(parts) > 2 and not _CLOSE.match(parts[2]):
        return None
    # Keep compounds together unless a second quantity starts another item.
    items = []
    for body in (first[1], extra[1]):
        items.extend(re.split(r", (?:and )?| and (?=(?:a|an|some|two|three|\d+) )", body.rstrip(".")))
    if any(item.casefold() in {"too", "also", "as well", "please", "thanks", "though"} for item in items):
        return None
    if any(not item.strip() or len(item.split()) > 6 or re.search(
            r"(?i)\b(?:to|then|when|if|but|or|you|we|I)\b|[?!]", item) for item in items):
        return None
    return _layout(parts[0][:first.start(1)].rstrip(), items, " ".join(parts[2:]))


def _prose(text):
    groups = []
    for block in stages(text)[-1].split("\n\n"):
        if "\n" in block:
            groups.append(block)
            continue
        run = []
        words = 0
        for part in re.split(r"(?<=[.!?]) +", block):
            if words >= 16 and re.match(
                    r"(?:But|However|And then,? (?:do|should|would)|So (?:if|think|imagine)|For example)\b", part):
                groups.append(" ".join(run))
                run = []
                words = 0
            run.append(part)
            words += len(part.split())
        groups.append(" ".join(run))
    return "\n\n".join(groups)


def improve(text: str) -> str:
    if not text or text != text.strip() or _PROTECTED.search(text):
        return text
    if len(text.split()) >= 8:
        text = _CONTINUES.sub(" ", text)
    parts = re.split(r"(?<=[.!?]) +", text)
    greeting = re.match(r"^(?:Hi|Hello|Hey|Dear) [A-Z][a-z'-]+, ", text)
    if greeting and len(parts) >= 3 and _CLOSE.match(parts[-1]):
        body = text[greeting.end():-len(parts[-1])].strip()
        return greeting[0].rstrip() + "\n\n" + _prose(_capitalize(body)) + "\n\n" + parts[-1]
    if (len(parts) in (3, 4) and re.search(r"(?i)\b(?:two|2) (?:choices|options|alternatives)\b", parts[0])
            and (len(parts) == 3 or _CLOSE.match(parts[3]))
            and all(re.search(r"\d", p) for p in parts[1:3])):
        return _layout(parts[0], parts[1:3], " ".join(parts[3:]))
    return _intent_list(text) or _shopping(parts) or _shopping_notes(parts) or _prose(text)
