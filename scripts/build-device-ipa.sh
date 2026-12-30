#!/bin/sh
# 真机未签名 IPA（ad-hoc 签名嵌入 entitlements，供全能签等重签工具读取权限需求）。
# 切勿加 CODE_SIGNING_ALLOWED=NO：那样二进制无 CSSLOT_ENTITLEMENTS，
# 全能签「智能启用证书权限」读不到 family-controls/App Group 需求。
# iOS 26 SDK 要求显式 AD_HOC_CODE_SIGNING_ALLOWED=YES，否则 xcodebuild 报
# "Ad Hoc code signing is not allowed with SDK 'iOS 26.x'"。
set -eu
cd "$(dirname "$0")/.."
xcodegen generate --spec project.yml
xcodebuild -project AmoreChatStandalone.xcodeproj -scheme AmoreChatStandalone \
  -configuration Release -destination 'generic/platform=iOS' \
  -derivedDataPath build/DerivedData \
  CODE_SIGNING_ALLOWED=YES CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="-" DEVELOPMENT_TEAM="" \
  AD_HOC_CODE_SIGNING_ALLOWED=YES \
  build
APP=$(find build/DerivedData/Build/Products/Release-iphoneos -maxdepth 1 -name '*.app' | head -1)
echo "== 主 App entitlements（必须含 family-controls）=="
codesign -d --entitlements :- "$APP" 2>/dev/null | grep -A2 family-controls || { echo "缺 family-controls，勿发包"; exit 1; }
mkdir -p build/Payload && rm -rf build/Payload/*.app && cp -R "$APP" build/Payload/
(cd build && zip -qry AmoreChat-unsigned.ipa Payload)
echo "OK build/AmoreChat-unsigned.ipa"
