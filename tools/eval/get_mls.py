# SPDX-FileCopyrightText: 2026 Boumedine Billal
# SPDX-FileCopyrightText: 2026 Jason Mejane
# SPDX-License-Identifier: Apache-2.0

"""get_mls.py: a Multilingual LibriSpeech (MLS) set from Hugging Face, as transcribe reads it.

    python tools/eval/get_mls.py [--lang french] [--split dev] [--out data/mls-<lang>-<split>] [--limit N]

French dev: 2416 clips, 10.1 h; test: 2426 clips, 10.1 h (a 157 MB download each, 2.3 GB of .f32). Writes <id>.f32
(16 kHz mono, raw float32 little-endian) for each clip and refs.json ({id: text}); the id's first field is the
speaker. The audio is Hugging Face's Opus copy of MLS, at a pinned revision. MLS: CC BY 4.0 (Pratap et al., 2020).
Needs numpy, soundfile and pyarrow (pip install numpy soundfile pyarrow).
"""
import argparse
import io
import json
import os
import urllib.request

import numpy as np
import pyarrow.parquet as pq
import soundfile as sf

REPO = "facebook/multilingual_librispeech"
REVISION = "2e83e61823b4c47dcbcb1980bb88601274127609"
HERE = os.path.dirname(os.path.abspath(__file__))
DATA = os.path.normpath(os.path.join(HERE, "..", "..", "data"))


def url(lang, split):
    return "https://huggingface.co/datasets/%s/resolve/%s/%s/%s-00000-of-00001.parquet" % (REPO, REVISION, lang, split)


def default_out(lang, split):
    return os.path.join(DATA, "mls-%s-%s" % (lang, split))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--lang", default="french")
    ap.add_argument("--split", default="dev", choices=["dev", "test"])
    ap.add_argument("--out", help="default: data/mls-<lang>-<split>")
    ap.add_argument("--limit", type=int, help="the first N clips only")
    ap.add_argument("--parquet", help="an already downloaded parquet file instead of Hugging Face")
    a = ap.parse_args()
    a.out = a.out or default_out(a.lang, a.split)
    os.makedirs(a.out, exist_ok=True)
    if a.parquet:
        data = open(a.parquet, "rb").read()
    else:
        print("reading", url(a.lang, a.split))
        with urllib.request.urlopen(url(a.lang, a.split), timeout=60) as r:
            data = r.read()
    t = pq.read_table(io.BytesIO(data), columns=["id", "transcript", "audio"])
    refs, sec = {}, 0.0
    for row in t.slice(0, a.limit).to_pylist():
        x, sr = sf.read(io.BytesIO(row["audio"]["bytes"]), dtype="float32")
        assert sr == 16000 and x.ndim == 1, row["id"]
        x.astype("<f4").tofile(os.path.join(a.out, row["id"] + ".f32"))
        refs[row["id"]] = row["transcript"]
        sec += len(x) / sr
        if len(refs) % 100 == 0:
            print("\r  %d clips" % len(refs), end="", flush=True)
    print()
    refs = {k: refs[k] for k in sorted(refs)}
    json.dump(refs, open(os.path.join(a.out, "refs.json"), "w", encoding="utf-8"), indent=0, ensure_ascii=False)
    print("%d clips (%.2f h) in %s" % (len(refs), sec / 3600, a.out))


if __name__ == "__main__":
    main()
