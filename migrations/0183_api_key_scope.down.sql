-- A key for handing over must not come out of this with all rights of its seat.
DELETE FROM api_keys WHERE scope <> 'full';
ALTER TABLE api_keys DROP COLUMN scope;
