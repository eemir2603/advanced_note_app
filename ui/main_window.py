"""
MainWindow — assembles the UI and wires it to NoteManager.

WHY NoteManager is passed IN (dependency injection) instead of MainWindow
creating its own Database/NoteRepository/NoteManager internally:
If MainWindow constructed its own database connection, we could never test
it with a fake/in-memory one, and main.py would have two different places
deciding "where is the database" (config.py AND main_window.py). By
injecting note_manager through the constructor, main.py stays the single
place that wires the whole dependency chain together, and MainWindow just
consumes whatever NoteManager it's given - real or fake.

WHY every button/click handler is so small and just calls self._note_manager:
MainWindow's job is coordination, not business logic. If you find validation
logic creeping into a handler here, it belongs in NoteManager instead.
"""

from PySide6.QtWidgets import (
    QHBoxLayout,
    QMainWindow,
    QMessageBox,
    QPushButton,
    QVBoxLayout,
    QWidget,
)

import config
from core.models import Note
from core.note_manager import NoteManager
from ui.widgets.note_editor import NoteEditorWidget
from ui.widgets.note_list import NoteListWidget


class MainWindow(QMainWindow):
    def __init__(self, note_manager: NoteManager):
        super().__init__()
        self._note_manager = note_manager
        self._selected_note_id: int | None = None

        self.setWindowTitle(f"{config.APP_NAME}")
        self.resize(1000, 650)

        self._build_ui()
        self._connect_signals()
        self._reload_notes()

    def _build_ui(self) -> None:
        self.note_list = NoteListWidget()
        self.note_editor = NoteEditorWidget()

        self.new_button = QPushButton("+ New Note")
        self.delete_button = QPushButton("Delete Note")
        self.delete_button.setEnabled(False)

        sidebar_layout = QVBoxLayout()
        sidebar_layout.addWidget(self.new_button)
        sidebar_layout.addWidget(self.note_list)
        sidebar_layout.addWidget(self.delete_button)

        sidebar = QWidget()
        sidebar.setLayout(sidebar_layout)
        sidebar.setFixedWidth(280)

        central_layout = QHBoxLayout()
        central_layout.addWidget(sidebar)
        central_layout.addWidget(self.note_editor, stretch=1)

        central = QWidget()
        central.setLayout(central_layout)
        self.setCentralWidget(central)

    def _connect_signals(self) -> None:
        self.new_button.clicked.connect(self._on_new_note_clicked)
        self.delete_button.clicked.connect(self._on_delete_clicked)
        self.note_list.note_selected.connect(self._on_note_selected)
        self.note_editor.title_changed.connect(self._on_title_changed)
        self.note_editor.content_changed.connect(self._on_content_changed)

    # --- event handlers -------------------------------------------------

    def _on_new_note_clicked(self) -> None:
        note = self._note_manager.create_note(title="Untitled note")
        self._reload_notes()
        self._select_note(note)

    def _on_delete_clicked(self) -> None:
        if self._selected_note_id is None:
            return
        self._note_manager.delete_note(self._selected_note_id)
        self._selected_note_id = None
        self.note_editor.clear()
        self.delete_button.setEnabled(False)
        self._reload_notes()

    def _on_note_selected(self, note: Note) -> None:
        self._select_note(note)

    def _on_title_changed(self, new_title: str) -> None:
        if self._selected_note_id is None:
            return
        try:
            self._note_manager.update_note_content(self._selected_note_id, title=new_title)
            # Refresh the list so the sidebar reflects the new title live,
            # without losing the current selection or editor focus.
            self._reload_notes(keep_selection=True)
        except ValueError:
            # Empty title while typing is expected mid-edit (user is about
            # to type more) - we simply don't persist it until it's valid
            # again. No need to interrupt the user with a popup for this.
            pass

    def _on_content_changed(self, new_content: str) -> None:
        if self._selected_note_id is None:
            return
        self._note_manager.update_note_content(self._selected_note_id, content=new_content)

    # --- helpers ----------------------------------------------------------

    def _select_note(self, note: Note) -> None:
        self._selected_note_id = note.id
        self.note_editor.load_note(note)
        self.delete_button.setEnabled(True)

    def _reload_notes(self, keep_selection: bool = False) -> None:
        notes = self._note_manager.list_notes()
        self.note_list.refresh(notes)
        if not keep_selection:
            self._selected_note_id = None
            self.note_editor.clear()
            self.delete_button.setEnabled(False)