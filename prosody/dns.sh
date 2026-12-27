# make check's DNS query for a machine without dig, drill or host, read by
# scripts/check.sh: Prosody's own resolver library (lua-unbound and util.dns) in the
# server's image, in a container that lives for one query (ENGINE, the
# deployment's IMAGE).
#
#   prosody_query TYPE NAME [NAMESERVER]
#
# prints the records' data a line each, as dig +short does; exit 2 when no
# server answered.
prosody_query() {
    "$ENGINE" run --rm -e Q_TYPE="$1" -e Q_NAME="$2" -e Q_NS="${3:-}" --entrypoint lua "$(saved compose.env IMAGE)" -e '
        local lunbound = require "lunbound"
        local dns = require "prosody.util.dns"
        local t, name, ns = os.getenv("Q_TYPE"), os.getenv("Q_NAME"), os.getenv("Q_NS")
        if ns == "" then ns = nil end
        local function ask(ctx, qtype, qname)
            local r = ctx:resolve(qname, dns.types[qtype], 1)
            if not r or (r.rcode ~= 0 and r.rcode ~= 3) then os.exit(2) end
            local out = {}
            for i = 1, #r do
                local v = dns.parsers[qtype](r[i])
                if qtype == "TXT" then
                    local s = {}
                    for j = 1, #v do s[j] = "\"" .. v[j] .. "\"" end
                    v = table.concat(s, " ")
                elseif qtype == "SOA" then v = v.mname
                else v = tostring(v) end
                out[#out + 1] = v
            end
            return out
        end
        local ctx = lunbound.new({ async = false, resolvconf = true })
        if ns then
            local a = ask(ctx, "A", ns)[1]
            if not a then os.exit(2) end
            ctx = lunbound.new({ async = false, forward = a })
        end
        for _, v in ipairs(ask(ctx, t, name)) do print(v) end'
}
