-- Needs the pg_cron, http and pgcrypto extensions. Does nothing on most runs: tick() only calls ESPN when a game is on.
select cron.schedule('squares-tick', '20 seconds', 'select squares.tick()');
