-- Who gave a task (#962): the person who wrote the message, created it by hand
-- or set up what repeats. Follow-ups, continuations and tasks handed on keep
-- it. NULL is work nobody in particular asked for, a webhook or a schedule,
-- and tasks from before this column; it is never guessed from the origin.
ALTER TABLE backlog_tasks ADD COLUMN requested_by UUID REFERENCES humans(id) ON DELETE SET NULL;
ALTER TABLE agent_routines ADD COLUMN requested_by UUID REFERENCES humans(id) ON DELETE SET NULL;
CREATE INDEX backlog_tasks_requested_by ON backlog_tasks (requested_by) WHERE requested_by IS NOT NULL;
CREATE INDEX agent_routines_requested_by ON agent_routines (requested_by) WHERE requested_by IS NOT NULL;
