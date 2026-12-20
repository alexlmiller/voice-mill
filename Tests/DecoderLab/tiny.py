"""Optional, frozen single-wordpiece BERT reranker. No network or text logging."""
import hashlib
import os
from pathlib import Path
import re
import time

os.environ["HF_HUB_OFFLINE"] = "1"
os.environ["TOKENIZERS_PARALLELISM"] = "false"
import torch
from transformers import BertForMaskedLM, BertTokenizerFast

from decoder import CONTEXT, rank

DIGESTS = {
    "config.json": "508e1f01aae55d73355cbdd82609be2f43ba5a0d3428837adbe56cf8391f8b39",
    "vocab.txt": "07eced375cec144d27c900241f3e339478dec958f92fddbc551f295c992038a3",
    "model.safetensors": "7fb69ad9f6866d8983183c930e33828f326470bf6ad8bbb2ad4ed957a92e9414",
}


class Masked:
    def __init__(self):
        torch.set_num_threads(3)
        path = Path("tiny")
        for f, expected in DIGESTS.items():
            if hashlib.sha256((path/f).read_bytes()).hexdigest() != expected:
                raise ValueError(f"Unexpected file {f}")
        self.tokenizer = BertTokenizerFast(vocab_file=str(path/"vocab.txt"))
        self.model, info = BertForMaskedLM.from_pretrained(
            str(path), local_files_only=True, use_safetensors=True, output_loading_info=True)
        if info["missing_keys"] or info["mismatched_keys"]:
            raise ValueError(info)
        self.model.eval()
        self.vocab = self.tokenizer.get_vocab()
        assert len(self.vocab) == self.model.config.vocab_size == 30522

    @torch.inference_mode()
    def __call__(self, texts, proposals):
        # Score the same top eight candidates. Do not give a bonus or penalty
        # to splits and unknown words that cannot be scored with a single mask.
        results = [[] for _ in texts]
        jobs = []
        for raw, spans, result in zip(texts, proposals, results, strict=True):
            for start, end, options in spans:
                adjusted = {w: f+(0.,) for w, f in options.items()}
                result.append((start, end, adjusted))
                chosen = [w for _, w in rank(options, CONTEXT)[:8] if w in self.vocab]
                if len(chosen) < 2:
                    continue
                left = re.findall("[a-z]+", raw[:start].lower())[-10:]
                right = re.findall("[a-z]+", raw[end:].lower())[:2]
                jobs.append((" ".join(left+["[MASK]"]+right), chosen, adjusted))
        t = time.perf_counter()
        for index in range(0, len(jobs), 64):
            batch = jobs[index:index+64]
            tokens = self.tokenizer([j[0] for j in batch], padding=True, return_tensors="pt")
            hidden = self.model.bert(**tokens).last_hidden_state
            masked = hidden[tokens.input_ids == self.tokenizer.mask_token_id]
            logits = self.model.cls(masked)
            for (_, words, adjusted), scores in zip(batch, logits, strict=True):
                values = scores[[self.vocab[w] for w in words]].tolist()
                best = max(values)
                for w, score in zip(words, values):
                    adjusted[w] = adjusted[w][:-1]+(max(-8., score-best),)
        print("BERT masks", len(jobs), "batch seconds", round(time.perf_counter()-t, 2))
        return results
