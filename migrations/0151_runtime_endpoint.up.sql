-- The endpoint behind a seat, and what it serves (#859).
--
-- A gateway engine (spec/23) talks to an instance somebody runs — the hosted
-- one, an on-premise one, a vLLM in the next rack. Which instance is a property
-- of the CONTRACT: it is the one the seat's credential belongs to, and a token
-- sent to another endpoint is a token handed to a third party. So the endpoint
-- sits beside the credentials, on the seat.
--
-- The model ids and the reasoning-effort levels follow the endpoint, not the
-- engine: the engine's own lists describe the instance it was verified
-- against. A seat pointing elsewhere says what is served there. Empty = the
-- engine's declaration applies, which is every existing row.
--
-- The order of models is meaningful — the first is the default — hence arrays
-- and not sets.
ALTER TABLE runtimes
    ADD COLUMN base_url      TEXT   NOT NULL DEFAULT '',
    ADD COLUMN models        TEXT[] NOT NULL DEFAULT '{}',
    ADD COLUMN effort_levels TEXT[] NOT NULL DEFAULT '{}';
