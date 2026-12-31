-- The colleague a refused hand-over was meant for (#1058): the notice ends by
-- itself once the same agent has given that colleague work again.
ALTER TABLE notifications ADD COLUMN about_id UUID;
