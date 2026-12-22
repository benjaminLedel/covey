-- The office view is gone from the web interface and the app; nothing reads
-- how densely it was furnished any more.
ALTER TABLE organizations DROP COLUMN IF EXISTS office_furnishing;
