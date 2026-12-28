-- What the workspaces on the standard limit used together, by month (#1002).
-- Kept apart from workspace_model_usage, which goes with its workspace: an
-- account that is deleted has spent its money all the same.
CREATE TABLE workspace_total_usage (
    month TEXT PRIMARY KEY,
    usd   NUMERIC(14,6) NOT NULL DEFAULT 0
);

INSERT INTO workspace_total_usage (month, usd)
SELECT to_char(now(), 'YYYY-MM'), COALESCE(SUM(u.usd), 0)
FROM workspace_model_usage u JOIN organizations o ON o.id = u.org_id
WHERE u.created_at >= date_trunc('month', now()) AND o.personal_limit_usd IS NULL;
