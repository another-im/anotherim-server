# make check's DNS query for a machine without dig, drill or host, read by
# scripts/check.sh: the DNS client of the Java in the server's own image, in a
# container that lives for one query (ENGINE, the deployment's IMAGE), run
# from source (openfire/Dns.java).
#
#   openfire_query TYPE NAME [NAMESERVER]
#
# prints the records' data a line each, as dig +short does; exit 2 when no
# server answered.
openfire_query() {
    "$ENGINE" run --rm --user 0 --entrypoint java -v "$here/openfire/Dns.java:/q/Dns.java:ro,z" \
        "$(saved compose.env IMAGE)" -Xmx64m -XX:+UseSerialGC -XX:TieredStopAtLevel=1 /q/Dns.java "$@"
}
