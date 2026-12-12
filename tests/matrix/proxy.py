"""tests/matrix-cluster.sh's front: another.test's ports (8448 federation,
5223 XMPP) forwarded to the node named in /tmp/target-<port> (ejabberd1 or
ejabberd2), read at each connection; a connection to a node that is no
longer the target is closed (so Synapse's next request opens one to the
new node). TLS passes through untouched: both nodes have the certificate.

    python3 proxy.py            listens on 8448 and 5223
"""
import asyncio
import os

PORTS = (8448, 5223)


def target(port):
    try:
        with open("/tmp/target-%d" % port) as f:
            return f.read().strip()
    except OSError:
        return "ejabberd1"


async def pipe(reader, writer):
    try:
        while data := await reader.read(65536):
            writer.write(data)
            await writer.drain()
    except (ConnectionError, asyncio.CancelledError):
        pass
    finally:
        writer.close()


async def watch(port, node, tasks, writers):
    while target(port) == node and not all(t.done() for t in tasks):
        await asyncio.sleep(0.3)
    for w in writers:
        w.close()
    for t in tasks:
        t.cancel()


def serve(port):
    async def handle(reader, writer):
        node = target(port)
        try:
            ur, uw = await asyncio.open_connection(node, port)
        except OSError:
            writer.close()
            return
        tasks = [asyncio.ensure_future(pipe(reader, uw)), asyncio.ensure_future(pipe(ur, writer))]
        await watch(port, node, tasks, [writer, uw])
    return asyncio.start_server(handle, "0.0.0.0", port)


async def main():
    servers = [await serve(p) for p in PORTS]
    for p in PORTS:
        if not os.path.exists("/tmp/target-%d" % p):
            with open("/tmp/target-%d" % p, "w") as f:
                f.write("ejabberd1\n")
    await asyncio.gather(*(s.serve_forever() for s in servers))


asyncio.run(main())
