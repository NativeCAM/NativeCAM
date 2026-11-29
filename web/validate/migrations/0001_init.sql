-- The validate site's database (Cloudflare D1, SQLite).
-- A participant is an anonymous browser: no account, no name. Their resume code
-- is a random token; only its SHA-256 is stored.

CREATE TABLE participants (
  id TEXT PRIMARY KEY,
  token_hash TEXT NOT NULL UNIQUE,
  created_at TEXT NOT NULL,
  updated_at TEXT NOT NULL,
  profile TEXT,            -- JSON: machine, controller, units, tool change, travel, rotary, families
  progress TEXT            -- JSON: per test and level, what the user marked
);

CREATE TABLE reports (
  id TEXT PRIMARY KEY,
  participant_id TEXT NOT NULL REFERENCES participants(id) ON DELETE CASCADE,
  created_at TEXT NOT NULL,
  test_id TEXT NOT NULL,
  level INTEGER NOT NULL,
  outcome TEXT NOT NULL CHECK (outcome IN ('pass', 'fail')),
  safety INTEGER NOT NULL DEFAULT 0,
  controller TEXT,
  body TEXT NOT NULL,      -- JSON: the validated report (what happened, measurements, setup, notes)
  contact TEXT,            -- JSON or NULL: optional name, email, GitHub user
  content_commit TEXT,     -- the NativeCAM commit the site's handbook content was built from
  triage TEXT NOT NULL DEFAULT 'new',   -- maintainers: new, filed, duplicate, not-a-bug
  issue_url TEXT           -- maintainers: the GitHub issue made from it
);
CREATE INDEX reports_by_test ON reports (test_id, outcome);
CREATE INDEX reports_by_participant ON reports (participant_id, created_at);

CREATE TABLE photos (
  id TEXT PRIMARY KEY,
  report_id TEXT NOT NULL REFERENCES reports(id) ON DELETE CASCADE,
  r2_key TEXT NOT NULL,
  content_type TEXT NOT NULL,
  bytes INTEGER NOT NULL,
  created_at TEXT NOT NULL
);
CREATE INDEX photos_by_report ON photos (report_id);
