-- Links now stay up for 1 day. Links made when 7 and 30 days were offered end 1 day after they were made; the cron
-- deletes those already past it.
UPDATE shares SET expires_at = created_at + 86400000 WHERE expires_at > created_at + 86400000;
