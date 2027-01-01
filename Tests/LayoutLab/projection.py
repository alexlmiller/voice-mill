"""Optional punctuation suggestions from the local FormatLab prose runner."""
import json
import re
import subprocess

# Only plain English and numeric percentages. Keep existing marks and spacing
# unless inserting a comma or upgrading an internal gap to a sentence break.
_PLAIN = re.compile(r"[\w’'%,.!? -]+")
_WORD = re.compile(r"[\w]+(?:['’\-][\w]+)*%?")


def eligible(text):
    return len(text.split()) >= 15 and _PLAIN.fullmatch(text) and not re.search(
        r"\w\.\w|\w[a-z][A-Z]|--|_|(?:^| )['’]|['’](?: |$)", text)


def project(text, reply):
    if not reply or not eligible(text):
        return text
    old, new = list(_WORD.finditer(text)), list(_WORD.finditer(reply))
    if [m[0].casefold() for m in old] != [m[0].casefold() for m in new]:
        return text
    out = text
    for i in reversed(range(1, len(old))):
        start, end = old[i-1].end(), old[i].start()
        gap = text[start:end]
        suggestion = reply[new[i-1].end():new[i].start()]
        if gap == " " and suggestion == ", ":
            out = out[:start] + "," + out[start:]
        elif gap in (" ", ", ") and re.fullmatch(r"[.?]\s+", suggestion):
            word = old[i][0]
            if word.islower() and not word.isascii():
                continue
            if not new[i][0][0].isupper():
                continue
            out = out[:start] + suggestion[0] + " " + word[0].upper() + out[end+1:]
    return out


def proposals(runner, texts):
    selected = [t for t in texts if eligible(t)]
    if not selected:
        return texts
    result = subprocess.run([runner], input="\n".join(selected) + "\n", text=True,
                            capture_output=True, check=True, timeout=300)
    lines = result.stdout.splitlines()
    if not lines or lines[0] != "available" or len(lines) != len(selected) + 1:
        raise RuntimeError("Local Apple model unavailable or missing replies")
    replies = iter(lines[1:])
    return [project(t, json.loads(next(replies))) if eligible(t) else t for t in texts]
