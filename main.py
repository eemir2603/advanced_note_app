"""
Application entrypoint.

WHY main.py stays this thin:
This file's only job is to (1) make sure the data directory exists,
(2) start the Qt event loop, (3) show the main window. It should NEVER
contain business logic - if you find yourself writing "if note.is_pinned"
here, that logic belongs in core/note_manager.py instead.

Right now (Step 1) this just proves the skeleton works: an empty window
opens. No database, no note logic yet - that's Step 2.
"""

import sys

from PySide6.QtWidgets import QApplication, QMainWindow

import config


class MainWindow(QMainWindow):
    def __init__(self):
        super().__init__()
        self.setWindowTitle(f"{config.APP_NAME} — v0.1 (skeleton)")
        self.resize(1000, 650)


def ensure_data_dir_exists() -> None:
    """Create the app's data folder on first run. Lives here (not in
    config.py) because config.py should only compute paths, never perform
    filesystem side effects - that keeps it safe to import from tests."""
    config.DATA_DIR.mkdir(parents=True, exist_ok=True)


def main() -> None:
    ensure_data_dir_exists()

    app = QApplication(sys.argv)
    window = MainWindow()
    window.show()
    sys.exit(app.exec())


if __name__ == "__main__":
    main()
