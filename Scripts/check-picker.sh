#!/bin/bash
# Disposable simulator project. Keep document sharing out of the shipping application.
set -euo pipefail
simulator="$1"
root="$PWD/build/PickerProject"
mkdir -p "$root"
cp -R App Resources PresetKit Tests UITests ResourcesRoot.plist project.yml "$root/"
cd "$root"
rm -rf PresetKit/.build
/usr/libexec/PlistBuddy -c "Set :LSSupportsOpeningDocumentsInPlace true" ResourcesRoot.plist
/usr/libexec/PlistBuddy -c "Add :UIFileSharingEnabled bool true" ResourcesRoot.plist
cat >> project.yml <<'YAML'
  WujiePickerTests:
    type: bundle.ui-testing
    platform: iOS
    sources:
      - path: UITests
    settings:
      base:
        PRODUCT_BUNDLE_IDENTIFIER: com.wujie.indigoagent.uitests
        TEST_TARGET_NAME: Wujie
    dependencies:
      - target: Wujie
schemes:
  PickerCheck:
    build:
      targets:
        Wujie: all
    test:
      targets:
        - WujiePickerTests
YAML
xcodegen generate
xcodebuild -project Wujie.xcodeproj -scheme PickerCheck -destination "platform=iOS Simulator,id=$simulator" \
  -derivedDataPath "$root/DerivedData" -resultBundlePath "$root/Picker.xcresult" \
  -parallel-testing-enabled NO test
