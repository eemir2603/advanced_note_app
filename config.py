"""
App-wide configuration: paths, constants.

WHY this file exists on its own:
Every other module (database, logger, autosave) needs to know "where do I
save things?" instead of each one guessing a path independently, everyone
imports from here. Change the app's data location once, in one place.

WHY we don't hardcode paths like "C:/Users/.../AppData":
We promised cross-platform support (Windows/macOS/Linux). Each OS has a
different "correct" place for app data:
  - Windows:  C:\\Users\\<you>\\AppData\\Local\\NoteForge
  - macOS:    ~/Library/Application Support/NoteForge
  - Linux:    ~/.local/share/NoteForge
`pathlib.Path.home()` + a small OS check gets us 90% there without adding
a dependency yet. If this grows messy later, we can swap in the
`platformdirs` library without touching any other file - that's the whole
point of centralizing it here.
"""

from pathlib import Path
import sys

APP_NAME = "NoteForge"


def _resolve_data_dir() -> Path:
    home = Path.home()
    if sys.platform == "win32":
        base = Path.home() / "AppData" / "Local"
    elif sys.platform == "darwin":
        base = home / "Library" / "Application Support"
    else:  # linux and other unix-likes
        base = home / ".local" / "share"
    return base / APP_NAME


DATA_DIR = _resolve_data_dir()
DATABASE_PATH = DATA_DIR / "noteforge.db"
LOG_PATH = DATA_DIR / "noteforge.log"

# Created lazily by main.py on first run - config.py only computes paths,
# it never touches the filesystem itself. Keeps this module side-effect-free
# and easy to import from tests.
