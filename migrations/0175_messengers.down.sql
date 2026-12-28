DROP TABLE messenger_cursor;
DROP TABLE messenger_sent;
DROP TABLE messenger_codes;
DROP TABLE messenger_links;
ALTER TABLE organizations DROP COLUMN messenger_approvals, DROP COLUMN messengers;
