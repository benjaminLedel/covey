-- The cost of one task is summed from here, up to 200 times for one page
-- (#1042). Without an index each sum reads the whole table.
CREATE INDEX idx_cost_task ON cost_entries (task_id) WHERE task_id IS NOT NULL;
