#!/bin/bash
set -uo pipefail

rm -rf build/
mkdir -p build

echo "Build Started!"
echo
xcodebuild -version || true
echo

# 全量日志落 build/xcodebuild.log（CI artifact 会带出）；
# 失败时把 error 行和日志尾部直接打印到 CI 输出，不用再下载日志猜。
if command -v xcpretty >/dev/null 2>&1; then
  xcodebuild \
    -project lara.xcodeproj \
    -scheme lara \
    -configuration Debug \
    -sdk iphoneos \
    -arch arm64e \
    CODE_SIGNING_ALLOWED=NO \
    CODE_SIGNING_REQUIRED=NO \
    CODE_SIGN_IDENTITY="" \
    CODE_SIGN_ENTITLEMENTS="Config/lara.entitlements" \
    archive \
    -archivePath "$PWD/build/lara.xcarchive" 2>&1 | tee "$PWD/build/xcodebuild.log" | xcpretty
  BUILD_STATUS=${PIPESTATUS[0]}
else
  xcodebuild \
    -project lara.xcodeproj \
    -scheme lara \
    -configuration Debug \
    -sdk iphoneos \
    -arch arm64e \
    CODE_SIGNING_ALLOWED=NO \
    CODE_SIGNING_REQUIRED=NO \
    CODE_SIGN_IDENTITY="" \
    CODE_SIGN_ENTITLEMENTS="Config/lara.entitlements" \
    archive \
    -archivePath "$PWD/build/lara.xcarchive" 2>&1 | tee "$PWD/build/xcodebuild.log"
  BUILD_STATUS=${PIPESTATUS[0]}
fi

if [ "$BUILD_STATUS" -ne 0 ]; then
  echo
  echo "===== xcodebuild FAILED (exit $BUILD_STATUS) ====="
  echo "----- error lines -----"
  grep -nE "error:|fatal error|BUILD FAILED|The following build commands failed" "$PWD/build/xcodebuild.log" | head -n 100 || true
  echo "----- last 80 lines of build/xcodebuild.log -----"
  tail -n 80 "$PWD/build/xcodebuild.log" || true
  echo "===== end xcodebuild failure output ====="
  exit "$BUILD_STATUS"
fi

set -e

APP_PATH="$PWD/build/lara.xcarchive/Products/Applications/lara.app"
if [ ! -d "$APP_PATH" ]; then
  echo "Missing app at $APP_PATH"
  exit 1
fi
rm -rf "$PWD/build/Payload"
mkdir -p "$PWD/build/Payload"
cp -R "$APP_PATH" "$PWD/build/Payload/"

plutil -replace UIFileSharingEnabled -bool YES "$PWD/build/Payload/lara.app/Info.plist"

if ! command -v ldid >/dev/null 2>&1; then
  echo "ERROR: ldid not installed. Install with: brew install ldid" >&2
  exit 1
fi
ldid -SConfig/lara.entitlements "$PWD/build/Payload/lara.app/lara"
(cd "$PWD/build" && /usr/bin/zip -qry lara.ipa Payload)

echo
echo "build successful!"
echo "ipa at: build/lara.ipa"
exit 0
