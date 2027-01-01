ALTER TABLE private.aquariva_rewarded_ad_sessions
  ALTER COLUMN expires_at SET DEFAULT (now() + interval '10 seconds');

UPDATE private.aquariva_rewarded_ad_sessions
SET expires_at = LEAST(expires_at, created_at + interval '10 seconds')
WHERE status = 'pending';
