#!/usr/bin/env bash
# menubar_app.py / menubar_launcher.py が SIGTERM を rumps の正常終了パス
# （MachSignals経由のquit_application）で処理し、確実に終了するかを検証する。
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT_DIR="$(dirname "$SCRIPT_DIR")"

if ! command -v python3 &>/dev/null; then
    echo "SKIP: python3 not found"
    exit 0
fi

if ! python3 -c "import rumps" 2>/dev/null; then
    echo "SKIP: rumps not installed"
    exit 0
fi

PASS=0
FAIL=0

test_sigterm_exit() {
    local script="$1" label="$2" timeout_sec="$3"
    local out_log
    out_log=$(mktemp)

    python3 "$ROOT_DIR/$script" > "$out_log" 2>&1 &
    local pid=$!
    sleep 1.5   # NSApplication起動を待つ
    if ! kill -0 "$pid" 2>/dev/null; then
        echo "FAIL: $label — プロセスが起動前に終了していた（ログ参照）"
        cat "$out_log"
        FAIL=$((FAIL + 1))
        rm -f "$out_log"
        return
    fi

    kill -TERM "$pid"
    local waited=0
    while kill -0 "$pid" 2>/dev/null; do
        sleep 0.2
        waited=$((waited + 1))
        if [ "$waited" -gt $((timeout_sec * 5)) ]; then
            echo "FAIL: $label — SIGTERM後${timeout_sec}秒以内に終了しなかった"
            kill -9 "$pid" 2>/dev/null
            FAIL=$((FAIL + 1))
            rm -f "$out_log"
            return
        fi
    done
    echo "PASS: $label — SIGTERM後 $((waited / 5))秒程度で正常終了"
    PASS=$((PASS + 1))
    rm -f "$out_log"
}

test_sigterm_exit "menubar_app.py" "menubar_app.py SIGTERM終了" 5
test_sigterm_exit "menubar_launcher.py" "menubar_launcher.py SIGTERM終了" 5

echo ""
echo "Results: ${PASS} passed, ${FAIL} failed"
[ "$FAIL" -eq 0 ]
