-- After the import of a 0.1.x deployment's export (README, "Moving a 0.1.x
-- deployment"): ejabberd's export writes rows with the ids they had
-- (pubsub_node.nodeid and others), and PostgreSQL's sequences still stand at
-- their start, so the next row ejabberd makes itself would take an id that
-- is in use: every publish to a NEW PEP node failed with item-not-found
-- until as many tries had failed as there were nodes. Each sequence is set
-- to the largest id its column holds. Run once, after psql -f of the export,
-- before the server is started.
DO $$
DECLARE
    r record;
    m bigint;
BEGIN
    FOR r IN
        SELECT c.table_name, c.column_name,
               pg_get_serial_sequence(quote_ident(c.table_name), c.column_name) AS seq
        FROM information_schema.columns c
        JOIN information_schema.tables t ON t.table_schema = c.table_schema AND t.table_name = c.table_name
        WHERE c.table_schema = 'public' AND t.table_type = 'BASE TABLE'
          AND pg_get_serial_sequence(quote_ident(c.table_name), c.column_name) IS NOT NULL
    LOOP
        EXECUTE format('SELECT max(%I) FROM %I', r.column_name, r.table_name) INTO m;
        IF m IS NOT NULL THEN
            PERFORM setval(r.seq, m);
        END IF;
    END LOOP;
END $$;
