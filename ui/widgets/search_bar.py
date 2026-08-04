"""
SearchBarWidget — a single line edit that emits live search-as-you-type
events. Deliberately dumb: it doesn't know about FTS5 or NoteManager, it
just tells MainWindow "the text is now X" on every keystroke.
"""

from PySide6.QtCore import Signal
from PySide6.QtWidgets import QLineEdit


class SearchBarWidget(QLineEdit):
    search_changed = Signal(str)

    def __init__(self):
        super().__init__()
        self.setPlaceholderText("Search notes...")
        self.textChanged.connect(self.search_changed.emit)

