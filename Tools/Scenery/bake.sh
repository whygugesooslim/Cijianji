#!/bin/sh
# Invocation from Xcode, make covers and trial packaging. Only Apple tools
# are needed. A successful render is reusable across simulator/device builds.
set -eu
root=$(cd "$(dirname "$0")/../.." && pwd)
sky="$root/Diary/Sky"
art="$root/Tools/Scenery"
cache="$root/.build/Diary/Scenery"
mode=${1:-full}
mkdir -p "$cache"
cd "$root"
paint="SkyPaint SkyMarks SkyDaylight FirstLight"
inputs="Diary/Sky/SkyComposition.h Diary/Sky/SkyBrush.h Diary/Sky/SkyBridge.h Diary/Sky/WaterLight.swift Diary/Sky/FirstLightMap.swift"
for unit in $paint; do inputs="$inputs Diary/Sky/$unit.c"; done
hash=$(/usr/bin/shasum -a 256 $inputs Tools/Scenery/* | /usr/bin/shasum -a 256 | cut -d ' ' -f1)
valid() {
  test -f "$cache/tiles" && test "$(cat "$cache/tiles")" = "$hash" || return 1
  for key in Cloud Starlight Galaxy Nebula Water Crystal Fragments; do
    test -s "$cache/Arc${key}Tile.jpg" || return 1
    test "$mode" = tiles || test -s "$cache/Arc$key.jpg" || return 1
  done
  test "$mode" != tiles || return 0
  test -f "$cache/version" && test "$(cat "$cache/version")" = "$hash" || return 1
  for key in Water Crystal Fragments; do test -s "$cache/Arc$key.mp4" || return 1; done
}
if ! valid; then
  stage=$(mktemp -d "$cache/Render.XXXXXXXX")
  trap 'cd "$root"; /usr/bin/python3 -B -c "import sys,shutil;shutil.rmtree(sys.argv[1])" "$stage"' EXIT
  cd "$stage"
  # Use a short relative temp path for swift-driver in a non-ASCII checkout.
  export TMPDIR=./ SDKROOT="$(xcrun --sdk macosx --show-sdk-path)"
  export CLANG_MODULE_CACHE_PATH="$stage/Modules" SWIFT_MODULE_CACHE_PATH="$stage/Modules"
  unset IPHONEOS_DEPLOYMENT_TARGET MACOSX_DEPLOYMENT_TARGET
  for unit in $paint; do xcrun --sdk macosx clang -O3 -fblocks -c "$sky/$unit.c"; done
  xcrun --sdk macosx clang++ -std=c++17 -O3 -fblocks -I "$sky" -c "$art/Fragments.cpp" "$art/Prism.cpp"
  xcrun --sdk macosx swiftc -parse-as-library -D DIARY_BAKE -O -I "$sky" -sdk "$SDKROOT" -import-objc-header "$art/Art.h" \
    "$art/Bake.swift" "$sky/WaterLight.swift" "$sky/FirstLightMap.swift" Sky*.o FirstLight.o Prism.o Fragments.o -lc++ -o Render
  ./Render "$art" "$stage" "$mode"
  mv Arc*.jpg "$cache"
  if test "$mode" != tiles; then
    mv Arc*.mp4 "$cache"
    echo "$hash" > "$cache/version"
  fi
  echo "$hash" > "$cache/tiles"
  valid
fi
