#!/bin/bash
# SPDX-FileCopyrightText: 2026 Boumedine Billal
# SPDX-License-Identifier: Apache-2.0
# run_wer.sh [set folder] [mode]: the engine's host build on every clip of a set (get_librispeech.py), in parallel,
# then the WER and its confidence intervals (wer.py --ci). The host build computes what the chip computes, bit for bit.
#   bash tools/eval/run_wer.sh                            data/test-clean, int+beam4 (the firmware's configuration)
#   bash tools/eval/run_wer.sh data/test-clean int        the greedy search
#   PIEASR_LANG=fr bash tools/eval/run_wer.sh data/mls-french-dev     French (get_mls.py): its model and tables
# Environment: PIEASR_LANG (en or fr, default en), MODEL (default models/kroko-<lang>-q24-v1.bin), JOBS (default all
# cores), NORM (whisper or plain for English, default whisper; fr for French).
# Output: build/wer/<set>_<mode>.tsv, the encoder CRCs in build/wer/<set>_<mode>.err.
set -e
REPO=$(cd "$(dirname "$0")/../.." && pwd)
SET=$(cd "${1:-$REPO/data/test-clean}" && pwd)
MODE=${2:-int+beam4}
LANG_=${PIEASR_LANG:-en}
MODEL=${MODEL:-$REPO/models/kroko-$LANG_-q24-v1.bin}
JOBS=${JOBS:-$(nproc)}
OUT=$REPO/build/wer
BUILD=$REPO/build/host
[ "$LANG_" = en ] || BUILD=$REPO/build/host-$LANG_    # one build folder per language (the option stays in the cache)
[ "$LANG_" = en ] && NORM=${NORM:-whisper} || NORM=${NORM:-$LANG_}
[[ $LANG_-$NORM =~ ^(en-whisper|en-plain|fr-fr)$ ]] || echo "warning: NORM=$NORM is not a normalizer for $LANG_" >&2
cmake -S "$REPO/pieasr/host" -B "$BUILD" -DPIEASR_LANG="$LANG_" > /dev/null
cmake --build "$BUILD" --target transcribe -j "$JOBS" > /dev/null
mkdir -p "$OUT"
NAME=$(basename "$SET")_$MODE
T0=$(date +%s)
ls "$SET"/*.f32 | xargs -P "$JOBS" -n 20 "$BUILD/transcribe" "$MODEL" "$MODE" 2> "$OUT/$NAME.err" |
    sed "s#^$SET/##" | sort > "$OUT/$NAME.tsv"
echo "$(wc -l < "$OUT/$NAME.tsv") clips in $(( $(date +%s) - T0 )) s: $OUT/$NAME.tsv"
python3 "$REPO/tools/eval/wer.py" --refs "$SET/refs.json" --norm "$NORM" --ci "$OUT/$NAME.tsv"
