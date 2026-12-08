#!/bin/bash
# 编译并打包 QuickShot.app（同时支持 Apple 芯片和 Intel）
#   ./build.sh          → build/QuickShot.app
#   ./build.sh zip      → 另外生成 build/QuickShot.zip，用于上传到 GitHub Release
set -euo pipefail
cd "$(dirname "$0")"
APP=build/QuickShot.app
FRAMEWORKS=(-framework AppKit -framework ScreenCaptureKit -framework Carbon -framework ServiceManagement)
rm -rf "$APP" build/obj
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" build/obj
for arch in arm64 x86_64; do
  swiftc -O -swift-version 5 -target "$arch-apple-macos14.0" "${FRAMEWORKS[@]}" \
    Sources/*.swift -o "build/obj/QuickShot-$arch"
done
lipo -create build/obj/QuickShot-arm64 build/obj/QuickShot-x86_64 -output "$APP/Contents/MacOS/QuickShot"
cp Info.plist "$APP/Contents/Info.plist"
cp AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

# 有本地签名证书就用它（签名固定，重新编译后屏幕录制权限不会丢）；没有就用临时签名
IDENTITY="QuickShot Local Signing"
if security find-certificate -c "$IDENTITY" >/dev/null 2>&1; then
  codesign --force --sign "$IDENTITY" "$APP"
else
  echo "未找到证书 $IDENTITY，改用临时签名（每次编译后需重新授权屏幕录制）"
  codesign --force --sign - "$APP"
fi
echo "Built $APP"

if [[ "${1:-}" == "zip" ]]; then
  rm -f build/QuickShot.zip
  ditto -c -k --keepParent "$APP" build/QuickShot.zip
  echo "Packed build/QuickShot.zip"
fi
