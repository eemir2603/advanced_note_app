"""
SidebarWidget — folder list + tag list on the far left of the window.

WHY folder selection uses a sentinel value instead of always being an int:
There are three distinct things the user can click: "All Notes" (no filter
at all), "Unfiled" (notes with folder_id IS NULL), or a specific folder.
The first two aren't real folders in the database, so they can't be
represented by a real folder id. We use the string "all" as a sentinel for
"All Notes" and Python's None for "Unfiled" (which conveniently matches
what NoteRepository.list_by_folder(None) already expects - no translation
needed at the call site).

WHY folders and tags are two separate QListWidgets instead of one tree:
Folders are single-select (a note lives in exactly one folder or none).
Tags act as an independent filter on top of that (multiple tags could
apply to one note). Mixing them into one tree would blur that distinction
visually and in the click-handling code.
"""

from PySide6.QtCore import Qt, Signal
from PySide6.QtWidgets import (
    QAbstractItemView,
    QInputDialog,
    QLabel,
    QListWidget,
    QListWidgetItem,
    QPushButton,
    QVBoxLayout,
    QWidget,
)

from core.models import Folder, Note, Tag

ALL_NOTES = "all"  # sentinel: folder_selected emits this for "show everything"


class SidebarWidget(QWidget):
    folder_selected = Signal(object)   # ALL_NOTES | None (unfiled) | int (folder id)
    tag_selected = Signal(object)      # None (clear filter) | int (tag id)
    new_folder_requested = Signal(str)
    recent_note_selected = Signal(int)  # note id

    def __init__(self):
        super().__init__()

        self.new_folder_button = QPushButton("+ New Folder")

        self.folder_list = QListWidget()
        self.folder_list.setSelectionMode(QAbstractItemView.SingleSelection)

        self.tag_list = QListWidget()
        self.tag_list.setSelectionMode(QAbstractItemView.SingleSelection)

        self.recent_list = QListWidget()
        self.recent_list.setSelectionMode(QAbstractItemView.SingleSelection)
        self.recent_list.setMaximumHeight(120)

        layout = QVBoxLayout(self)
        layout.addWidget(QLabel("Folders"))
        layout.addWidget(self.new_folder_button)
        layout.addWidget(self.folder_list, stretch=1)
        layout.addWidget(QLabel("Tags"))
        layout.addWidget(self.tag_list, stretch=1)
        layout.addWidget(QLabel("Recent"))
        layout.addWidget(self.recent_list)

        self.new_folder_button.clicked.connect(self._on_new_folder_clicked)
        self.folder_list.currentItemChanged.connect(self._on_folder_changed)
        self.tag_list.currentItemChanged.connect(self._on_tag_changed)
        self.recent_list.itemClicked.connect(self._on_recent_clicked)

    def refresh_folders(self, folders: list[Folder]) -> None:
        """Rebuilds the folder list: All Notes, Unfiled, then every real
        folder. Called after any folder add/delete/rename so the sidebar
        never shows stale data."""
        self.folder_list.blockSignals(True)  # avoid firing folder_selected
        self.folder_list.clear()             # while we're rebuilding, not
                                              # reacting to a real user click

        all_item = QListWidgetItem("All Notes")
        all_item.setData(Qt.UserRole, ALL_NOTES)
        self.folder_list.addItem(all_item)

        unfiled_item = QListWidgetItem("Unfiled")
        unfiled_item.setData(Qt.UserRole, None)
        self.folder_list.addItem(unfiled_item)

        for folder in folders:
            item = QListWidgetItem(folder.name)
            item.setData(Qt.UserRole, folder.id)
            self.folder_list.addItem(item)

        self.folder_list.blockSignals(False)
        self.folder_list.setCurrentItem(all_item)

    def refresh_tags(self, tags: list[Tag]) -> None:
        self.tag_list.blockSignals(True)
        self.tag_list.clear()

        for tag in tags:
            item = QListWidgetItem(f"#{tag.name}")
            item.setData(Qt.UserRole, tag.id)
            self.tag_list.addItem(item)

        self.tag_list.blockSignals(False)

    def clear_tag_selection(self) -> None:
        self.tag_list.clearSelection()
        self.tag_list.setCurrentItem(None)

    def refresh_recent(self, recent_notes: list[Note]) -> None:
        """recent_notes should already be ordered most-recent-first by the
        caller (MainWindow), since the sidebar doesn't know anything about
        recency itself - it just renders whatever list it's given."""
        self.recent_list.clear()
        for note in recent_notes:
            item = QListWidgetItem(note.title)
            item.setData(Qt.UserRole, note.id)
            self.recent_list.addItem(item)

    def _on_recent_clicked(self, item: QListWidgetItem) -> None:
        self.recent_note_selected.emit(item.data(Qt.UserRole))

    def _on_new_folder_clicked(self) -> None:
        name, ok = QInputDialog.getText(self, "New Folder", "Folder name:")
        if ok and name.strip():
            self.new_folder_requested.emit(name.strip())

    def _on_folder_changed(self, current: QListWidgetItem, _previous) -> None:
        if current is None:
            return
        self.folder_selected.emit(current.data(Qt.UserRole))

    def _on_tag_changed(self, current: QListWidgetItem, _previous) -> None:
        self.tag_selected.emit(current.data(Qt.UserRole) if current else None)

