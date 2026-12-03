#!/bin/bash
#
# install-into-app.sh —— 把 embed-kit 装进宿主 App bundle
#
# 用法：
#     ./install-into-app.sh <embed-kit 目录> <宿主 .app 路径> [ldid 路径]
#
# 例：
#     ./install-into-app.sh build/embed/embed-kit /tmp/MyApp.app
#
# 它做四件事（顺序很重要，不能颠倒）：
#   1. 拷 Frameworks/ 和 PlugIns/ 进 App bundle
#   2. 把 appex 的 CFBundleIdentifier 改成 <宿主 bundle id>.Helper
#      —— iOS 要求 app extension 的 id 必须是宿主 id 的子域，否则拒绝启动
#   3. 恢复所有可执行文件的 755
#      —— 打包环节（artifact/zip）经常把权限位丢掉
#   4. 逐个 ldid 伪签
#      —— 必须在改完 Info.plist 之后签，否则签名立即失效
#
# 设备上还需要一步（本脚本不做，因为要在设备上跑）：
#     pluginkit -a "/path/to/YourApp.app/PlugIns/Reynard Helper.appex"
#
# 详细说明见 docs/EMBEDDING.md
#

set -euo pipefail

KIT="${1:-}"
APP="${2:-}"
LDID="${3:-ldid}"

if [ -z "$KIT" ] || [ -z "$APP" ]; then
    echo "用法: $0 <embed-kit 目录> <宿主 .app 路径> [ldid 路径]" >&2
    exit 2
fi

if [ ! -d "$KIT/Frameworks" ]; then
    echo "✗ $KIT/Frameworks 不存在 —— 这不是一个 embed-kit 目录" >&2
    exit 1
fi
if [ ! -d "$APP" ]; then
    echo "✗ $APP 不存在" >&2
    exit 1
fi

HOST_ID=$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$APP/Info.plist" 2>/dev/null || true)
if [ -z "$HOST_ID" ]; then
    echo "✗ 读不出宿主的 CFBundleIdentifier: $APP/Info.plist" >&2
    exit 1
fi
echo "宿主 bundle id: $HOST_ID"

# ── 1. 拷贝 ────────────────────────────────────────────────────────────
echo "→ 拷贝 Frameworks / PlugIns"
mkdir -p "$APP/Frameworks" "$APP/PlugIns"
cp -R "$KIT/Frameworks/." "$APP/Frameworks/"
cp -R "$KIT/PlugIns/."    "$APP/PlugIns/"

APPEX_DIR="$APP/PlugIns/Reynard Helper.appex"
if [ ! -d "$APPEX_DIR" ]; then
    echo "✗ 拷贝后找不到 $APPEX_DIR" >&2
    exit 1
fi

# ── 2. 改 appex 的 bundle id ───────────────────────────────────────────
# 必须在签名之前：改 Info.plist 会让已有签名失效。
NEW_ID="$HOST_ID.Helper"
OLD_ID=$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$APPEX_DIR/Info.plist" 2>/dev/null || true)
if [ "$OLD_ID" != "$NEW_ID" ]; then
    /usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $NEW_ID" "$APPEX_DIR/Info.plist"
    echo "→ appex bundle id: $OLD_ID → $NEW_ID"
else
    echo "→ appex bundle id 已是 $NEW_ID"
fi

# ── 3. 恢复可执行位 ────────────────────────────────────────────────────
# 用 -print0 / read -d ''：appex 的可执行文件叫 "Reynard Helper"（带空格），
# 用 `for f in $(find ...)` 会被 shell 拆词，导致 chmod/ldid 静默失败。
echo "→ 恢复可执行位"
COUNT=0
while IFS= read -r -d '' f; do
    case "$f" in
        *.dylib|*/XUL|*/GeckoView|*/GeckoShell|*"Reynard Helper")
            chmod 755 "$f"
            COUNT=$((COUNT + 1))
            ;;
    esac
done < <(find "$APP/Frameworks" "$APP/PlugIns" -type f -print0)
echo "  $COUNT 个文件"

# ── 4. 签名 ────────────────────────────────────────────────────────────
ENT="$APP/entitlements.plist"
if [ ! -f "$ENT" ]; then
    echo "⚠ 宿主没有 entitlements.plist，用 ldid 默认签名（可能不够）"
    ENT=""
fi

if ! command -v "$LDID" >/dev/null 2>&1; then
    echo "⚠ 找不到 $LDID —— 跳过签名（设备上 postinst 还能补签）"
else
    echo "→ ldid 伪签"
    SIGNED=0
    FAILED=0
    while IFS= read -r -d '' f; do
        case "$f" in
            *.dylib|*/XUL|*/GeckoView|*/GeckoShell|*"Reynard Helper")
                if [ -n "$ENT" ]; then
                    if "$LDID" -S"$ENT" "$f" 2>/dev/null; then
                        SIGNED=$((SIGNED + 1))
                    else
                        FAILED=$((FAILED + 1))
                        echo "  ✗ 签名失败: $f"
                    fi
                else
                    if "$LDID" -S "$f" 2>/dev/null; then
                        SIGNED=$((SIGNED + 1))
                    else
                        FAILED=$((FAILED + 1))
                        echo "  ✗ 签名失败: $f"
                    fi
                fi
                ;;
        esac
    done < <(find "$APP/Frameworks" "$APP/PlugIns" -type f -print0)
    echo "  $SIGNED 个成功，$FAILED 个失败"
    [ "$FAILED" != "0" ] && exit 1
fi

# ── 5. 自检 ────────────────────────────────────────────────────────────
echo "→ 自检"
OK=1

APPEX_BIN="$APPEX_DIR/Reynard Helper"
if [ -x "$APPEX_BIN" ]; then
    echo "  ✓ appex 可执行"
else
    echo "  ✗ appex 不可执行"
    OK=0
fi

# CSMAGIC_EMBEDDED_SIGNATURE = 0xfade0cc0
if grep -qa $'\xfa\xde\x0c\xc0' "$APPEX_BIN" 2>/dev/null; then
    echo "  ✓ appex 有签名"
else
    echo "  ✗ appex 没有签名 —— iOS 会拒绝启动扩展（白屏）"
    OK=0
fi

GOT_ID=$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$APPEX_DIR/Info.plist" 2>/dev/null || true)
case "$GOT_ID" in
    "$HOST_ID".*)
        echo "  ✓ appex bundle id 前缀正确 ($GOT_ID)"
        ;;
    *)
        echo "  ✗ appex bundle id 前缀不对 ($GOT_ID 不是 $HOST_ID 的子域)"
        OK=0
        ;;
esac

if [ "$OK" != "1" ]; then
    echo ""
    echo "✗ 自检未通过 —— 装到设备上会白屏。见 docs/EMBEDDING.md 第 2 节。" >&2
    exit 1
fi

echo ""
echo "✓ 完成"
echo ""
echo "设备上还需要注册扩展（否则渲染进程起不来）："
echo "    pluginkit -a \"$APPEX_DIR\""
