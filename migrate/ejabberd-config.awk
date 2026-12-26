# Copyright (c) 2026 Another Foundation MTÜ
# SPDX-License-Identifier: MPL-2.0
#
# What export-ejabberd.sh needs of a configuration as `ejabberdctl
# dump_config` writes it (YAML in ejabberd's own hand: two spaces a level,
# includes and macros resolved): lines of KIND, DOMAIN, NAME, VALUE apart by
# tabs, on standard output.
#
#   host H                      a domain
#   store H MODULE WHERE        where MODULE keeps H's data: mnesia, sql, ldap, ...
#   auth H METHOD               one line each
#   sql H KEY VALUE             sql_type, sql_server, ... (the password too: for a pipe, not a file)
#   service H MODULE NAME       an address MODULE serves
#   module H MODULE             a module that is on
#   uploads H docroot|url X
#   blocked - N                 the configuration bans so many (acl: blocked)
#   component - NAME            an external component's name
function plain(s) {
    sub(/^ +/, "", s); sub(/ +$/, "", s)
    if (s ~ /^".*"$/) { s = substr(s, 2, length(s) - 2); gsub(/\\"/, "\"", s); gsub(/\\\\/, "\\", s) }
    return s
}
function out(a, b, c, d) { print a "\t" b "\t" c "\t" d }
# value(HOST, KEY): the host's own, else everybody's
function written(h) { return h in as ? as[h] : h }
function value(h, k) { h = written(h)
    return (("host_config\t" h "\t" k) in v) ? v["host_config\t" h "\t" k] : v[k] }
# its items, apart by \n (a scalar is one)
function items(p) { return (p in list) ? list[p] : (p in v) && v[p] != "[]" ? v[p] : "" }
function own(h, k) { h = written(h)
    return (("host_config\t" h "\t" k) in seen) ? "host_config\t" h "\t" k : k }

{
    match($0, /^ */); at = RLENGTH; s = substr($0, at + 1)
    if (s == "") next
    while (depth > 0 && column[depth] >= at) depth--
    path = depth ? name[depth] "\t" : ""
    if (s ~ /^- *$/) { item[path]++; column[++depth] = at; name[depth] = path item[path]; seen[name[depth]] = 1; next }
    if (s ~ /^- /) { p = name[depth]; list[p] = list[p] (list[p] == "" ? "" : "\n") plain(substr(s, 3)); next }
    if (s ~ /^"/) { i = match(s, /": */); key = substr(s, 2, i - 2); rest = substr(s, i + RLENGTH) }
    else { i = match(s, /:( |$)/); key = substr(s, 1, i - 1); rest = substr(s, i + 1) }
    p = path key; seen[p] = 1
    if (depth) kids[name[depth]] = kids[name[depth]] (kids[name[depth]] == "" ? "" : "\n") key
    if (plain(rest) != "") v[p] = plain(rest)
    column[++depth] = at; name[depth] = p
}

function one(h, m, p,    s, n, a, i, where, d) {
    out("module", h, m, "")
    d = value(h, "default_db"); if (d == "") d = "mnesia"
    where = ((p "\tdb_type") in v) ? v[p "\tdb_type"] : d
    if (m in keeps) out("store", h, m, where)
    if (m in label) {
        s = items(p "\thosts"); if (s == "") s = items(p "\thost"); if (s == "") s = label[m] ".@HOST@"
        n = split(s, a, "\n")
        for (i = 1; i <= n; i++) { gsub(/@HOST@/, h, a[i]); out("service", h, m, a[i]) }
    }
    if (m == "mod_http_upload") {
        s = v[p "\tdocroot"]; if (s == "") s = "@HOME@/upload"; gsub(/@HOST@/, h, s); out("uploads", h, "docroot", s)
        s = v[p "\tget_url"]; if (s == "") s = v[p "\tput_url"]; if (s == "") s = "https://@HOST@:5443/upload"; gsub(/@HOST@/, h, s); out("uploads", h, "url", s)
    }
}
END {
    nk = split("mod_roster mod_privacy mod_offline mod_last mod_private mod_vcard mod_muc mod_mam mod_pubsub mod_push mod_announce mod_shared_roster " \
        "mod_auth_fast mod_invites mod_mix mod_mix_pam mod_mqtt mod_tombstones mod_apush mod_client_access", a, " ")
    for (i = 1; i <= nk; i++) keeps[a[i]] = 1
    label["mod_muc"] = "conference"; label["mod_http_upload"] = "upload"; label["mod_pubsub"] = "pubsub"
    n = split("sql_type sql_server sql_port sql_database sql_username sql_password sql_ssl", sqlkey, " ")
    hosts = split(items("hosts"), host, "\n")
    for (x = 1; x <= hosts; x++) as[tolower(host[x])] = host[x]
    for (x = 1; x <= hosts; x++) {
        h = tolower(host[x])      # (ejabberd itself keeps its rows by the small letters)
        out("host", h, "", "")
        for (i = 1; i <= n; i++) if (value(h, sqlkey[i]) != "") out("sql", h, sqlkey[i], value(h, sqlkey[i]))
        s = items(own(h, "auth_method")); if (s == "") s = value(h, "default_db"); if (s == "") s = "mnesia"
        m = split(s, a, "\n"); for (i = 1; i <= m; i++) out("auth", h, a[i], "")
        p = own(h, "modules")
        m = split(kids[p], a, "\n"); for (i = 1; i <= m; i++) one(h, a[i], p "\t" a[i])
        p = "append_host_config\t" written(h) "\tmodules"
        m = split(kids[p], a, "\n"); for (i = 1; i <= m; i++) one(h, a[i], p "\t" a[i])
    }
    # who is kept out by the configuration alone
    s = items("acl\tblocked\tuser"); if (s == "") s = kids["acl\tblocked\tuser"]
    if (s != "") out("blocked", "-", split(s, a, "\n"), "")
    for (i = 1; ("listen\t" i) in seen; i++) if (v["listen\t" i "\tmodule"] == "ejabberd_service") {
        s = kids["listen\t" i "\thosts"]; m = split(s, a, "\n")
        if (m == 0) out("component", "-", "any name (one password for all)", "")
        for (j = 1; j <= m; j++) out("component", "-", a[j], "")
    }
}
