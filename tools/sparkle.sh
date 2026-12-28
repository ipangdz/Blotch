#!/bin/sh
# Only channel builds and the updater test need the Sparkle SDK.
set -eu
cd "$(dirname "$0")/.."
sdk=.build/sparkle-2.11.1
if [ ! -x "$sdk/bin/generate_appcast" ]; then
    mkdir -p .build
    work=$(mktemp -d .build/sparkle.XXXXXXXX)
    file=Sparkle-2.11.1.tar.xz
    digest=d1ab0b72bb04127d1bc3c530a65521a69399149c772d18937e4b5a18a73ade98
    curl --proto '=https' -fsSL --retry 3 "https://github.com/sparkle-project/Sparkle/releases/download/2.11.1/$file" -o "$work/$file"
    echo "$digest  $work/$file" | shasum -a 256 -c - >&2
    mkdir "$work/sdk"
    tar -xJf "$work/$file" -C "$work/sdk"
    mv "$work/sdk" "$sdk"
    unlink "$work/$file"
    rmdir "$work"
fi
echo "$PWD/$sdk"
