#!/bin/bash
# Builds "Rumble Piano.app" next to this script. Needs the Xcode Command Line Tools.
#   ./build.sh              for this Mac
#   ./build.sh --universal  for Apple silicon and Intel
set -euo pipefail
cd "$(dirname "$0")"

if ! xcrun --find swiftc >/dev/null 2>&1; then
  echo "Swiftコンパイラが見つかりません。次を実行してインストールしてから、もう一度お試しください:"
  echo "  xcode-select --install"
  exit 1
fi

archs=("$(uname -m)")
[ "${1:-}" = "--universal" ] && archs=(arm64 x86_64)
app="Rumble Piano.app"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

bins=()
for arch in "${archs[@]}"; do
  echo "ビルド中 ($arch)…"
  xcrun clang -c -O2 -fobjc-arc -fmodules -Wall -target "$arch-apple-macos12.0" Sources/App/UsbPad.m -o "$work/UsbPad-$arch.o"
  xcrun swiftc -O -whole-module-optimization -swift-version 5 -module-name RumblePiano \
    -target "$arch-apple-macos12.0" Sources/Core/*.swift Sources/App/*.swift \
    -import-objc-header Sources/App/UsbPad.h "$work/UsbPad-$arch.o" -framework IOUSBHost -framework IOKit -o "$work/$arch"
  bins+=("$work/$arch")
done

rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
lipo -create "${bins[@]}" -output "$app/Contents/MacOS/RumblePiano"
cp Info.plist "$app/Contents/Info.plist"
codesign --force --sign - "$app"

echo "テスト中…"
"$app/Contents/MacOS/RumblePiano" --test
echo
echo "完成しました: $PWD/$app"
echo "起動: open \"$PWD/$app\""
