DROP TABLE workspace_inspections;
DROP TABLE workspace_model_usage;
DELETE FROM humans WHERE expires_at IS NOT NULL;
ALTER TABLE humans DROP COLUMN expires_at;
ALTER TABLE accounts DROP COLUMN last_org_id;
DELETE FROM organizations WHERE personal_account_id IS NOT NULL;
ALTER TABLE organizations DROP COLUMN personal_ready_at, DROP COLUMN personal_limit_usd, DROP COLUMN personal_account_id;
