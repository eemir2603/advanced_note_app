-- NoteForge database schema.
--
-- WHY this lives in its own .sql file instead of inline Python strings:
-- You can open this file directly to see the whole data model at a glance,
-- diff it in git when it changes, and eventually run it through a proper
-- migration tool if the schema grows. database.py just reads and executes
-- this file - it doesn't contain any SQL of its own.

PRAGMA foreign_keys = ON;

CREATE TABLE IF NOT EXISTS folders (
    id          INTEGER PRIMARY KEY AUTOINCREMENT,
    name        TEXT NOT NULL,
    parent_id   INTEGER REFERENCES folders(id) ON DELETE CASCADE,
    created_at  TEXT NOT NULL
);

CREATE TABLE IF NOT EXISTS notes (
    id            INTEGER PRIMARY KEY AUTOINCREMENT,
    title         TEXT NOT NULL,
    content       TEXT NOT NULL DEFAULT '',
    is_encrypted  INTEGER NOT NULL DEFAULT 0,
    folder_id     INTEGER REFERENCES folders(id) ON DELETE SET NULL,
    is_pinned     INTEGER NOT NULL DEFAULT 0,
    note_type     TEXT NOT NULL DEFAULT 'text',
    created_at    TEXT NOT NULL,
    updated_at    TEXT NOT NULL
);

CREATE TABLE IF NOT EXISTS tags (
    id      INTEGER PRIMARY KEY AUTOINCREMENT,
    name    TEXT NOT NULL UNIQUE,
    color   TEXT
);

CREATE TABLE IF NOT EXISTS note_tags (
    note_id INTEGER NOT NULL REFERENCES notes(id) ON DELETE CASCADE,
    tag_id  INTEGER NOT NULL REFERENCES tags(id) ON DELETE CASCADE,
    PRIMARY KEY (note_id, tag_id)
);

CREATE TABLE IF NOT EXISTS checklist_items (
    id          INTEGER PRIMARY KEY AUTOINCREMENT,
    note_id     INTEGER NOT NULL REFERENCES notes(id) ON DELETE CASCADE,
    text        TEXT NOT NULL,
    is_checked  INTEGER NOT NULL DEFAULT 0,
    position    INTEGER NOT NULL DEFAULT 0
);

CREATE TABLE IF NOT EXISTS reminders (
    id               INTEGER PRIMARY KEY AUTOINCREMENT,
    note_id          INTEGER NOT NULL REFERENCES notes(id) ON DELETE CASCADE,
    trigger_time     TEXT NOT NULL,
    recurrence_rule  TEXT,
    is_active        INTEGER NOT NULL DEFAULT 1,
    snoozed_until    TEXT
);

-- Full text search index over notes. We build this now even though the
-- SearchEngine (core/search_engine.py) doesn't exist yet - it's much
-- easier to keep an FTS table in sync from day one than to retrofit it
-- onto years of existing data later.
CREATE VIRTUAL TABLE IF NOT EXISTS notes_fts USING fts5(
    title,
    content,
    content='notes',
    content_rowid='id'
);

-- Triggers keep notes_fts automatically in sync with the notes table.
-- Without these, every repository method that touches `notes` would need
-- to remember to also update the search index - error-prone. The database
-- guarantees consistency here instead of relying on application code.
CREATE TRIGGER IF NOT EXISTS notes_after_insert AFTER INSERT ON notes BEGIN
    INSERT INTO notes_fts(rowid, title, content) VALUES (new.id, new.title, new.content);
END;

CREATE TRIGGER IF NOT EXISTS notes_after_delete AFTER DELETE ON notes BEGIN
    INSERT INTO notes_fts(notes_fts, rowid, title, content) VALUES ('delete', old.id, old.title, old.content);
END;

CREATE TRIGGER IF NOT EXISTS notes_after_update AFTER UPDATE ON notes BEGIN
    INSERT INTO notes_fts(notes_fts, rowid, title, content) VALUES ('delete', old.id, old.title, old.content);
    INSERT INTO notes_fts(rowid, title, content) VALUES (new.id, new.title, new.content);
END;
