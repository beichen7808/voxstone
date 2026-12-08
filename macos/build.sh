#!/bin/bash
set -e
cd "$(dirname "$0")"

APP_NAME="VoiceInput"
# 构建到不受 iCloud/文件同步影响的目录，避免签名被 FinderInfo 破坏
APP_BUNDLE="$HOME/Applications/语砚 VoxStone.app"
OLD_APP_BUNDLE="$HOME/Applications/VoiceInput.app"

# 使用 SwiftPM 构建（WhisperKit 依赖），同时产出 arm64 和 x86_64
SWIFT_FLAGS=()
if [ "${BETA_UNLOCK:-}" = "1" ] || [ "${BETA_UNLOCK:-}" = "true" ]; then
    SWIFT_FLAGS+=(-Xswiftc -DBETA_UNLOCK)
    echo "内测模式：BETA_UNLOCK"
fi

swift build -c release --arch arm64 --arch x86_64 "${SWIFT_FLAGS[@]}"
BIN_PATH="$(swift build -c release --arch arm64 --arch x86_64 "${SWIFT_FLAGS[@]}" --show-bin-path)"

rm -rf "$APP_BUNDLE"
rm -rf "$OLD_APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS"

# 离线标点模型体积较大，不提交到 git，构建时按需下载
PUNCT_MODEL="Resources/punct/model.int8.onnx"
if [ ! -s "$PUNCT_MODEL" ]; then
    echo "下载离线标点模型..."
    mkdir -p Resources/punct
    curl -L --fail --retry 2 -o "$PUNCT_MODEL.tmp" \
        "https://hf-mirror.com/ranger810/sherpa-onnx-punct-ct-transformer-zh-en-vocab272727-2024-04-12-int8/resolve/main/model.int8.onnx" \
        || curl -L --fail --retry 2 -o "$PUNCT_MODEL.tmp" \
        "https://huggingface.co/ranger810/sherpa-onnx-punct-ct-transformer-zh-en-vocab272727-2024-04-12-int8/resolve/main/model.int8.onnx"
    mv "$PUNCT_MODEL.tmp" "$PUNCT_MODEL"
fi

cp "$BIN_PATH/$APP_NAME" "$APP_BUNDLE/Contents/MacOS/$APP_NAME"
cp Vendor/onnxruntime/lib/libonnxruntime.dylib "$APP_BUNDLE/Contents/MacOS/"
cp Resources/Info.plist "$APP_BUNDLE/Contents/Info.plist"
mkdir -p "$APP_BUNDLE/Contents/Resources"
cp icon/AppIcon.icns "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
cp icon/icon.png "$APP_BUNDLE/Contents/Resources/AppIcon.png"
mkdir -p "$APP_BUNDLE/Contents/Resources/punct"
cp "$PUNCT_MODEL" "$APP_BUNDLE/Contents/Resources/punct/"

# 发布时由 CI 注入 tag 版本号（如 v1.4.1 -> 1.4.1）
if [ -n "${APP_VERSION:-}" ]; then
    /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $APP_VERSION" "$APP_BUNDLE/Contents/Info.plist"
    echo "版本号: $APP_VERSION"
fi

xattr -cr "$APP_BUNDLE"

# 优先用固定的本地开发证书签名，保证重编译后授权不丢；没有则回退 ad-hoc
# CI 中传入 SIGN_IDENTITY（Developer ID Application: ...）时会启用强化运行时和权限声明
ENTITLEMENTS="${ENTITLEMENTS:-Resources/VoxStone.entitlements}"

# 先给内嵌的 onnxruntime 签名，避免 --deep 漏签导致加载失败
DYLIB="$APP_BUNDLE/Contents/MacOS/libonnxruntime.dylib"
if [ -n "${SIGN_IDENTITY:-}" ]; then
    codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" "$DYLIB"
elif codesign --force --sign "VoiceInput Local Signing" "$DYLIB" 2>/dev/null; then
    :
else
    codesign --force --sign - "$DYLIB"
fi

if [ -n "${SIGN_IDENTITY:-}" ]; then
    echo "使用 Developer ID 签名: $SIGN_IDENTITY"
    codesign --force --deep --options runtime --timestamp \
        --entitlements "$ENTITLEMENTS" \
        --sign "$SIGN_IDENTITY" "$APP_BUNDLE"
elif codesign --force --deep --sign "VoiceInput Local Signing" "$APP_BUNDLE" 2>/dev/null; then
    echo "已用固定证书签名"
elif codesign --force --deep --sign "8A7DDEDC95B57AEDA77B3EE9CFA4D34BBEDC2FF0" "$APP_BUNDLE" 2>/dev/null; then
    echo "已用开发证书签名"
else
    codesign --force --deep --sign - "$APP_BUNDLE"
    echo "已用 ad-hoc 签名"
fi

echo "构建完成: $APP_BUNDLE"
lipo -info "$APP_BUNDLE/Contents/MacOS/$APP_NAME"
