# tests/matrix-ca.sh: a certificate authority in $MG_CA for the tests with a
# Matrix server, sourced by matrigram.sh and cluster-matrigram.sh.
#   leaf NAME DNS...: NAME.crt and NAME.key of it
leaf() {
    local n=$1; shift
    openssl req -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -subj "/CN=$1" -keyout "$MG_CA/$n.key" -out "$MG_CA/$n.csr" 2>/dev/null
    { printf 'subjectAltName='; printf 'DNS:%s,' "$@" | sed 's/,$//'; printf '\nbasicConstraints=CA:FALSE\nsubjectKeyIdentifier=hash\nauthorityKeyIdentifier=keyid\n'; } > "$MG_CA/$n.ext"
    openssl x509 -req -in "$MG_CA/$n.csr" -CA "$MG_CA/ca.crt" -CAkey "$MG_CA/ca.key" -CAcreateserial -days 30 -extfile "$MG_CA/$n.ext" -out "$MG_CA/$n.crt" 2>/dev/null
}
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 30 -subj "/CN=test CA" -addext basicConstraints=critical,CA:TRUE \
    -addext keyUsage=critical,keyCertSign,cRLSign \
    -keyout "$MG_CA/ca.key" -out "$MG_CA/ca.crt" 2>/dev/null
