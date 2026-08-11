"""
NoteManager — business logic layer for notes.

WHY this exists as a separate layer from NoteRepository:
NoteRepository will happily save a note with an empty title, or let you
"update" a note that was never created, because its job is ONLY persistence
- it doesn't know what a "valid" note is. That's not a flaw, it's a
boundary: validation and rules belong here, in the manager, not mixed into
SQL code.

This split pays off the moment requirements grow. Example: "pinned notes
should be capped at 5" is a business rule. It belongs in
NoteManager.pin_note(), not in NoteRepository.update() and definitely not
copy-pasted into every UI button handler that happens to touch pinning.

WHY methods raise ValueError instead of silently fixing bad input:
Silently trimming an empty title to "Untitled" hides bugs from the caller
(UI or tests). Raising forces the caller to explicitly decide how to
handle the invalid case - e.g. the UI can catch this and show a red
warning label next to the title field.
"""

from core.models import Note
from db.repositories.note_repository import NoteRepository


class NoteManager:
    def __init__(self, note_repository: NoteRepository):
        self._repo = note_repository

    def create_note(
        self,
        title: str,
        content: str = "",
        folder_id: int | None = None,
        note_type: str = "text",
        is_encrypted: bool = False,
    ) -> Note:
        title = title.strip()
        if not title:
            raise ValueError("Note title cannot be empty")
        if note_type not in ("text", "checklist"):
            raise ValueError(f"Invalid note_type: {note_type}")

        note = Note(
            id=None,
            title=title,
            content=content,
            folder_id=folder_id,
            note_type=note_type,
            is_encrypted=is_encrypted,
        )
        return self._repo.add(note)

    def get_note(self, note_id: int) -> Note | None:
        return self._repo.get_by_id(note_id)

    def list_notes(self) -> list[Note]:
        return self._repo.list_all()

    def list_notes_in_folder(self, folder_id: int | None) -> list[Note]:
        return self._repo.list_by_folder(folder_id)

    def search_notes(self, query: str) -> list[Note]:
        return self._repo.search(query)

    def update_note_content(self, note_id: int, title: str | None = None, content: str | None = None) -> Note:
        """Partial update: pass only the fields you want to change.
        WHY partial rather than requiring a full Note object: this is what
        autosave (Step 6) and the editor widget will call on every keystroke
        pause - they shouldn't need to reconstruct the entire Note just to
        change the content field."""
        note = self._repo.get_by_id(note_id)
        if note is None:
            raise ValueError(f"No note with id={note_id}")

        if title is not None:
            title = title.strip()
            if not title:
                raise ValueError("Note title cannot be empty")
            note.title = title

        if content is not None:
            note.content = content

        return self._repo.update(note)

    def delete_note(self, note_id: int) -> None:
        self._repo.delete(note_id)

    def toggle_pin(self, note_id: int) -> Note:
        note = self._repo.get_by_id(note_id)
        if note is None:
            raise ValueError(f"No note with id={note_id}")

        note.is_pinned = not note.is_pinned
        return self._repo.update(note)

    def move_note_to_folder(self, note_id: int, folder_id: int | None) -> Note:
        note = self._repo.get_by_id(note_id)
        if note is None:
            raise ValueError(f"No note with id={note_id}")

        note.folder_id = folder_id
        return self._repo.update(note)

    def set_encrypted(self, note_id: int, is_encrypted: bool) -> Note:
        """Flips the is_encrypted flag on an existing note. WHY this is
        separate from update_note_content: encrypting/decrypting a note is
        really a two-step operation from the caller's side (re-encode the
        content AND flip the flag). Keeping the flag change as its own
        explicit method makes that second step visible in the code that
        calls it, instead of silently smuggled into a generic content
        update."""
        note = self._repo.get_by_id(note_id)
        if note is None:
            raise ValueError(f"No note with id={note_id}")

        note.is_encrypted = is_encrypted
        return self._repo.update(note)

