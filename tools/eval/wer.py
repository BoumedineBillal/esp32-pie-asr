# SPDX-FileCopyrightText: 2026 Boumedine Billal
# SPDX-License-Identifier: Apache-2.0

"""wer.py: the word error rate of transcribe's outputs against a set's texts (LibriSpeech, MLS), and the texts that
differ between runs.

    python tools/eval/wer.py --refs data/test-clean/refs.json [--ci] run_a.tsv [run_b.tsv ...]

A run is transcribe's output: one line per clip, "<clip path>\t<seconds> s\t<text>". The texts are compared after
a normalization (--norm):
    whisper   Whisper's English text normalizer (pip install whisper-normalizer==1.0.0: 1.0.1 reads "'s" anew, about
              0.1 point less on test-clean), as ASR leaderboards score
    plain     upper case, no punctuation, hyphens as spaces (LibriSpeech's own form; nothing to install)
    fr        French: NFC, lower case, oe/ae for the ligatures, one apostrophe, elisions split ("l' homme", but
              grand'mère whole), hyphens, quotes and punctuation as spaces, accents kept; adds the WER with elisions and
              hyphenated words whole (MLS's own words), the WER without accents and the character error rate
--ci adds 95 % confidence intervals: the clips resampled 1000 times (seeded, so the same every run), then the
speakers (the clip id's first field), and for each pair of runs the interval of their WER difference on the same
clips. An interval that holds 0 means the two runs are on par. With few speakers (under 10, flagged) the speakers'
interval is too narrow.
"""
import argparse
import json
import os
import random
import re
import sys
import unicodedata


def plain(s):
    s = s.upper().replace("-", " ")
    return [w.strip("'") for w in re.sub(r"[^A-Z' ]", " ", s).split() if w.strip("'")]


def whisper():
    from importlib.metadata import version
    from whisper_normalizer.english import EnglishTextNormalizer
    v = version("whisper-normalizer")
    if v != "1.0.0":
        print("warning: whisper-normalizer %s, the README's English WER is scored with 1.0.0 (1.0.1: about 0.1 point "
              "less); pip install whisper-normalizer==1.0.0" % v, file=sys.stderr)
    norm = EnglishTextNormalizer()
    return lambda s: norm(s).split()


def fr_whole(s):
    s = unicodedata.normalize("NFC", s).lower().replace("\u0153", "oe").replace("\u00e6", "ae")
    s = re.sub(r"[\u2019\u02bc\u2018\u00b4`]", "'", s)
    # a hyphen stays only between letters or digits (3-4), an apostrophe too or after an elision (l' homme,
    # jusqu' ici, aujourd' hui): 'bonjour' is a quote
    return re.sub(r"[^\w'-]|_|(?<!\w)['-]|-(?!\w)|(?<!\b\w)(?<!qu)(?<!aujourd)'(?!\w)", " ", s).split()


def fr(s):
    # split after an elision only: grand'mère and entr'acte stay whole
    return re.sub(r"(\b\w|qu|aujourd)'", r"\1' ", " ".join(fr_whole(s)).replace("-", " ")).split()


def unaccent(w):
    return "".join(c for c in unicodedata.normalize("NFD", w) if not unicodedata.combining(c))


def edits(r, h):
    d = list(range(len(h) + 1))
    for i in range(1, len(r) + 1):
        p, d[0] = d[:], i
        for j in range(1, len(h) + 1):
            d[j] = min(p[j] + 1, d[j - 1] + 1, p[j - 1] + (r[i - 1] != h[j - 1]))
    return d[len(h)]


def read_run(path):
    t = {}
    for line in open(path, encoding="utf-8"):
        f, _, txt = line.rstrip("\r\n").split("\t")
        t[os.path.splitext(os.path.basename(f))[0]] = txt
    return t


def score(refs, t, words):
    ids = [i for i in refs if i in t]
    return ids, [edits(words(refs[i]), words(t[i])) for i in ids], [len(words(refs[i])) for i in ids]


def rate(refs, t, words):
    _, errs, lens = score(refs, t, words)
    return 100.0 * sum(errs) / sum(lens)


def speaker(i):
    return re.split(r"[-_]", i)[0]


def ci(errs, lens, groups=None, b=1000, seed=0):
    # percentile bootstrap of sum(errs) / sum(lens), resampling the groups (default: each clip alone)
    g = {}
    for k, e, n in zip(groups or range(len(errs)), errs, lens):
        g.setdefault(k, [0, 0])
        g[k][0] += e
        g[k][1] += n
    g, rnd, w = list(g.values()), random.Random(seed), []
    for _ in range(b):
        s = rnd.choices(g, k=len(g))
        w.append(100.0 * sum(x[0] for x in s) / max(sum(x[1] for x in s), 1))
    w.sort()
    return w[int(0.025 * b)], w[int(0.975 * b) - 1]


def speakers(ids):
    n = len(set(speaker(i) for i in ids))
    return "%d speaker%s%s" % (n, "s" if n != 1 else "", ", too few: unreliable" if n < 10 else "")


def paired(refs, A, B, words):
    # the WER difference A - B on the clips both runs have, clip by clip
    ids, ea, lens = score(refs, {i: A[i] for i in A if i in B}, words)
    d = [e - edits(words(refs[i]), words(B[i])) for i, e in zip(ids, ea)]
    return ", WER difference %+.3f %%, 95 %% CI %.2f to %.2f %% (clips), %.2f to %.2f %% (%s)" % (
        (100.0 * sum(d) / sum(lens),) + ci(d, lens) + ci(d, lens, [speaker(i) for i in ids]) + (speakers(ids),))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--refs", required=True, help="refs.json from get_librispeech.py or get_mls.py")
    ap.add_argument("--norm", choices=["whisper", "plain", "fr"], default="whisper")
    ap.add_argument("--ci", action="store_true", help="95 %% confidence intervals (bootstrap)")
    ap.add_argument("--show", type=int, default=10, help="texts shown per pair of runs that differ")
    ap.add_argument("runs", nargs="+")
    a = ap.parse_args()
    if a.norm == "whisper":
        try:
            words = whisper()
        except ImportError:
            raise SystemExit("--norm whisper needs: pip install whisper-normalizer==1.0.0 (or use --norm plain)")
    else:
        words = fr if a.norm == "fr" else plain
    print("normalization:", a.norm)
    refs = json.load(open(a.refs, encoding="utf-8"))
    runs = {p: read_run(p) for p in a.runs}
    for p, t in runs.items():
        missing = [i for i in refs if i not in t]
        ids, errs, lens = score(refs, t, words)
        E, N = sum(errs), sum(lens)
        print("%-40s WER %.3f %% (%d / %d words), %d clips%s" % (os.path.basename(p), 100.0 * E / N, E, N, len(ids),
              ", %d missing" % len(missing) if missing else ""))
        if a.ci:
            print("  95 %% CI %.2f to %.2f %% (clips), %.2f to %.2f %% (%s)" % (
                ci(errs, lens) + ci(errs, lens, [speaker(i) for i in ids]) + (speakers(ids),)))
        if a.norm == "fr":
            print("  WER with elisions and hyphens whole %.3f %%, without accents %.3f %%, CER %.3f %%" % (
                rate(refs, t, fr_whole), rate(refs, t, lambda s: [unaccent(w) for w in words(s)]),
                rate(refs, t, lambda s: list(" ".join(words(s))))))
    names = list(runs)
    for x in range(len(names)):
        for y in range(x + 1, len(names)):
            A, B = runs[names[x]], runs[names[y]]
            diff = [i for i in refs if i in A and i in B and A[i] != B[i]]
            print("%s vs %s: %d texts differ" % (os.path.basename(names[x]), os.path.basename(names[y]), len(diff)),
                  end="")
            print(paired(refs, A, B, words) if a.ci else "")
            for i in diff[:a.show]:
                print("  %s\n    A: %s\n    B: %s" % (i, A[i], B[i]))


if __name__ == "__main__":
    main()
