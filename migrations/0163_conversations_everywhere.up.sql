-- Conversations are part of every organisation (#944). The switch dates from
-- when the surface was in beta (#328); nothing reads it any more.
ALTER TABLE organizations DROP COLUMN IF EXISTS team_surface;
