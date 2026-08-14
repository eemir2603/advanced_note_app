import json
import tempfile
from pathlib import Path

import pytest

from utils.settings import MAX_RECENT_NOTES, AppSettings


@pytest.fixture
def settings():
    tmp_path = Path(tempfile.mktemp(suffix=".json"))
    yield AppSettings(path=tmp_path)
    tmp_path.unlink(missing_ok=True)


def test_default_theme_is_dark(settings):
    assert settings.get_theme() == "dark"


def test_set_theme_persists_to_disk(settings):
    settings.set_theme("light")

    reloaded = AppSettings(path=settings._path)
    assert reloaded.get_theme() == "light"


def test_recent_notes_starts_empty(settings):
    assert settings.get_recent_note_ids() == []


def test_add_recent_note_puts_it_first(settings):
    settings.add_recent_note(1)
    settings.add_recent_note(2)

    assert settings.get_recent_note_ids() == [2, 1]


def test_reopening_a_recent_note_moves_it_to_front_without_duplicating(settings):
    settings.add_recent_note(1)
    settings.add_recent_note(2)
    settings.add_recent_note(1)  # re-open note 1

    assert settings.get_recent_note_ids() == [1, 2]


def test_recent_notes_list_is_capped(settings):
    for note_id in range(MAX_RECENT_NOTES + 5):
        settings.add_recent_note(note_id)

    assert len(settings.get_recent_note_ids()) == MAX_RECENT_NOTES


def test_remove_recent_note(settings):
    settings.add_recent_note(1)
    settings.add_recent_note(2)

    settings.remove_recent_note(1)

    assert settings.get_recent_note_ids() == [2]


def test_corrupted_settings_file_falls_back_to_defaults():
    tmp_path = Path(tempfile.mktemp(suffix=".json"))
    tmp_path.write_text("{ not valid json !!")

    settings = AppSettings(path=tmp_path)

    assert settings.get_theme() == "dark"
    tmp_path.unlink(missing_ok=True)

