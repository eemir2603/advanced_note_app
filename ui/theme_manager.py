"""
theme_manager — loads a .qss file and applies it to the whole QApplication.

WHY this lives in ui/ (not services/ or utils/):
Stylesheets are a pure Qt/UI concern - core/ and services/ never need to
know a "theme" exists. Keeping this in ui/ matches the architecture rule
that only ui/ is allowed to import PySide6 widgets/rendering concerns
freely.

WHY apply_theme takes the QApplication instance rather than being a method
on MainWindow:
QSS applied via QApplication.setStyleSheet() cascades to every widget in
the whole app, not just one window - dialogs (ReminderDialog, QMessageBox)
pick up the theme too. If theming were scoped to MainWindow only, dialogs
would stay unstyled and look inconsistent.
"""

from pathlib import Path

from PySide6.QtWidgets import QApplication

THEMES_DIR = Path(__file__).parent / "themes"
AVAILABLE_THEMES = ("dark", "light")
DEFAULT_THEME = "dark"


def apply_theme(app: QApplication, theme_name: str) -> None:
    if theme_name not in AVAILABLE_THEMES:
        theme_name = DEFAULT_THEME

    qss_path = THEMES_DIR / f"{theme_name}.qss"
    app.setStyleSheet(qss_path.read_text())

