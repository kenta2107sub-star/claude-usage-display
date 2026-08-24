#!/usr/bin/env python3
"""Persistent menubar launcher for the Claude Code usage app.

Runs at login (RunAtLoad) and shows a small "▶" button. The main
usage app (com.claude-usage.menubar) no longer auto-starts on login;
clicking "起動" here kicks its LaunchAgent job to start it on demand.

While the main app is running, this button hides itself (NSStatusItem
visibility) so only one menubar icon shows at a time; it reappears
once the main app quits.
"""

import os
import subprocess

import rumps

MENUBAR_TARGET = f"gui/{os.getuid()}/com.claude-usage.menubar2"
POLL_INTERVAL = 2  # seconds


def main_app_running():
    try:
        out = subprocess.run(
            ["/bin/launchctl", "print", MENUBAR_TARGET],
            capture_output=True, text=True, timeout=3,
        )
        return "state = running" in out.stdout
    except Exception:
        return False


def _handle_sigterm(signum):
    rumps.quit_application()


class LauncherApp(rumps.App):
    def __init__(self):
        super().__init__("▶", quit_button=None)
        self.menu = [
            rumps.MenuItem("起動", callback=self.launch),
        ]
        self._visible = None

    def launch(self, _):
        subprocess.run(["/bin/launchctl", "kickstart", "-k", MENUBAR_TARGET], check=False)

    def _sync_visibility(self):
        should_show = not main_app_running()
        if should_show != self._visible:
            self._nsapp.nsstatusitem.setVisible_(should_show)
            self._visible = should_show

    @rumps.timer(POLL_INTERVAL)
    def poll(self, _):
        self._sync_visibility()


if __name__ == "__main__":
    import signal

    from AppKit import NSApplication, NSApplicationActivationPolicyAccessory
    from PyObjCTools import MachSignals

    NSApplication.sharedApplication().setActivationPolicy_(
        NSApplicationActivationPolicyAccessory
    )
    MachSignals.signal(signal.SIGTERM, _handle_sigterm)

    LauncherApp().run()
