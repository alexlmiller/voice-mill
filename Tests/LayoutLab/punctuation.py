"""Comma insertion and lowercase continuation repair after spoken-number and sentence cleanup."""
import re


# Skip the line if a comma could land in quoted material, a path or code.
_PROTECTED = re.compile(r'''["“”‘`@_/\\{}=<>]|(?<!\w)['’]|\w\.\w|--\w|\w[a-z][A-Z]''')
_LEAD = re.compile(r"^(by the way|in other words|for example|for instance|"
                   r"as a result|on the other hand|in the meantime|for the most part) (?=\w)", re.I)
_START = re.compile(r"^(if|when|once|unless|although|even though|as soon as) ", re.I)
# A second subject followed by a likely finite verb is evidence that a
# conditional has ended. Avoid splitting before every determiner or pronoun.
_CLAUSE = re.compile(
    r"(?:i|you|we|they|he|she|it)['’](?:ll|d|ve|re|m|s)\b|"
    r"(?:(?:i|you|we|they|he|she|it|there) |"
    r"(?:the|my|your|our|their|this|that) (?:(?!(?:it|i|we|they|you|he|she|there|the|when|but) )[a-z]+ ){1,3})"
    r"(?:am|is|are|was|were|has|have|can|will|would|should|could|might|do|did|got|"
    r"(?:can|won|wouldn|shouldn|couldn|don|doesn|didn|isn|aren)['’]t|"
    r"gets?|goes|go|starts?|ends?|works?|fits?|looks?|seems?|takes?|needs?)\b", re.I)
_BUT = re.compile(r"(?<=[\w%]) but ", re.I)
_LINK = re.compile(r"\b(?:and|or|but|that|what|how|where|when|because|if|while|"
                   r"before|after|until|to|into|of|for|from|on|at|in|with|by|about|think|know|say|see|tell|"
                   r"believe|thought|wish|hope|want|mean|feel|sure|like|whether)$", re.I)


def _sentence(text):
    if _START.match(text) and not re.search(r"[,;:]", text.split(" but ", 1)[0].rstrip(",")):
        for gap in re.finditer(" ", text.split(" but ", 1)[0]):
            left = text[:gap.start()]
            if len(left.split()) > 15:
                break
            if len(left.split()) < 3 or not _CLAUSE.match(text, gap.end()):
                continue
            if not _LINK.search(left) and re.search(r"[\w%]$", left):
                text = left + "," + text[gap.start():]
            break

    text = _LEAD.sub(r"\1, ", text)
    for gap in reversed(list(_BUT.finditer(text))):
        left = text[:gap.start()]
        right = re.sub(r"^(then|now|sometimes|still|also) ", "", text[gap.end():], flags=re.I)
        if (len(left.split()) >= 3 and _CLAUSE.match(right)
                and not re.search(r"\b(all|anything|nothing|everyone|anyone|nobody)$", left, re.I)):
            text = left + "," + text[gap.start():]
    return text


def punctuate(text: str) -> str:
    lines = text.splitlines(keepends=True)
    for i, line in enumerate(lines):
        if not _PROTECTED.search(line):
            # Repair lowercase continuations only in longer spoken passages.
            # Keep initials, domains and capitalized sentence starts intact.
            if len(line.split()) >= 8:
                line = re.sub(r"\b([A-Za-z][a-z]{3,})\. (?=as well[.!?])", r"\1 ", line)
                line = re.sub(r"\b([a-z]{4,})\. (?=(?:for|with|of|from|to) the )",
                              r"\1 ", line)
                # Only attach isolated plurals after likely compound modifiers.
                line = re.sub(r"\b([a-z]+(?:board|less|ing)|paper|spare|plastic|wooden|metal)\. "
                              r"(?=[a-z]{3,}s[.!?])", r"\1 ", line)
            pieces = re.split(r"(?<=[.!?])([ \t]+)", line)
            pieces[::2] = map(_sentence, pieces[::2])
            lines[i] = "".join(pieces)
    return "".join(lines)
