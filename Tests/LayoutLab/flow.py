"""Punctuation and whitespace only, after the deterministic layout pass."""
import re


_PROTECTED = re.compile(
    r"""[@_/\\{}=<>]|\b\w*[a-z][A-Z]|[a-zA-Z]\.[a-zA-Z]|"""
    r"\b(?:Mr|Dr|Ms|Mrs|Prof|St|Jr|Sr|Inc|No|[A-Z])\. |\.\.\.|--\w")
_LIST = re.compile(r"(?m)^[ \t]*(?:[-•*]|\d+[.)])\s")
_INVERSION = r"(?:do|did|can|could|should|would|will|are|have) (?:I|you|we|they)\b"
_QUESTION = re.compile(
    rf"(?:(?:and then|then|so|but|also|next|and),? )?"
    rf"(?:(?:even )?if [^,.!?]{{2,55}}, )?(?:(?:where|why|how|what|when) )?{_INVERSION}", re.I)
_PIVOT = re.compile(
    r"(?:for example|for instance|the (?:only )?exception|except (?:when|that)|"
    r"the (?:other|main|biggest) (?:issue|thing|reason|difference)|"
    r"on the other hand|as well as|meanwhile|in contrast|in practice|one more thing)\b", re.I)
_LEAD = re.compile(r"^(however(?! (?:many|much|long|hard|you|we|they|I)\b)|for example|for instance|in contrast|meanwhile|ideally|obviously|"
                   r"frankly|on the other hand|in practice|of course) (?=\w)", re.I)
_NEW_THOUGHT = re.compile(
    r"(?<=[a-z]) and (?=(?:then )?(?:I|we) (?:realized|noticed|wondered|"
    r"was wondering|were wondering|decided|found out|figured out|started to)\b)")
_FRAGMENT = re.compile(
    r"\b((?:the|my|our|your|their) (?:best|worst|only|first|last|main|next|biggest|smallest))"
    r"\. (?!(?:thanks|yes|okay|sorry|right|please)\b)(?=[a-z]{3,}[.!?](?: |$))")


def _sentence(part):
    part = re.sub(r"\b(then|and) of course (?=\w)", r"\1, of course, ", part)
    part = re.sub(r"\b(The (?:main |biggest )?thing is) (?=I |we |they )", r"\1, ", part)
    part = _LEAD.sub(r"\1, ", part)
    if _QUESTION.match(part):
        part = re.sub(r"\.$", "?", part)
        part = re.sub(rf"(?<=[a-z]) or (?={_INVERSION})", ", or ", part)
    # A late first-person observation often starts a fresh sentence. Do
    # not split an embedded condition or a joint question into statements.
    if not part.endswith("?") and not re.match(r"(?i)(if|when|unless|while) ", part):
        split = next((m for m in _NEW_THOUGHT.finditer(part)
                      if len(part[:m.start()].split()) >= 14), None)
        if split:
            part = part[:split.start()] + ". And " + part[split.end():]
    if re.match(r"^[a-z]{2,}\b", part):
        part = part[0].upper() + part[1:]
    return part


def _line(line):
    if not line or _PROTECTED.search(line):
        return line
    line = _FRAGMENT.sub(r"\1 ", line)
    line = re.sub(r"\b(wow|gosh|damn|fuck),? (I (?:could|would|wish|want) )", r"\1, \2", line)
    chunks = re.split(r"(?<=[.!?])([ \t]+)(?=\w)", line)
    size = 0
    for i in range(0, len(chunks), 2):
        current = _sentence(chunks[i])
        if size >= 16 and (_PIVOT.match(current) or _QUESTION.match(current)):
            if not chunks[i-2].endswith("?"):
                chunks[i-1] = "\n\n"
                size = 0
        chunks[i] = current
        size += len(current.split())
    return "".join(chunks)


def flow(text: str) -> str:
    """Retain every existing line separator and bypass structured lists."""
    if re.search(r"""["`“”‘]|(?<!\w)['’](?!cause\b)""", text):
        return text
    if _LIST.search(text):
        # Keep list items intact. A detached closing paragraph can still
        # contain a false stop between a modifier and its noun.
        items, sep, tail = text.rpartition("\n\n")
        if not sep or "\n" in tail or _LIST.search(tail):
            return text
        return items + sep + _line(tail)
    pieces = re.split(r"([\r\n\u2028\u2029]+)", text)
    pieces[::2] = map(_line, pieces[::2])
    return "".join(pieces)
