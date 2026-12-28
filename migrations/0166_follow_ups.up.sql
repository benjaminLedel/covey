-- A task can be put off (#956): before this moment it is not started, neither by
-- the dispatch tick nor by a run that takes the next one. NULL is now.
ALTER TABLE backlog_tasks ADD COLUMN not_before TIMESTAMPTZ;
