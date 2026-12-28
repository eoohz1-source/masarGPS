#!/bin/bash
# يشغّل التطبيق في محاكي آيفون ويتأكد إنه ما يطيح، ويحفظ صورة للشاشة.
set -euo pipefail
cd "$(dirname "$0")/.."
bash Scripts/build-core.sh iphonesimulator
xcodebuild -project Masar.xcodeproj -scheme Masar -configuration Debug \
  -sdk iphonesimulator -destination 'generic/platform=iOS Simulator' -derivedDataPath build/derived-sim \
  ARCHS=arm64 CODE_SIGNING_ALLOWED=NO build
device=$(xcrun simctl list devices available | grep -E '^ +iPhone' | grep -oE '[0-9A-F-]{36}' | tail -1)
xcrun simctl boot "$device" || true
xcrun simctl bootstatus "$device" -b
xcrun simctl install "$device" build/derived-sim/Build/Products/Debug-iphonesimulator/Masar.app
xcrun simctl privacy "$device" grant location com.faisal.masar || true
pid=$(xcrun simctl launch "$device" com.faisal.masar -welcomed YES | awk '{print $2}')
sleep 20
xcrun simctl io "$device" screenshot build/screenshot.png
kill -0 "$pid" && echo "التطبيق شغال وما طاح (pid $pid)"
