-- Saving in your own words: research asks the AI to look the thing up on the web while it writes the card.
-- thumb_locked: the picture was chosen by the person (added, pasted or removed), so a re-read keeps it.
alter table items add column if not exists research boolean not null default false;
alter table items add column if not exists thumb_locked boolean not null default false;
