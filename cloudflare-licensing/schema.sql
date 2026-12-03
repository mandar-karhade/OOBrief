CREATE TABLE IF NOT EXISTS users (
  email TEXT PRIMARY KEY,
  tier TEXT NOT NULL DEFAULT 'free',
  country TEXT,
  created_at TEXT NOT NULL,
  updated_at TEXT NOT NULL
);

CREATE TABLE IF NOT EXISTS purchases (
  session_id TEXT PRIMARY KEY,
  serial_key TEXT NOT NULL,
  email TEXT,
  created_at TEXT NOT NULL
);
