-- Download and update-check counts for neatshot.app (written by functions/_middleware.js).
-- No IP addresses or user agent strings: country comes from Cloudflare, client is mac / other / sparkle.
CREATE TABLE downloads (
  id INTEGER PRIMARY KEY,
  ts TEXT NOT NULL,
  day TEXT NOT NULL,
  file TEXT NOT NULL,
  version TEXT,
  country TEXT,
  referer_host TEXT,
  entry_ref TEXT,
  utm_source TEXT,
  utm_medium TEXT,
  utm_campaign TEXT,
  utm_content TEXT,
  ref TEXT,
  placement TEXT,
  locale TEXT,
  client TEXT
);
CREATE INDEX downloads_day ON downloads (day);

CREATE TABLE appcast_checks (
  id INTEGER PRIMARY KEY,
  ts TEXT NOT NULL,
  day TEXT NOT NULL,
  app TEXT,
  app_version TEXT,
  sparkle_version TEXT,
  country TEXT
);
CREATE INDEX appcast_checks_day ON appcast_checks (day);
