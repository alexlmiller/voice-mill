"""Constrained punctuation and casing proposals, no text generation in the app."""
import re


def eligible(text):
    # Bypass hard line breaks, URLs, times, quotes, unusual tokens and branded spellings.
    if "\n" in text or "Voice Mill" in text or not 4 <= len(text.split()) <= 180:
        return False
    return all(re.fullmatch(r"[A-Za-z]+(?:['’][A-Za-z]+)*[.?!,]?", word)
               and not any(c.isupper() for c in word[1:]) for word in text.split())


END = ".?!"
PUNCT = END + ","
KEEP = {"i", "i'm", "i've", "i'll", "i'd", "monday", "tuesday", "wednesday", "thursday",
        "friday", "saturday", "sunday"}


def parse(text):
    pieces = list(re.finditer(r"\S+", text))
    words, marks, paragraphs = [], [], set()
    for i, piece in enumerate(pieces):
        token = piece[0]
        word = token.rstrip(PUNCT)
        words.append(word)
        marks.append(token[len(word):])
        if i + 1 < len(pieces) and "\n\n" in text[piece.end():pieces[i+1].start()]:
            paragraphs.add(i)
    return words, marks, paragraphs


def boundary(mark):
    return bool(mark) and mark[-1] in END


def render(text, marks, paragraphs=()):
    words, original, _ = parse(text)
    assert len(words) == len(marks)
    result = []
    for i, word in enumerate(words):
        if i:
            result.append("\n\n" if i-1 in paragraphs else " ")
            if boundary(marks[i-1]):
                word = word[0].upper() + word[1:]
            elif boundary(original[i-1]) and word.lower() not in KEEP:
                word = word[0].lower() + word[1:]
        result.append(word + marks[i])
    return "".join(result)


def validate(text, proposed):
    # The only allowed output operations are case, punctuation and white space.
    if not proposed:
        return text, "failed"
    a = parse(text)[0]
    b, marks, paragraphs = parse(proposed.strip())
    if ([v.lower() for v in a] != [v.lower() for v in b]
            or any(len(m) > 1 for m in marks)
            or any(not boundary(marks[i]) for i in paragraphs)):
        return text, "rejected"
    return "".join(
        ("\n\n" if i-1 in paragraphs else " " if i else "") + w + marks[i]
        for i, w in enumerate(b)), "ok"


def balanced(marks):
    # Length-only readability baseline. No topic detector.
    n = len(marks)
    ends = [i for i, m in enumerate(marks[:-1]) if boundary(m)]
    valid = [i for i in ends if min(i+1, n-i-1) >= 12]
    if n >= 40 and len(ends) >= 3 and valid:
        return {min(valid, key=lambda i: abs(2*(i+1) - n))}
    return set()


def spans_stop(a, b, c, d, model):
    # KVLM0002 trigrams. Require a complete three-word phrase across the proposed join.
    def seen(x, y, z):
        key = x.encode() + bytes([254]) + y.encode() + bytes([255]) + z.encode()
        return model.lookup(key, 2) is not None
    return seen(a, b, c) or seen(b, c, d)


def context(words, marks, model, margin=10, require_phrase=False):
    import math
    fixed = marks.copy()
    for i in range(1, len(words)-2):
        left = words[i-1:i+1]
        a, b = words[i+1:i+3]
        def score(h):
            return model.score(a, h) + model.score(b, h + [a])
        delta = score([]) - score(left)
        if marks[i] == "." and delta < -math.log(margin):
            if not require_phrase or spans_stop(*left, a, b, model):
                fixed[i] = ""
        if not marks[i] and delta > math.log(margin):
            fixed[i] = "."
    return fixed


def with_cues(tokens, original, joins, predicted):
    # Only consider a new sentence where the recognizer left an initial capital.
    marks = joins.copy()
    for i, token in enumerate(tokens[1:]):
        if (not original[i] and token[0].isupper() and token.lower() not in KEEP
                and boundary(predicted[i])):
            marks[i] = predicted[i]
    return marks


def vote(original, votes):
    # Modify only sentence stops. Keep all existing commas, questions and exclamations.
    marks = original.copy()
    for i in range(len(original)-1):
        if original[i] == "." and all(not boundary(v[i]) for v in votes):
            marks[i] = ""
        if not original[i] and all(boundary(v[i]) for v in votes):
            marks[i] = "?" if all(v[i] == "?" for v in votes[:2]) else "."
    return marks


class Edge:
    def __init__(self, root):
        import sherpa_onnx as s
        cfg = s.OnlinePunctuationModelConfig(str(root / "model.int8.onnx"),
                                              str(root / "bpe.vocab"), num_threads=1)
        self.model = s.OnlinePunctuation(s.OnlinePunctuationConfig(cfg))

    def __call__(self, words):
        raw = self.model.add_punctuation_with_case(" ".join(words))
        new, marks, _ = parse(raw)
        if words != [v.lower() for v in new]:
            return None
        return marks


def session(file):
    import onnxruntime as ort
    cfg = ort.SessionOptions()
    cfg.intra_op_num_threads = 1
    cfg.inter_op_num_threads = 1
    return ort.InferenceSession(str(file), sess_options=cfg, providers=["CPUExecutionProvider"])


class FullStop:
    def __init__(self, root):
        import sentencepiece
        self.sp = sentencepiece.SentencePieceProcessor(model_file=str(root / "spe_32k_lc_en.model"))
        self.model = session(root / "punct_cap_seg_en.onnx")

    def __call__(self, words):
        import numpy as np
        text = " ".join(words)
        # Read the final subtoken's post-label at each word end. Keep exact original spelling.
        tokens = self.sp.encode(text, out_type="immutable_proto").pieces
        if len(tokens) > 254:
            return None
        ids = [self.sp.bos_id()] + [t.id for t in tokens] + [self.sp.eos_id()]
        post, = self.model.run(["post_preds"], {"input_ids": np.array([ids], dtype=np.int64)})
        labels = ["", "", ".", ",", "?"]
        ends = {t.end: labels[p] for t, p in zip(tokens, post[0, 1:-1], strict=True)}
        return [ends[m.end()] for m in re.finditer(r"\S+", text)]


class Segment:
    def __init__(self, root):
        from tokenizers import Tokenizer
        self.model = session(root / "model.onnx")
        self.tokenizer = Tokenizer.from_file(str(root / "tokenizer.json"))

    def predict(self, text):
        import numpy as np
        encoded = self.tokenizer.encode(text)
        if len(encoded.ids) > 512:
            return None
        ids = np.array([encoded.ids], dtype=np.int64)
        logits, = self.model.run(None, {"input_ids": ids, "attention_mask": np.ones_like(ids, dtype=np.float16)})
        probabilities = 1/(1+np.exp(-logits.astype(float).flatten()))
        ends = {b: p for (a,b), p in zip(encoded.offsets, probabilities, strict=True) if b > a}
        return [ends[m.end()] for m in re.finditer(r"\S+", text)]

    def __call__(self, words):
        scores = self.predict(" ".join(words))
        if scores is None:
            return None
        return ["." if p >= 0.25 else "" for p in scores]

    def paragraph(self, text):
        words, marks, _ = parse(text)
        # Rank interior sentence ends on the punctuated input. No forced newlines on short replies.
        if len(words) < 40:
            return set()
        scores = self.predict(text)
        if scores is None:
            return set()
        possible = [i for i, m in enumerate(marks) if boundary(m)
                    and min(i+1, len(words)-i-1) >= 12 and scores[i] > 0.5]
        return {max(possible, key=scores.__getitem__)} if possible else set()


def numbered(text):
    """Map sentence numbers to safe gaps. Do not pass annotations to the model."""
    words, marks, _ = parse(text)
    starts = [0] + [i+1 for i, m in enumerate(marks[:-1]) if boundary(m)]
    if len(words) < 40 or len(starts) < 3:
        return "", {}
    choices = {str(n): i-1 for n, i in enumerate(starts, 1) if min(i, len(words)-i) >= 12}
    parts = text.split()
    for n, i in enumerate(starts, 1):
        parts[i] = f"{n}) {parts[i]}"
    return " ".join(parts), choices


def breaks_only(text, gaps):
    """Insert blank lines only at existing stops, preserving all other characters."""
    marks = parse(text)[1]
    chunks = re.split(r"(\s+)", text)
    for i in gaps:
        if 0 <= i < len(marks)-1 and boundary(marks[i]):
            chunks[2*i+1] = "\n\n"
    return "".join(chunks)
