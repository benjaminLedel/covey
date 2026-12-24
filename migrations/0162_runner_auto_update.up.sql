-- A runner brings itself to the server's release when it carries nothing
-- (#942). On by default: a host nobody looks at is the one that kept its old
-- binary. Off is the operator's word for one host, and it holds for the
-- automatic update only; the button and a planned update still work.
ALTER TABLE runners ADD COLUMN IF NOT EXISTS auto_update BOOLEAN NOT NULL DEFAULT true;
