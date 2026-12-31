#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
bash Scripts/fetch-pets.sh
xcodegen generate
xcodebuild -project Wujie.xcodeproj -scheme Wujie -configuration Release \
  -sdk iphoneos -destination 'generic/platform=iOS' -derivedDataPath "$PWD/build/DerivedData" \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" ARCHS=arm64 build
out=$(mktemp -d "$PWD/build/pack.XXXXXX")
mkdir -p "$out/Payload"
ditto build/DerivedData/Build/Products/Release-iphoneos/Wujie.app "$out/Payload/Wujie.app"
ipa="$PWD/build/Wujie-1.1.0-b2-unsigned.ipa"
ditto -c -k --norsrc --noextattr --keepParent "$out/Payload" "$out/Wujie.ipa"
python3 Scripts/verify.py "$out/Wujie.ipa"
mv -f "$out/Wujie.ipa" "$ipa"
