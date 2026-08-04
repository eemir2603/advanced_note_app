"""
FolderManager — business rules for folders.

Mirrors NoteManager's shape: thin validation wrapper around
FolderRepository. Kept deliberately simple for v1 (flat folders, per the
architecture decision) - nesting support already exists in the schema via
parent_id if we want to turn it on later, without a migration.
"""

from core.models import Folder
from db.repositories.folder_repository import FolderRepository


class FolderManager:
    def __init__(self, folder_repository: FolderRepository):
        self._repo = folder_repository

    def create_folder(self, name: str) -> Folder:
        name = name.strip()
        if not name:
            raise ValueError("Folder name cannot be empty")
        return self._repo.add(Folder(id=None, name=name))

    def rename_folder(self, folder_id: int, new_name: str) -> Folder:
        new_name = new_name.strip()
        if not new_name:
            raise ValueError("Folder name cannot be empty")
        folder = self._repo.get_by_id(folder_id)
        if folder is None:
            raise ValueError(f"No folder with id={folder_id}")
        folder.name = new_name
        return self._repo.update(folder)

    def delete_folder(self, folder_id: int) -> None:
        self._repo.delete(folder_id)

    def list_folders(self) -> list[Folder]:
        return self._repo.list_all()

