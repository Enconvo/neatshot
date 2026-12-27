-- NeatShot Cloud share links (src/). No file names, IP addresses or user agents are stored: the install ID and the
-- address are kept only as keyed hashes (HASH_SALT), for the upload limits and to count reports, and are deleted with
-- the share or when their counting window ends. Times are Unix milliseconds.
CREATE TABLE shares (
  id TEXT PRIMARY KEY,
  token_hash TEXT NOT NULL,
  install_hash TEXT NOT NULL,
  type TEXT NOT NULL,
  size INTEGER NOT NULL,
  -- Pixels, the pixels per point of a Retina screenshot, and seconds of video, from the app; for the viewer page.
  width INTEGER,
  height INTEGER,
  density REAL,
  duration REAL,
  poster_type TEXT,
  poster_size INTEGER,
  poster_ready INTEGER NOT NULL DEFAULT 0,
  -- The R2 multipart upload of a big file, while it is sent in parts of part_size bytes.
  upload_id TEXT,
  part_size INTEGER,
  -- pending (being uploaded), ready, hidden (reported, until it is reviewed).
  state TEXT NOT NULL,
  etag TEXT,
  created_at INTEGER NOT NULL,
  expires_at INTEGER NOT NULL
);
CREATE INDEX shares_expires ON shares (expires_at);
CREATE INDEX shares_pending ON shares (state, created_at);

-- Uploads and bytes per install (i:), address (a:) and the whole service (g) per hour (h…) and day (d…); reports
-- per address (r:).
CREATE TABLE counters (
  key TEXT NOT NULL,
  period TEXT NOT NULL,
  uploads INTEGER NOT NULL DEFAULT 0,
  bytes INTEGER NOT NULL DEFAULT 0,
  expires_at INTEGER NOT NULL,
  PRIMARY KEY (key, period)
);
CREATE INDEX counters_expires ON counters (expires_at);

-- Reports from the viewer page's Report link. Kept 90 days.
CREATE TABLE reports (
  id INTEGER PRIMARY KEY,
  share_id TEXT NOT NULL,
  reason TEXT NOT NULL,
  details TEXT,
  contact TEXT,
  reporter_hash TEXT NOT NULL,
  created_at INTEGER NOT NULL
);
CREATE INDEX reports_share ON reports (share_id);
CREATE INDEX reports_created ON reports (created_at);
