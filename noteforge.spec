# -*- mode: python ; coding: utf-8 -*-
"""
PyInstaller spec file for NoteForge.

WHY a .spec file instead of just running `pyinstaller main.py` directly:
The bare command works for simple scripts, but NoteForge needs two things
PyInstaller can't infer on its own:
  1. Data files - the .qss theme stylesheets AND db/schema.sql are loaded
     at runtime via file paths relative to the source tree (e.g.
     `Path(__file__).parent / "themes" / f"{name}.qss"`), but PyInstaller
     only bundles Python code by default. Without explicitly listing them
     in `datas`, the built .exe would crash the instant someone tried to
     change themes, or (worse) on the very first launch when the database
     tries to read schema.sql to set itself up - a FileNotFoundError deep
     inside a bundled app, which is a miserable thing to debug from a
     shipped binary.
  2. Hidden imports - `plyer` picks its OS-specific notification backend
     with a dynamic import at CALL time (inside notify()), not at
     `import plyer` time. PyInstaller's static analysis walks import
     statements to decide what to bundle, so it never sees that dynamic
     import coming and would silently leave the backend out - notifications
     would just fail at runtime with no bundled error message pointing at
     why.

WHY the hidden-import list branches on sys.platform:
This spec is meant to be run ON each target OS to produce that OS's
build (PyInstaller doesn't cross-compile - a Windows .exe can only be
built by running PyInstaller on Windows). Forcing in the Windows-only
notification backend while building on Linux would just fail outright at
build time, since that module isn't installed there.
"""

import sys

block_cipher = None

if sys.platform == "win32":
    plyer_hidden_imports = ["plyer.platforms.win.notification"]
elif sys.platform == "darwin":
    plyer_hidden_imports = ["plyer.platforms.macosx.notification"]
else:
    plyer_hidden_imports = ["plyer.platforms.linux.notification"]

a = Analysis(
    ["main.py"],
    pathex=[],
    binaries=[],
    datas=[
        ("ui/themes/dark.qss", "ui/themes"),
        ("ui/themes/light.qss", "ui/themes"),
        ("db/schema.sql", "db"),
    ],
    hiddenimports=plyer_hidden_imports,
    hookspath=[],
    hooksconfig={},
    runtime_hooks=[],
    excludes=[],
    win_no_prefer_redirects=False,
    win_private_assemblies=False,
    cipher=block_cipher,
    noarchive=False,
)

pyz = PYZ(a.pure, a.zipped_data, cipher=block_cipher)

exe = EXE(
    pyz,
    a.scripts,
    a.binaries,
    a.zipfiles,
    a.datas,
    [],
    name="NoteForge",
    debug=False,
    bootloader_ignore_signals=False,
    strip=False,
    upx=True,
    upx_exclude=[],
    runtime_tmpdir=None,
    console=False,  # no terminal window behind the GUI on Windows/macOS
    disable_windowed_traceback=False,
    argv_emulation=False,
    target_arch=None,
    codesign_identity=None,
    entitlements_file=None,
    icon=None,  # add a path to a .ico (Windows) / .icns (macOS) here later
)

