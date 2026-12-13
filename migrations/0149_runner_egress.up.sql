-- How a runner enforces egress for its sandboxes, as its handshake said
-- (#448): network, proxy, off; empty = a build that does not say, or a
-- runner that never connected.
ALTER TABLE runners ADD COLUMN egress TEXT NOT NULL DEFAULT '';
