"""
NotificationService — dispatches OS-level notifications via `plyer`,
which is cross-platform (Windows toast, macOS Notification Center, Linux
notify-send) - matching the cross-platform decision from the architecture
doc.

WHY every call is wrapped in try/except instead of letting failures
propagate:
Notification delivery depends on the OS having a working notification
daemon (e.g. some minimal Linux setups, CI environments, or sandboxes
don't have one). A missing notification backend is not a reason the whole
app should crash - worst case, the user doesn't see a popup, but the
reminder is still recorded and visible inside the app itself. We log to
stderr so the failure is still visible during development.
"""

import sys

import config


class NotificationService:
    def notify(self, title: str, message: str) -> None:
        try:
            from plyer import notification

            notification.notify(title=title, message=message, app_name=config.APP_NAME, timeout=10)
        except Exception as exc:  # noqa: BLE001 - deliberately broad, see docstring
            print(f"[NotificationService] Could not show notification: {exc}", file=sys.stderr)

