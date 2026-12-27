#!/bin/sh
# The schema of ours a database gets before ejabberd first starts: every
# ejabberd/sql/*.sql in the order of its name, but the migrations
# (*migrate*, *rollback*: by hand, docs/scale.md), each one idempotent. Run by
# the bundled PostgreSQL's first start (compose/postgres.yaml: this file is
# its /docker-entrypoint-initdb.d/anotherim.sh, the directory /anotherim-sql)
# and by `make pg-schema` (psql's PG* environment, the operator's server).
# ejabberd makes its own tables itself (update_sql_schema) and leaves
# alone what it finds made.
set -eu
for f in /anotherim-sql/*.sql; do
    [ -e "$f" ] || continue
    case ${f##*/} in *migrate*|*rollback*) continue ;; esac
    echo "anotherim: $f"
    psql -v ON_ERROR_STOP=1 -q ${POSTGRES_USER:+--username "$POSTGRES_USER"} \
        ${POSTGRES_DB:+--dbname "$POSTGRES_DB"} -f "$f"
done
