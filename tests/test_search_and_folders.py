def test_search_finds_matching_title(note_manager):
    note_manager.create_note(title="Bandit level 12 writeup", content="base64 decoding")
    note_manager.create_note(title="Grocery list", content="milk eggs bread")

    results = note_manager.search_notes("bandit")

    assert len(results) == 1
    assert results[0].title == "Bandit level 12 writeup"


def test_search_finds_matching_content(note_manager):
    note_manager.create_note(title="Untitled", content="xxd and base64 tricks")

    results = note_manager.search_notes("xxd")

    assert len(results) == 1


def test_search_supports_prefix_matching(note_manager):
    note_manager.create_note(title="Bandit level 20", content="setuid trick")

    # typing "band" should already find "Bandit..." - live search-as-you-type
    results = note_manager.search_notes("band")

    assert len(results) == 1


def test_search_empty_query_returns_nothing(note_manager):
    note_manager.create_note(title="Some note")
    assert note_manager.search_notes("") == []
    assert note_manager.search_notes("   ") == []


def test_search_updates_after_edit(note_manager):
    note = note_manager.create_note(title="Original title", content="original content")
    assert note_manager.search_notes("original") != []

    note_manager.update_note_content(note.id, title="Renamed", content="different words")

    assert note_manager.search_notes("original") == []
    assert len(note_manager.search_notes("renamed")) == 1


def test_list_notes_in_folder_filters_correctly(note_manager, folder_manager):
    folder = folder_manager.create_folder("Cybersecurity")
    note_manager.create_note(title="In folder", folder_id=folder.id)
    note_manager.create_note(title="Unfiled note")

    in_folder = note_manager.list_notes_in_folder(folder.id)
    unfiled = note_manager.list_notes_in_folder(None)

    assert [n.title for n in in_folder] == ["In folder"]
    assert [n.title for n in unfiled] == ["Unfiled note"]


def test_move_note_to_folder(note_manager, folder_manager):
    folder = folder_manager.create_folder("Cybersecurity")
    note = note_manager.create_note(title="Some note")

    note_manager.move_note_to_folder(note.id, folder.id)

    assert note_manager.list_notes_in_folder(folder.id)[0].id == note.id

