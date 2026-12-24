-- PostgreSQL: the way back from ejabberd 26.12 to 26.09, with ejabberd
-- stopped (README.md, "Upgrading a .deb server"). 26.12 writes an
-- affiliation it changed as {affiliation,Affiliation,Reason,Actor,Meta} in
-- the room's stored options; 26.09 knows {Affiliation,Reason} alone and the
-- room crashes at that user's join. Safe to run again.
UPDATE muc_room
   SET opts = regexp_replace(opts,
       '\{affiliation,([a-z]+),(<<("([^"\\]|\\.)*"(/utf8)?|[0-9,]*)>>),(undefined|\{jid(,<<("([^"\\]|\\.)*"(/utf8)?|[0-9,]*)>>){6}\}),#\{[^{}]*\}\}',
       '{\1,\2}', 'g')
 WHERE opts LIKE '%{affiliation,%';
-- the rooms this left (none expected): look at them by hand
SELECT name, host FROM muc_room WHERE opts LIKE '%{affiliation,%';
