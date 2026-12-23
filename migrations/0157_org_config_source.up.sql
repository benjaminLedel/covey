-- An organisation whose configuration comes from a repository (#915).
--
-- A row means: what the repository describes is closed to everybody except the
-- API key that applies it. The key is the row's holder and not a role, because
-- a role is what the people in the interface have too.
--
-- key_id may become NULL — the key is deleted, or the seat it belongs to. The
-- organisation then stays closed: losing the key must not open the
-- configuration. An org_admin opens it in the browser.
CREATE TABLE org_config_source (
    org_id     UUID PRIMARY KEY REFERENCES organizations(id) ON DELETE CASCADE,
    repository TEXT NOT NULL,
    key_id     UUID REFERENCES api_keys(id) ON DELETE SET NULL,
    since      TIMESTAMPTZ NOT NULL DEFAULT now()
);
