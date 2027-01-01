"""Explore paragraph choices using only the punctuated transcript."""

import re

_BOUNDARY = re.compile(r"(?<=[.!?])([ \t]+)(?=[A-Z])")
_ABBREV = re.compile(r"\b(?:[A-Z]|Mr|Ms|Mrs|Dr|Prof|St|Jr|Sr|No|Inc)\.$")
_PIVOT = re.compile(
    r"(?:by the way|on (?:another|a different) note|separately|changing (?:topics|the subject)|"
    r"oh,? and|as for|as far as [^,]{1,45} go(?:es)?(?=,)|"
    r"(?:the other|one more|another) thing (?:i|we)|there(?:'s| is) one more thing|"
    r"i (?:also|nearly forgot to|almost forgot to)|we should also)\b", re.I)
_REQUEST = re.compile(
    r"(?:please|let me know|take a look|what i(?:'d| would) like you to|"
    r"(?:can|could|would) you|i need you to)\b", re.I)
_PLAN = re.compile(r"(?:(?:i|we)(?:'ll| will| can)|(?:i'm|we're) going to)\b", re.I)


def paragraph(text: str) -> str:
    """Change only horizontal gaps. Keep existing line breaks and lists intact."""
    if any(c in text for c in '\r\n\u2028\u2029"“”`'):
        return text
    chunks = _BOUNDARY.split(text)
    has_break = False
    sentences = 0
    for i in range(2, len(chunks), 2):
        prev = chunks[i-2]
        if _ABBREV.search(prev):
            continue
        sentences += 1
        current = chunks[i].replace("’", "'")
        # Allow an explicit topic change early. Give weaker cues at least
        # two preceding sentences and keep questions with their replies.
        pivot = _PIVOT.match(current)
        question = current.rstrip().endswith("?") and not current.lower().startswith("if ")
        closing = i >= len(chunks) - 3 and _PLAN.match(current)
        if (pivot and (sentences >= 2 or not has_break)) or (
            sentences >= 2 and not prev.endswith("?") and
            (question or _REQUEST.match(current) or closing)
        ):
            chunks[i-1] = "\n\n"
            has_break = True
            sentences = 0
    return "".join(chunks)
