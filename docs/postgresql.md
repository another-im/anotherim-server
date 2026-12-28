# PostgreSQL

Everything that lasts is in PostgreSQL: accounts, contacts, history, rooms,
push registrations. Only uploads are files.

## The bundled one

There is nothing to do. `make env` adds PostgreSQL 17 as the service
`postgres`, with its data in the volume `postgres` and a password made once. No
port is published. A shell in it:

```sh
docker compose --env-file state/<domain>/compose.env exec postgres psql -U ejabberd -d ejabberd
```

User and database are named after the server.

## Your own

Make a user and a UTF-8 database it owns. Then, before the first `make up`:

```sh
make env DOMAIN=<domain> IP=<address> SQL_HOST=db.example SQL_PASSWORD=<password>
make pg-schema DOMAIN=<domain>       # ejabberd alone; the others make their tables themselves
make up DOMAIN=<domain>
```

- `SQL_PORT` (5432), `SQL_DATABASE` and `SQL_USER` (the server's name) and
  `ENABLE_SQL_TLS=yes` say the rest. `ENABLE_SQL_TLS=yes` was not tried.
- The password may hold letters, digits and `. _ ~ -`, and starts with a letter.
- `SQL_HOST=postgres` goes back to the bundled one, until the first `make up`.
- ejabberd opens `SQL_POOL` connections (10; take 32 past tens of thousands of
  users). `max_connections` must hold every node's. The bundled one has 200.
- When PostgreSQL is there and does not answer, a sign-in on ejabberd waits up to a minute before it is told to come later.
- Prosody opens one connection and waits for each query.
- A pooler between Prosody and the database (PgBouncer) must keep a connection to one
  client, `pool_mode = session`: `mod_muc_sub` changes a setting of it (`synchronous_commit`) and
  sets it back, which in `transaction` mode can meet another connection.
- The database's place is fixed once started. To move it: stop the server,
  `pg_dump` there, restore here, then `make env ... SQL_HOST=... CONVERTED=yes`.

## The archive's partitions (ejabberd)

The message archive is a table with one partition a month, `archive_yYYYYmMM`.
They are made 24 months ahead. **Once a year run `make pg-schema
DOMAIN=<domain>` again**: it makes the next ones. If you forget, messages go
into `archive_default` and nothing is lost.

To drop a month of history for everybody: `DROP TABLE archive_y2025m01`.
Nothing does so by itself.

An archive that is still one plain table (an older server's) is converted in
place, with the server running: [scale.md](scale.md), "Archive migration".
