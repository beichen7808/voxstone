#!/bin/bash
# 语砚 VoxStone macOS 实机验证脚本
# 用法:
#   ./verify.sh [--check-only] [路径/to/VoxStone-macos.dmg]
# 默认 DMG 路径为 ~/Downloads/VoxStone-macos.dmg
set -euo pipefail

usage() {
    cat <<'EOF'
用法: ./verify.sh [--check-only] [DMG 路径]

  --check-only   只做签名、架构、版本检查，不安装也不启动
  默认 DMG       ~/Downloads/VoxStone-macos.dmg
EOF
}

CHECK_ONLY=0
DMG_PATH=""

for arg in "$@"; do
    case "$arg" in
        --check-only) CHECK_ONLY=1 ;;
        -h|--help) usage; exit 0 ;;
        -*) echo "未知参数: $arg" >&2; usage; exit 2 ;;
        *) DMG_PATH="$arg" ;;
    esac
done

DMG_PATH="${DMG_PATH:-$HOME/Downloads/VoxStone-macos.dmg}"

if [ ! -f "$DMG_PATH" ]; then
    echo "找不到 DMG: $DMG_PATH" >&2
    usage
    exit 2
fi

MOUNT_POINT="$(mktemp -d /tmp/voxstone-verify.XXXXXX)"
cleanup() {
    hdiutil detach "$MOUNT_POINT" >/dev/null 2>&1 || true
    rmdir "$MOUNT_POINT" >/dev/null 2>&1 || true
}
trap cleanup EXIT

fail() {
    echo "验证失败: $1" >&2
    exit 1
}

echo "== 系统环境 =="
sw_vers
NATIVE_ARCH="$(uname -m)"
echo "本机架构: $NATIVE_ARCH"
echo

MAJOR_VERSION="$(sw_vers -productVersion | cut -d. -f1)"
if [ "$MAJOR_VERSION" -lt 14 ]; then
    fail "需要 macOS 14 或更高版本"
fi

echo "== 挂载 DMG =="
hdiutil attach "$DMG_PATH" -nobrowse -readonly -mountpoint "$MOUNT_POINT" >/dev/null
echo "已挂载: $DMG_PATH"
echo

APP_PATH="$(find "$MOUNT_POINT" -maxdepth 1 -name "*.app" -print -quit)"
[ -n "$APP_PATH" ] || fail "DMG 中没有找到 .app"
BIN_PATH="$APP_PATH/Contents/MacOS/VoiceInput"
[ -f "$BIN_PATH" ] || fail "缺少可执行文件 Contents/MacOS/VoiceInput"

VERSION="$(plutil -extract CFBundleShortVersionString raw "$APP_PATH/Contents/Info.plist")"
echo "App: $(basename "$APP_PATH")"
echo "版本: $VERSION"
echo

echo "== 架构检查 =="
ARCHS="$(lipo -archs "$BIN_PATH")"
echo "包含架构: $ARCHS"
echo "$ARCHS" | grep -qw "$NATIVE_ARCH" || fail "产物不包含本机架构 $NATIVE_ARCH"
echo

echo "== 签名检查 =="
codesign --verify --deep --strict --verbose=2 "$APP_PATH"
SIGN_INFO="$(codesign -dv --verbose=4 "$APP_PATH" 2>&1 || true)"
if echo "$SIGN_INFO" | grep -q "Signature=adhoc"; then
    SIGN_TYPE="ad-hoc（未公证）"
elif echo "$SIGN_INFO" | grep -q "Authority=Developer ID Application"; then
    SIGN_TYPE="Developer ID"
else
    SIGN_TYPE="其他"
fi
echo "签名类型: $SIGN_TYPE"

if [ "$SIGN_TYPE" = "ad-hoc（未公证）" ]; then
    echo "Gatekeeper: ad-hoc 签名会被拒绝，这是预期行为"
else
    if spctl --assess --type execute "$APP_PATH" >/dev/null 2>&1; then
        echo "Gatekeeper: 通过"
    else
        echo "Gatekeeper: 未通过（可能尚未公证）"
    fi
fi
echo

if [ "$CHECK_ONLY" -eq 1 ]; then
    echo "仅检查模式，跳过安装与启动"
    exit 0
fi

echo "== 安装到 ~/Applications =="
DEST_DIR="$HOME/Applications"
DEST_APP="$DEST_DIR/$(basename "$APP_PATH")"
mkdir -p "$DEST_DIR"
rm -rf "$DEST_APP"
ditto "$APP_PATH" "$DEST_APP"
echo "已安装: $DEST_APP"
echo

if xattr -p com.apple.quarantine "$DEST_APP" >/dev/null 2>&1; then
    echo "检测到 quarantine 属性（来自浏览器下载）"
    echo "首次启动会被 Gatekeeper 拦截。"
    read -r -p "是否现在移除 quarantine 以便继续启动？[y/N] " answer
    if [[ "${answer:-}" =~ ^[Yy]$ ]]; then
        xattr -dr com.apple.quarantine "$DEST_APP"
        echo "已移除 quarantine"
    else
        echo "保留 quarantine。请先在 系统设置 → 隐私与安全性 中允许，再重新运行本脚本。"
        exit 1
    fi
    echo
fi

echo "== 启动 App =="
open "$DEST_APP"
RUNNING=0
for _ in $(seq 1 10); do
    if pgrep -x "VoiceInput" >/dev/null 2>&1; then
        RUNNING=1
        break
    fi
    sleep 1
done

if [ "$RUNNING" -eq 0 ]; then
    echo "App 进程未启动。" >&2
    echo "如果弹出了安全提示，请到 系统设置 → 隐私与安全性 → 仍要打开，然后重新运行。" >&2
    exit 1
fi
echo "App 已启动（进程 VoiceInput）"
echo

cat <<'EOF'
== 手动验证清单 ==
[ ] 菜单栏出现语砚图标
[ ] 麦克风权限已授予
[ ] 辅助功能权限已授予（用于把文字输入到当前应用）
[ ] 按快捷键能开始/结束录音，悬浮条正常显示且不抢焦点
[ ] 识别文字能输入到其他应用（如文本编辑、浏览器输入框）
[ ] 设置窗口能打开，修改后能保存
[ ] 开机自启开关可用（按需）
EOF

read -r -p "以上项目是否全部通过？[y/N] " result
if [[ "${result:-}" =~ ^[Yy]$ ]]; then
    echo "验证结果: PASS"
    exit 0
else
    echo "验证结果: FAIL"
    exit 1
fi
