#!/usr/bin/env bash
# install.sh が旧バージョン（生Pythonスクリプト起動・旧Label名）からの
# アップグレード時に旧資産を確実に片付け、かつ2回連続実行しても壊れない
# （冪等性がある）ことを検証する。
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT_DIR="$(dirname "$SCRIPT_DIR")"
INSTALL_SCRIPT="$ROOT_DIR/install.sh"

if ! command -v python3 &>/dev/null; then
    echo "SKIP: python3 not found"
    exit 0
fi

if ! python3 -c "import rumps" 2>/dev/null; then
    echo "SKIP: rumps not installed (.appバンドル生成テストはrumps必須)"
    exit 0
fi

TMP_DIR=$(mktemp -d)
TMP_CLAUDE_HOME="$TMP_DIR/.claude"
TMP_LAUNCH_AGENTS="$TMP_DIR/Library/LaunchAgents"
TMP_BIN="$TMP_DIR/bin"
mkdir -p "$TMP_CLAUDE_HOME" "$TMP_LAUNCH_AGENTS" "$TMP_BIN"
echo "{}" > "$TMP_CLAUDE_HOME/settings.json"

cleanup() { rm -rf "$TMP_DIR"; }
trap cleanup EXIT

PASS=0
FAIL=0

for cmd in launchctl osascript; do
    printf '#!/bin/bash\nexit 0\n' > "$TMP_BIN/$cmd"
    chmod +x "$TMP_BIN/$cmd"
done

run_install() {
    HOME="$TMP_DIR" PATH="$TMP_BIN:$PATH" bash "$INSTALL_SCRIPT" > "$TMP_DIR/install_run.log" 2>&1
}

# ── 事前準備：旧バージョンの残骸を配置 ──
echo "dummy old menubar app" > "$TMP_CLAUDE_HOME/menubar_app.py"
echo "dummy old launcher app" > "$TMP_CLAUDE_HOME/menubar_launcher.py"
cat > "$TMP_LAUNCH_AGENTS/com.claude-usage.menubar.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict><key>Label</key><string>com.claude-usage.menubar</string></dict></plist>
EOF

# ── 1回目実行 ──
run_install

# テストA: 旧 ~/.claude/menubar_app.py・menubar_launcher.py が削除されている
if [ ! -f "$TMP_CLAUDE_HOME/menubar_app.py" ] && [ ! -f "$TMP_CLAUDE_HOME/menubar_launcher.py" ]; then
    echo "PASS: 旧~/.claude/menubar_app.py・menubar_launcher.pyが削除された"
    PASS=$((PASS + 1))
else
    echo "FAIL: 旧~/.claude/menubar_app.py・menubar_launcher.pyが残存している"
    FAIL=$((FAIL + 1))
fi

# テストB: 旧Label名plist（com.claude-usage.menubar.plist、"2"サフィックスなし）が削除されている
if [ ! -f "$TMP_LAUNCH_AGENTS/com.claude-usage.menubar.plist" ]; then
    echo "PASS: 旧Label名plist(menubar.plist)が削除された"
    PASS=$((PASS + 1))
else
    echo "FAIL: 旧Label名plist(menubar.plist)が残存している"
    FAIL=$((FAIL + 1))
fi

# ── 2回目実行（冪等性確認） ──
if run_install; then
    echo "PASS: install.shを2回連続実行してもエラーにならない（冪等性）"
    PASS=$((PASS + 1))
else
    echo "FAIL: install.shの2回目実行がエラー終了"
    cat "$TMP_DIR/install_run.log"
    FAIL=$((FAIL + 1))
fi

MENUBAR_APP="$TMP_DIR/Applications/ClaudeUsage.app"
LAUNCHER_APP="$TMP_DIR/Applications/ClaudeUsageLauncher.app"
if [ -f "$MENUBAR_APP/Contents/Info.plist" ] && [ -f "$LAUNCHER_APP/Contents/Info.plist" ]; then
    echo "PASS: 2回目実行後も.appバンドルが正しく存在する"
    PASS=$((PASS + 1))
else
    echo "FAIL: 2回目実行後に.appバンドルが壊れている"
    FAIL=$((FAIL + 1))
fi

# テストC: .app バンドル内のスクリプトがオリジナルと一致する（コピー破損チェック）
if diff -q "$ROOT_DIR/menubar_app.py" "$MENUBAR_APP/Contents/Resources/menubar_app.py" > /dev/null 2>&1; then
    echo "PASS: .appバンドル内menubar_app.pyがオリジナルと一致"
    PASS=$((PASS + 1))
else
    echo "FAIL: .appバンドル内menubar_app.pyがオリジナルと不一致"
    FAIL=$((FAIL + 1))
fi

echo ""
echo "Results: ${PASS} passed, ${FAIL} failed"
[ "$FAIL" -eq 0 ]
