ALTER TABLE organizations DROP COLUMN personal_computers;
ALTER TABLE agents DROP COLUMN host_runner_id;
DELETE FROM runners WHERE owner_id IS NOT NULL;
ALTER TABLE runners DROP COLUMN owner_id;
