#!/bin/bash
# Build the independent PCM reference decoder on the test host. Nothing is linked into Studio.
set -euo pipefail
work=$1
revision=67eaf127c78e4ca02f84c187a1511e731a459ad4
git -C "$work" init --quiet libiamf
source_dir="$work/libiamf"
git -C "$source_dir" remote add origin https://github.com/AOMediaCodec/libiamf.git
git -C "$source_dir" sparse-checkout init --cone
git -C "$source_dir" sparse-checkout set code
git -C "$source_dir" fetch --quiet --no-tags --depth 1 --filter=blob:none origin "$revision"
git -C "$source_dir" checkout --quiet --detach "$revision"
git -C "$source_dir" submodule update --init --depth 1 code/dep_external/src/oar
cmake -S "$source_dir/code" -B "$work/iamf-build" -DCMAKE_BUILD_TYPE=Release \
  -DENABLE_BUILD_CODECS=OFF -DIAMF_ENABLE_BINAURALIZER=OFF -DIAMF_TEST_TOOL=ON -DIAMF_BUILD_SHARED_LIB=OFF
cmake --build "$work/iamf-build" --target iamfdec --parallel 2
