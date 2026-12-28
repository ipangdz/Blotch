#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
mkdir -p .build
cd .build
file=blood-0.0.25-macos-arm64.tar.gz
digest=d480f13c805a11a829297fd5dcc9cb0cef71fbcbbacae87725dd3edaabdbe566
if ! test -x toolchain/blood; then
    if ! echo "$digest  $file" | shasum -a 256 -c - >/dev/null 2>&1; then
        partial=$(mktemp "$file.XXXXXX")
        trap 'rm -f "$partial"' EXIT
        curl --proto '=https' -fLSs --retry 3 "https://github.com/anomalyco/blood/releases/download/v0.0.25/$file" -o "$partial"
        echo "$digest  $partial" | shasum -a 256 -c -
        mv "$partial" "$file"
    fi
    mkdir -p toolchain
    tar -xzf "$file" -C toolchain
fi
rev=9e9dcbe4f05e322a35e818c256b3e960c3a74f28
if ! test -e adapter/.git/HEAD; then
    git init -q adapter
fi
if ! git -C adapter rev-parse --verify HEAD >/dev/null 2>&1; then
    git -C adapter fetch -q --depth=1 https://github.com/ungive/mediaremote-adapter.git "$rev"
    git -C adapter checkout -q --detach FETCH_HEAD
fi
test "$(git -C adapter rev-parse HEAD)" = "$rev"
cmake -S adapter -B bridge -DCMAKE_BUILD_TYPE=Release -DCMAKE_OSX_DEPLOYMENT_TARGET=15.0
cmake --build bridge --parallel 4
