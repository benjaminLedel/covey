-- Working on one's own computer needs no switch any more (#922): on unless an
-- administrator turns it off. The setting is a day old and was off everywhere
-- by default, so a row that says "off" says nothing about what was wanted.
ALTER TABLE organizations ALTER COLUMN personal_computers SET DEFAULT true;
UPDATE organizations SET personal_computers = true;
