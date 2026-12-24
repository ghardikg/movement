#!/bin/zsh
# Compares detectors on identical rendered clips. usage: compare_detectors.sh <work dir> [python with mediapipe] [dir with lite.task and full.task]
set -e
here=${0:a:h}; work=$1; py=$2; models=$3
cd $here/../MovementKit
# Build outside Desktop: iCloud tags files there and code signing then refuses them.
build=${TMPDIR:-/tmp}/movement-build
swift build -c release -q --scratch-path $build
bin=$(swift build -c release --scratch-path $build --show-bin-path)/trackbench
$bin render all $work
names=(vision)
# Timings run one at a time so they do not disturb each other; the rest runs in parallel.
for c in $work/*(/); do $bin vision $c; done
if [[ -n $py ]]; then
  names+=(mp_lite mp_full)
  for m in lite full; do $py $here/mediapipe_bench.py $work/swings $models/$m.task mp_$m 2>/dev/null; done
  for c in $work/*(/); do [[ $c:t == swings ]] && continue
    for m in lite full; do $py $here/mediapipe_bench.py $c $models/$m.task mp_$m >/dev/null 2>&1 & done
  done; wait
fi
for c in $work/*(/); do (for n in $names; do $bin score $c $n; done > $c/score.txt) & done; wait
cat $work/*/score.txt
