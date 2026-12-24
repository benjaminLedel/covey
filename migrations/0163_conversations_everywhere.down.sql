-- On, not off as in 0099: what an organisation had before is gone, and the
-- conversations it has had since must not become unreachable.
ALTER TABLE organizations ADD COLUMN IF NOT EXISTS team_surface BOOLEAN NOT NULL DEFAULT true;
