ALTER TABLE organizations
    ADD COLUMN IF NOT EXISTS office_furnishing TEXT NOT NULL DEFAULT 'normal';
