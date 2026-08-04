"""
TagManager — business rules for tags and note<->tag linking.

WHY get_or_create_tag exists (rather than making the caller check first):
The natural user flow is typing "#school" while editing a note - the user
doesn't care or know whether that tag already exists in the DB. Handling
"find it, or create it if it's new" as one atomic operation here means the
UI layer never needs an if/else for that.

WHY set_tags_for_note replaces the whole tag set instead of add/remove
one at a time:
The UI (Step 5's tag selector) will let the user pick tags from a
multi-select list and hit save - it naturally produces "here's the full
new list of tags for this note," not a sequence of individual add/remove
calls. Diffing old vs new here means the UI doesn't need to track what
changed itself.
"""

from core.models import Tag
from db.repositories.tag_repository import TagRepository


class TagManager:
    def __init__(self, tag_repository: TagRepository):
        self._repo = tag_repository

    def get_or_create_tag(self, name: str) -> Tag:
        name = self._normalize(name)
        if not name:
            raise ValueError("Tag name cannot be empty")

        existing = self._repo.get_by_name(name)
        if existing is not None:
            return existing
        return self._repo.add(Tag(id=None, name=name))

    def list_all_tags(self) -> list[Tag]:
        return self._repo.list_all()

    def tags_for_note(self, note_id: int) -> list[Tag]:
        return self._repo.get_tags_for_note(note_id)

    def set_tags_for_note(self, note_id: int, tag_names: list[str]) -> list[Tag]:
        """Replace this note's tags with exactly the given set of names,
        creating any tags that don't exist yet."""
        desired_tags = [self.get_or_create_tag(name) for name in tag_names]
        desired_ids = {tag.id for tag in desired_tags}

        current_tags = self._repo.get_tags_for_note(note_id)
        current_ids = {tag.id for tag in current_tags}

        for tag_id in current_ids - desired_ids:
            self._repo.unlink_note_from_tag(note_id, tag_id)
        for tag_id in desired_ids - current_ids:
            self._repo.link_note_to_tag(note_id, tag_id)

        return desired_tags

    def delete_tag(self, tag_id: int) -> None:
        self._repo.delete(tag_id)

    def note_ids_for_tag(self, tag_id: int) -> list[int]:
        return self._repo.get_note_ids_for_tag(tag_id)

    @staticmethod
    def _normalize(name: str) -> str:
        # Tags are conventionally typed as "#school" but stored without
        # the leading "#" - the UI adds it back for display. Also
        # lowercased so "#School" and "#school" are the same tag.
        return name.strip().lstrip("#").lower()

