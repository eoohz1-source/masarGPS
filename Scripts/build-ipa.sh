#!/bin/bash
# يطلع build/Masar.ipa بدون توقيع، وبرنامج التثبيت (iloader / SideStore / Sideloadly) يوقّعه بحسابك.
set -euo pipefail
cd "$(dirname "$0")/.."
bash Scripts/build-core.sh iphoneos
xcodebuild -project Masar.xcodeproj -scheme Masar -configuration Release \
  -sdk iphoneos -destination 'generic/platform=iOS' -derivedDataPath build/derived \
  CURRENT_PROJECT_VERSION="${BUILD_NUMBER:-1}" \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" build
app=build/derived/Build/Products/Release-iphoneos/Masar.app
# فحص سريع قبل التغليف
test "$(/usr/libexec/PlistBuddy -c 'Print MinimumOSVersion' "$app/Info.plist")" = "18.0"
lipo -archs "$app/Masar" | grep -qw arm64
rm -rf build/Payload build/Masar.ipa
mkdir -p build/Payload
cp -R "$app" build/Payload/
(cd build && zip -qry Masar.ipa Payload && rm -rf Payload)
ls -lh build/Masar.ipa
