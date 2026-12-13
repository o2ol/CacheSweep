#!/bin/bash
# Build an unsigned IPA (sign it with your own certificate before installing).
set -euo pipefail
cd "$(dirname "$0")"

export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"

xcodebuild -project poc/CacheSweep.xcodeproj -scheme CacheSweep \
  -configuration Release -sdk iphoneos -destination 'generic/platform=iOS' \
  -archivePath build/CacheSweep.xcarchive archive \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" \
  >/dev/null

rm -rf build/ipa && mkdir -p build/ipa/Payload
cp -R build/CacheSweep.xcarchive/Products/Applications/CacheSweep.app build/ipa/Payload/
( cd build/ipa && zip -qry ../../CacheSweep-unsigned.ipa Payload )

echo "built: CacheSweep-unsigned.ipa"
ls -lh CacheSweep-unsigned.ipa
