-- Why a link ended, after its share and file are deleted, so its page can say so: expired, deleted (by the person who
-- shared it), removed (after a report was reviewed) or unfinished (its file never arrived). Only a hash of the link's
-- ID is kept, never the ID, and only for 30 days.
CREATE TABLE ended (
  id_hash TEXT PRIMARY KEY,
  reason TEXT NOT NULL,
  ended_at INTEGER NOT NULL
);
CREATE INDEX ended_at ON ended (ended_at);
