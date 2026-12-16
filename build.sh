#!/bin/zsh
# 构建 AI三等分.app（完整版四分屏 + 三等分菜单栏 App）与 Universal Release 压缩包（macOS 13+，arm64 + x86_64）。
# 用法：
#   ./build.sh                      # SwiftPM 编译 Universal Release、运行 swift test 与打包 dist/
#   ./build.sh --install            # 构建、备份旧版并安装到 ~/Applications（优先固定开发证书 + Hardened Runtime 签名）
#   ./build.sh --ci                 # CI 构建与纯单元测试模式
#   ./build.sh --update-assets      # 同步更新 assets/preview-icon.png
#   ./build.sh --sign-identity <ID> # 指定 --install 时的 codesign 签名身份（传 - 强制使用 ad-hoc）
set -euo pipefail

cd "$(dirname "$0")"

VERSION="${VERSION:-2.0.0}"
BUILD_NUMBER="${BUILD_NUMBER:-2}"
BUNDLE_ID="io.github.hongtang-me.ai-trio-tile"
APP_DISPLAY_NAME="AI三等分"
APP_NAME="${APP_DISPLAY_NAME}.app"
EXEC_NAME="AITrioTile"
ZIP_NAME="AITrioTile-v${VERSION}-universal.zip"

INSTALL=0
CI_MODE=0
UPDATE_ASSETS=0
NO_BACKUP=0
INSTALL_SIGN_IDENTITY=""
BACKUP_DIR="${BACKUP_DIR:-$HOME/Downloads/antigravity/备份}"

while [[ $# -gt 0 ]]; do
    case "$1" in
        --install)
            INSTALL=1
            shift
            ;;
        --ci)
            CI_MODE=1
            shift
            ;;
        --update-assets)
            UPDATE_ASSETS=1
            shift
            ;;
        --no-backup)
            NO_BACKUP=1
            shift
            ;;
        --sign-identity)
            if [[ $# -lt 2 ]]; then
                echo "缺少 --sign-identity 参数值" >&2
                exit 1
            fi
            INSTALL_SIGN_IDENTITY="$2"
            shift 2
            ;;
        -h|--help)
            sed -n '2,8p' "$0" | sed 's/^# \{0,1\}//'
            exit 0
            ;;
        *)
            echo "未知参数: $1" >&2
            exit 1
            ;;
    esac
done

if [[ "${CI:-}" == "true" ]]; then
    CI_MODE=1
fi

BUILD_DIR=$(mktemp -d /tmp/ai-trio-tile-build.XXXXXX)
trap 'rm -rf "$BUILD_DIR"' EXIT
APP="$BUILD_DIR/$APP_NAME"

mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" dist

echo "[1/6] Running SwiftPM unit tests (swift test)..."
swift test

echo "[2/6] Compiling Universal Release binary via SwiftPM (arm64 + x86_64)..."
swift build -c release --arch arm64 --arch x86_64
BIN_DIR="$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)"
BUILT_BIN="$BIN_DIR/$EXEC_NAME"

if [[ ! -x "$BUILT_BIN" ]]; then
    echo "未找到 SwiftPM 编译产物: $BUILT_BIN" >&2
    exit 1
fi

cp "$BUILT_BIN" "$APP/Contents/MacOS/$EXEC_NAME"
chmod +x "$APP/Contents/MacOS/$EXEC_NAME"

ARCHS="$(lipo -archs "$APP/Contents/MacOS/$EXEC_NAME")"
if [[ "$ARCHS" != *"arm64"* || "$ARCHS" != *"x86_64"* ]]; then
    echo "Universal 二进制架构校验失败: $ARCHS" >&2
    exit 1
fi

echo "[3/6] Generating AppIcon.icns..."
xcrun swift scripts/make_icon.swift \
    assets/icon_source.jpg \
    "$BUILD_DIR/AppIcon.iconset" \
    "$BUILD_DIR/preview-icon.png"
iconutil -c icns "$BUILD_DIR/AppIcon.iconset" -o "$APP/Contents/Resources/AppIcon.icns"

if [[ "$UPDATE_ASSETS" -eq 1 ]]; then
    mkdir -p assets
    cp "$BUILD_DIR/preview-icon.png" assets/preview-icon.png
fi

echo "[4/6] Writing Info.plist..."
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key>
    <string>${EXEC_NAME}</string>
    <key>CFBundleIdentifier</key>
    <string>${BUNDLE_ID}</string>
    <key>CFBundleName</key>
    <string>${APP_DISPLAY_NAME}</string>
    <key>CFBundleDisplayName</key>
    <string>${APP_DISPLAY_NAME}</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon.icns</string>
    <key>CFBundleIconName</key>
    <string>AppIcon</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${VERSION}</string>
    <key>CFBundleVersion</key>
    <string>${BUILD_NUMBER}</string>
    <key>LSApplicationCategoryType</key>
    <string>public.app-category.utilities</string>
    <key>LSMinimumSystemVersion</key>
    <string>13.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
</dict>
</plist>
PLIST

plutil -lint "$APP/Contents/Info.plist" >/dev/null

echo "[5/6] Ad-hoc signing & verifying portable Release bundle..."
xattr -cr "$APP"
codesign --force --deep --sign - --identifier "${BUNDLE_ID}" "$APP"
codesign --verify --deep --strict "$APP"

echo "[6/6] Running bundled binary self-check & packaging..."
"$APP/Contents/MacOS/$EXEC_NAME" --unit-test

rm -rf "dist/$APP_NAME" "dist/$ZIP_NAME"
ditto --norsrc --noextattr "$APP" "dist/$APP_NAME"
ditto -c -k --keepParent --norsrc --noextattr "$APP" "dist/$ZIP_NAME"

echo "构建完成: dist/$APP_NAME ($ARCHS)"
echo "发行压缩包: dist/$ZIP_NAME"
shasum -a 256 "dist/$ZIP_NAME"

if [[ "$INSTALL" -eq 1 && "$CI_MODE" -eq 0 ]]; then
    DEST="$HOME/Applications/$APP_NAME"
    mkdir -p "$HOME/Applications"

    # Gracefully terminate any running old instance before replacing bundle
    if pgrep -x "$EXEC_NAME" >/dev/null 2>&1; then
        echo "正在优雅停止运行中的旧进程 ($EXEC_NAME)..."
        pkill -TERM -x "$EXEC_NAME" || true
        sleep 0.6
    fi

    # Backup existing installed .app before overwriting
    if [[ -d "$DEST" && "$NO_BACKUP" -eq 0 ]]; then
        mkdir -p "$BACKUP_DIR"
        STAMP="$(date +%Y%m%d-%H%M%S)"
        BACKUP_PATH="$BACKUP_DIR/${APP_NAME}.bak-${STAMP}-pre-quad-upgrade"
        echo "备份已有应用到: $BACKUP_PATH"
        ditto "$DEST" "$BACKUP_PATH"
    fi

    rm -rf "$DEST"
    ditto --norsrc --noextattr "$APP" "$DEST"

    SIGN_ID="$INSTALL_SIGN_IDENTITY"
    if [[ -z "$SIGN_ID" ]]; then
        SIGN_ID="$(security find-identity -v -p codesigning 2>/dev/null | sed -n 's/.*"\(Apple Development:[^"]*\)".*/\1/p' | head -n 1 || true)"
    fi

    if [[ -n "$SIGN_ID" && "$SIGN_ID" != "-" ]]; then
        echo "使用固定开发证书 + Hardened Runtime 签名本机副本: $SIGN_ID"
        codesign --force --deep --options runtime --sign "$SIGN_ID" --identifier "${BUNDLE_ID}" "$DEST"
        codesign --verify --deep --strict "$DEST"
    else
        echo "未检测到本机开发证书，本机副本保留 ad-hoc 签名"
    fi

    /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$DEST" >/dev/null 2>&1 || true
    touch "$DEST"
    echo "已安装到 $DEST"
fi
