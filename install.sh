#!/usr/bin/env bash
# ~/.claude/settings.json の statusline キーにclaude_usage.shを登録する

set -euo pipefail

# HOMEが空文字列だと ~/Applications 等のパスが崩れ、rm -rf が意図しない場所に触れうるため防御する
: "${HOME:?HOME environment variable is not set}"

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
SCRIPT_PATH="$SCRIPT_DIR/claude_usage.sh"
SETTINGS_FILE="$HOME/.claude/settings.json"
CLAUDE_DIR="$HOME/.claude"
LAUNCH_AGENTS_DIR="$HOME/Library/LaunchAgents"
APPLICATIONS_DIR="$HOME/Applications"

if [ ! -f "$SCRIPT_PATH" ]; then
    echo "エラー: $SCRIPT_PATH が見つかりません"
    exit 1
fi

mkdir -p "$CLAUDE_DIR" "$LAUNCH_AGENTS_DIR" "$APPLICATIONS_DIR"

if [ ! -f "$SETTINGS_FILE" ]; then
    printf '{}' > "$SETTINGS_FILE.tmp" && mv "$SETTINGS_FILE.tmp" "$SETTINGS_FILE"
fi

# ── Python3 を探す ──────────────────────────────────────────────────────────
# LaunchAgentのPATHは /usr/bin:/bin のみ。python3 を絶対パスで確定させる。
# 1) plist生成・ポーラー用（pty のみ必要。macOS標準 python3 で可）
PLIST_PYTHON=""
for candidate in /usr/local/bin/python3 /opt/homebrew/bin/python3 /usr/bin/python3; do
    if [ -x "$candidate" ] && "$candidate" -c "import pty" 2>/dev/null; then
        PLIST_PYTHON="$candidate"
        break
    fi
done
if [ -z "$PLIST_PYTHON" ]; then
    echo "エラー: python3 が見つかりません"
    exit 1
fi

# 2) メニューバーアプリ用（rumps が必要）
PYTHON_BIN=""
_which_python=$(command -v python3 2>/dev/null || true)
_python_candidates=(/usr/local/bin/python3 /opt/homebrew/bin/python3)
[ -n "$_which_python" ] && _python_candidates+=("$_which_python")
for candidate in "${_python_candidates[@]}"; do
    if [ -x "$candidate" ] && "$candidate" -c "import rumps" 2>/dev/null; then
        PYTHON_BIN="$candidate"
        break
    fi
done

# ── スクリプトを ~/.claude/ にコピー ─────────────────────────────────────────
# TCC制限：LaunchAgentはDesktop等へのアクセスが制限されるため ~/.claude/ を使う
POLLER_INSTALLED="$CLAUDE_DIR/rate_limit_poller.sh"
USAGE_INSTALLED="$CLAUDE_DIR/claude_usage.sh"
cp "$SCRIPT_DIR/rate_limit_poller.sh" "$POLLER_INSTALLED"
cp "$SCRIPT_DIR/claude_usage.sh" "$USAGE_INSTALLED"
chmod 755 "$POLLER_INSTALLED" "$USAGE_INSTALLED"

# 旧バージョンが ~/.claude/ に直接コピーしていたスクリプトを削除
# （menubar_app.py・menubar_launcher.py は .app バンドル内に移動したため）
rm -f "$CLAUDE_DIR/menubar_app.py" "$CLAUDE_DIR/menubar_launcher.py"

# コピーしたポーラーの PYTHON3_BIN を絶対パスに書き換える
# （LaunchAgent環境では PATH が短く python3 が見つからないため）
sed -i '' "s|PYTHON3_BIN=\"\${PYTHON3_BIN:-python3}\"|PYTHON3_BIN=\"${PLIST_PYTHON}\"|" "$POLLER_INSTALLED"
echo "スクリプトを $CLAUDE_DIR にコピーしました（python3: $PLIST_PYTHON）"

# ── settings.json に statusLine を登録 ────────────────────────────────────
# statusLine command は ~/.claude/ のコピーを参照（TCC制限でDesktopが不可のため）
"$PLIST_PYTHON" - "$SETTINGS_FILE" "$USAGE_INSTALLED" <<'PYEOF'
import json, sys, os, pathlib

settings_path = sys.argv[1]
script_path = sys.argv[2]

with open(settings_path) as f:
    settings = json.load(f)

settings["statusLine"] = {"type": "command", "command": script_path, "refreshInterval": 30}

tmp = pathlib.Path(settings_path).with_suffix(".tmp")
with open(tmp, "w") as f:
    json.dump(settings, f, indent=2, ensure_ascii=False)
    f.write("\n")
os.replace(tmp, settings_path)

print(f"登録完了: {settings_path} に statusLine = {script_path} を設定しました")
PYEOF

# ── .app バンドル生成（メニューバーアプリ・起動係アプリ共通） ──────────────────
# py2app は Python 3.14 と非互換（modulegraph依存、ronaldoussoren/py2app#557）のため、
# 手動で LSUIElement=true の軽量 .app バンドルを組み立てる。
build_app_bundle() {
    local app_name="$1"       # 例: ClaudeUsage
    local bundle_id="$2"      # 例: com.claude-usage.menubar2
    local src_script="$3"     # 例: $SCRIPT_DIR/menubar_app.py
    local bundle_path="$APPLICATIONS_DIR/${app_name}.app"
    local script_basename
    script_basename="$(basename "$src_script")"

    rm -rf "$bundle_path"
    mkdir -p "$bundle_path/Contents/MacOS" "$bundle_path/Contents/Resources"

    cp "$src_script" "$bundle_path/Contents/Resources/$script_basename"

    cat > "$bundle_path/Contents/MacOS/$app_name" <<WRAPPER_EOF
#!/bin/bash
# ${app_name}.app wrapper — install.sh が自動生成。手で編集せず install.sh を再実行すること。
# exec で置き換えるため、LaunchAgent からの SIGTERM はこの python プロセスに直接届く。
exec -a "$app_name" "$PYTHON_BIN" "$bundle_path/Contents/Resources/$script_basename"
WRAPPER_EOF
    chmod +x "$bundle_path/Contents/MacOS/$app_name"

    "$PLIST_PYTHON" - "$bundle_path/Contents/Info.plist" "$app_name" "$bundle_id" <<'PYEOF'
import sys, plistlib, pathlib
plist_path, app_name, bundle_id = sys.argv[1], sys.argv[2], sys.argv[3]
data = {
    "CFBundleExecutable": app_name,
    "CFBundleIdentifier": bundle_id,
    "CFBundleName": app_name,
    "CFBundleDisplayName": app_name,
    "CFBundlePackageType": "APPL",
    "CFBundleShortVersionString": "1.0",
    "CFBundleVersion": "1",
    "LSUIElement": True,
    "NSHighResolutionCapable": True,
}
pathlib.Path(plist_path).write_bytes(plistlib.dumps(data))
PYEOF

    echo "$bundle_path"
}

# ── メニューバーアプリ・起動係アプリ ────────────────────────────────────────
if [ -n "$PYTHON_BIN" ]; then
    MENUBAR_APP_PATH=$(build_app_bundle "ClaudeUsage" "com.claude-usage.menubar2" "$SCRIPT_DIR/menubar_app.py")
    LAUNCHER_APP_PATH=$(build_app_bundle "ClaudeUsageLauncher" "com.claude-usage.launcher2" "$SCRIPT_DIR/menubar_launcher.py")
    echo ".appバンドル生成完了: $MENUBAR_APP_PATH / $LAUNCHER_APP_PATH"

    PLIST_PATH="$LAUNCH_AGENTS_DIR/com.claude-usage.menubar2.plist"
    "$PLIST_PYTHON" - "$PLIST_PATH" "$MENUBAR_APP_PATH/Contents/MacOS/ClaudeUsage" "$HOME" <<'PYEOF'
import sys, plistlib, pathlib
plist_path, exe_path, home = sys.argv[1], sys.argv[2], sys.argv[3]
data = {
    "Label": "com.claude-usage.menubar2",
    "ProgramArguments": [exe_path],
    "RunAtLoad": False,
    "StandardOutPath": f"{home}/.claude/menubar_app.log",
    "StandardErrorPath": f"{home}/.claude/menubar_app.log",
}
pathlib.Path(plist_path).write_bytes(plistlib.dumps(data))
PYEOF
    launchctl bootout "gui/$(id -u)" "$PLIST_PATH" 2>/dev/null || true
    launchctl bootstrap "gui/$(id -u)" "$PLIST_PATH"
    echo "メニューバーアプリ登録完了: 「起動」ボタンから手動起動します（$MENUBAR_APP_PATH）"

    # ── 起動係アプリ（常駐の「▶」ボタン）LaunchAgent ──────────────────────
    # KeepAlive.SuccessfulExit=False: launcherは常駐が目的のため、SIGTERM等での
    # 終了後もlaunchdに再起動させる（exit code 0の終了時のみ再起動しない）
    LAUNCHER_PLIST_PATH="$LAUNCH_AGENTS_DIR/com.claude-usage.launcher2.plist"
    "$PLIST_PYTHON" - "$LAUNCHER_PLIST_PATH" "$LAUNCHER_APP_PATH/Contents/MacOS/ClaudeUsageLauncher" "$HOME" <<'PYEOF'
import sys, plistlib, pathlib
plist_path, exe_path, home = sys.argv[1], sys.argv[2], sys.argv[3]
data = {
    "Label": "com.claude-usage.launcher2",
    "ProgramArguments": [exe_path],
    "RunAtLoad": True,
    "KeepAlive": {"SuccessfulExit": False},
    "StandardOutPath": f"{home}/.claude/menubar_launcher.log",
    "StandardErrorPath": f"{home}/.claude/menubar_launcher.log",
}
pathlib.Path(plist_path).write_bytes(plistlib.dumps(data))
PYEOF
    launchctl bootout "gui/$(id -u)" "$LAUNCHER_PLIST_PATH" 2>/dev/null || true
    launchctl bootstrap "gui/$(id -u)" "$LAUNCHER_PLIST_PATH"
    echo "起動係アプリ登録完了: ログイン時に「▶」ボタンが常駐します（$LAUNCHER_APP_PATH）"
else
    echo "警告: rumps がインストールされた python3 が見つからないためメニューバーアプリをスキップしました"
fi

# 古いログイン項目・LaunchAgent があれば削除
osascript -e 'tell application "System Events" to delete (every login item whose name is "ClaudeUsageCLI")' 2>/dev/null || true
OLD_CLI_PLIST="$LAUNCH_AGENTS_DIR/com.claude-usage.cli-terminal.plist"
launchctl bootout "gui/$(id -u)" "$OLD_CLI_PLIST" 2>/dev/null || true
rm -f "$OLD_CLI_PLIST"

# "2"サフィックスなしの旧メニューバーLaunchAgentが残っていれば削除
OLD_MENUBAR_PLIST="$LAUNCH_AGENTS_DIR/com.claude-usage.menubar.plist"
launchctl bootout "gui/$(id -u)" "$OLD_MENUBAR_PLIST" 2>/dev/null || true
rm -f "$OLD_MENUBAR_PLIST"

# ── startup-poll LaunchAgent（ログイン時1回・FORCE_POLL=1）─────────────────
STARTUP_PLIST="$LAUNCH_AGENTS_DIR/com.claude-usage.startup-poll.plist"
"$PLIST_PYTHON" - "$STARTUP_PLIST" "$POLLER_INSTALLED" "$HOME" <<'PYEOF'
import sys, plistlib, pathlib
plist_path, poller_script, home = sys.argv[1], sys.argv[2], sys.argv[3]
data = {
    "Label": "com.claude-usage.startup-poll",
    "ProgramArguments": ["/bin/bash", poller_script],
    "EnvironmentVariables": {"FORCE_POLL": "1"},
    "RunAtLoad": True,
    "ThrottleInterval": 60,
    "StandardOutPath": f"{home}/.claude/startup_poll.log",
    "StandardErrorPath": f"{home}/.claude/startup_poll.log",
}
pathlib.Path(plist_path).write_bytes(plistlib.dumps(data))
PYEOF
launchctl bootout "gui/$(id -u)" "$STARTUP_PLIST" 2>/dev/null || true
launchctl bootstrap "gui/$(id -u)" "$STARTUP_PLIST"
echo "ログイン時初回ポール登録完了: バックグラウンドで自動更新します（Terminal不要）"

# ── rate-limit-poller LaunchAgent（15分ごと）─────────────────────────────
POLLER_PLIST="$LAUNCH_AGENTS_DIR/com.claude-usage.rate-limit-poller.plist"
"$PLIST_PYTHON" - "$POLLER_PLIST" "$POLLER_INSTALLED" "$HOME" <<'PYEOF'
import sys, plistlib, pathlib
plist_path, poller_script, home = sys.argv[1], sys.argv[2], sys.argv[3]
data = {
    "Label": "com.claude-usage.rate-limit-poller",
    "ProgramArguments": ["/bin/bash", poller_script],
    "StartInterval": 900,
    "WatchPaths": [f"{home}/Library/Application Support/Claude/buddy-tokens.json"],
    "ThrottleInterval": 60,
    "StandardOutPath": f"{home}/.claude/rate_limit_poller.log",
    "StandardErrorPath": f"{home}/.claude/rate_limit_poller.log",
}
pathlib.Path(plist_path).write_bytes(plistlib.dumps(data))
PYEOF
launchctl bootout "gui/$(id -u)" "$POLLER_PLIST" 2>/dev/null || true
launchctl bootstrap "gui/$(id -u)" "$POLLER_PLIST"
echo "レート制限ポーリング登録完了: 15分ごとにバックグラウンドで更新します"
