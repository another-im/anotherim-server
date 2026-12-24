#!/usr/bin/env python3
"""The message archive of a 0.1.x deployment, as SQL for the new one.

The 0.1 line keeps the accounts in mnesia and the archive (mod_mam) in
SQLite, in the file ejabberd.sqlite of the `database` volume; ejabberd's own
export (ejd2sql) reads mnesia alone. This prints the archive's rows, and
each account's archiving preferences, as INSERTs for the tables of the same
names and columns that this line has in PostgreSQL (README, "Moving a 0.1.x
deployment").

    archive.py /path/to/ejabberd.sqlite > archive.sql

The file is opened read-only and is not changed; run it with the 0.1 server
stopped, so that the file is whole.
"""
import sqlite3
import sys

TABLES = (
    ("archive", "username, server_host, timestamp, peer, bare_peer, xml, txt, kind, nick, origin_id"),
    ("archive_prefs", "username, server_host, def, always, never"),
)


def literal(v):
    if v is None:
        return "NULL"
    if isinstance(v, int):
        return str(v)
    if isinstance(v, bytes):
        v = v.decode("utf-8", "replace")
    return "E'" + str(v).replace("\\", "\\\\").replace("'", "''") + "'"


def main(path):
    db = sqlite3.connect("file:%s?mode=ro&immutable=1" % path, uri=True)
    out = sys.stdout
    out.write("BEGIN;\n")
    # a second import would double the archive (these are INSERTs alone):
    # into an archive that has a row, nothing is imported
    out.write("DO $$ BEGIN IF EXISTS (SELECT 1 FROM archive) THEN RAISE EXCEPTION "
              "'the archive already has messages: this import was run before, or the server has started; "
              "nothing was imported'; END IF; END $$;\n")
    for table, columns in TABLES:
        for row in db.execute("select %s from %s" % (columns, table)):
            out.write("INSERT INTO %s(%s) VALUES (%s);\n" % (table, columns, ", ".join(literal(v) for v in row)))
    out.write("COMMIT;\n")


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    main(sys.argv[1])
