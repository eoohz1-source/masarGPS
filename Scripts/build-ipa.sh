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
# ندمج ملفات المطور داخل التطبيق عشان ما يحتاج ينزّل شي على الجوال
ddi_commit=d35005adb77a9912fcacda65873cd7f08fb72f7f
ddi_base="https://raw.githubusercontent.com/doronz88/DeveloperDiskImage/$ddi_commit/PersonalizedImages"
fetch() {
  mkdir -p "$app/DDI/$1"
  for file in "${@:2}"; do
    curl -fsSL --retry 4 -o "$app/DDI/$1/$file" "$ddi_base/$1/$file"
    test -s "$app/DDI/$1/$file"
  done
}
fetch Xcode_iOS_DDI_Personalized BuildManifest.plist Image.dmg Image.dmg.trustcache
fetch Xcode_iOS_DDI_Cryptex BuildManifest.plist Image.dmg Image.dmg.trustcache Image.dmg.cryptex_info Image.dmg.root_hash
rm -rf build/Payload build/Masar.ipa
mkdir -p build/Payload
cp -R "$app" build/Payload/
(cd build && zip -qry Masar.ipa Payload && rm -rf Payload)
ls -lh build/Masar.ipa
