-- The short answers an agent offers beside the question its task is parked on
-- (#903). Written with the question, read when it is delivered.
ALTER TABLE backlog_tasks ADD COLUMN question_suggestions TEXT[] NOT NULL DEFAULT '{}';
