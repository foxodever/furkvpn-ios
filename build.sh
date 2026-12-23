#!/usr/bin/env bash
# Сборка на macOS (Xcode 26+ и XcodeGen): build/Otvetchik-<версия>.ipa без подписи разработчика
# (ad-hoc), для переподписи своим сертификатом (ESign, Sideloadly, AltStore и т. п.) или TrollStore.
set -euo pipefail
cd "$(dirname "$0")"
OUT=build
xcodegen generate
xcodebuild -project Otvetchik.xcodeproj -scheme Otvetchik -configuration Release \
  -sdk iphoneos -destination 'generic/platform=iOS' -derivedDataPath "$OUT/dd" \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" build
APP="$OUT/dd/Build/Products/Release-iphoneos/Otvetchik.app"
rm -rf "$OUT/Payload" && mkdir -p "$OUT/Payload" && cp -R "$APP" "$OUT/Payload/"
codesign -f -s - "$OUT/Payload/Otvetchik.app"
VERSION=$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$OUT/Payload/Otvetchik.app/Info.plist")
(cd "$OUT" && rm -f Otvetchik-*.ipa && zip -qry "Otvetchik-$VERSION.ipa" Payload)
ls -la "$OUT"/Otvetchik-*.ipa
