-- What an agent's bird looks like (#888): plumage, build, facing. A part that
-- is missing comes from the slug, so every agent there is keeps its bird.
ALTER TABLE agents ADD COLUMN look JSONB NOT NULL DEFAULT '{}';
