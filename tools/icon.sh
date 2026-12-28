#!/bin/sh
set -eu
dir=.build/Blotch.iconset
mkdir -p "$dir"
# Keep the native icon inset, including on Retina screens.
render() {
    size=$1
    inset=$(( (size * 100 + 512) / 1024 ))
    side=$(( size - inset * 2 ))
    rsvg-convert -w "$side" -h "$side" --page-width "$size" --page-height "$size" \
        --left "$inset" --top "$inset" assets/Blotch.svg -o "$2"
}
for size in 16 32 128 256 512; do
    render "$size" "$dir/icon_${size}x${size}.png"
    render "$((size * 2))" "$dir/icon_${size}x${size}@2x.png"
done
iconutil -c icns "$dir" -o assets/Blotch.icns
mkdir -p docs/screens
cp "$dir/icon_128x128@2x.png" docs/screens/icon.png
