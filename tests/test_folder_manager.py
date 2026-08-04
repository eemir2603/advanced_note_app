import pytest


def test_create_folder_succeeds(folder_manager):
    folder = folder_manager.create_folder("Cybersecurity")
    assert folder.id is not None
    assert folder.name == "Cybersecurity"


def test_create_folder_rejects_empty_name(folder_manager):
    with pytest.raises(ValueError):
        folder_manager.create_folder("   ")


def test_rename_folder(folder_manager):
    folder = folder_manager.create_folder("Old name")
    renamed = folder_manager.rename_folder(folder.id, "New name")
    assert renamed.name == "New name"


def test_list_folders_returns_alphabetical(folder_manager):
    folder_manager.create_folder("Zebra")
    folder_manager.create_folder("Apple")

    folders = folder_manager.list_folders()

    assert [f.name for f in folders] == ["Apple", "Zebra"]


def test_delete_folder(folder_manager):
    folder = folder_manager.create_folder("Temporary")
    folder_manager.delete_folder(folder.id)
    assert folder_manager.list_folders() == []

