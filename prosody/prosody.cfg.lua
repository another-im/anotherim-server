-- anotherim-server's Prosody, as the image carries it at
-- /etc/prosody/prosody.cfg.lua: one file for every deployment with
-- SERVER=prosody. What differs between deployments is in the environment
-- (ENV_<NAME> here is the container's <NAME>), which `make env` writes into
-- state/<domain>/settings.env and prosody.env (prosody/env.sh):
--
--   XMPP_DOMAIN           the one virtual host
--   REGISTRATION          closed, restricted or open: who makes an account in
--                         an app; restricted by the ways of REGISTRATION_VIA:
--                         invite, captcha, lan (REGISTRATION_LAN's networks,
--                         never those of REGISTRATION_NOT_LAN nor of
--                         REGISTRATION_OWN, which entrypoint.sh finds)
--   REGISTRATION_INTERVAL seconds between two accounts of an address, or infinity
--   INVITES_ENABLED       1: every account may invite new accounts; 0: the
--                         admins alone
--   CAPTCHA_ENABLED       1: a proof of work for registrations and rooms, image: a
--                         picture of characters, 0: nothing; CAPTCHA_DIFFICULTY:
--                         that proof of work in hex digits (6)
--   UPLOAD_URL            where uploads are put and read: https://upload.<domain>/files/,
--                         the operator's TLS proxy to the plain HTTP port (5445)
--   SQL_HOST, SQL_PORT, SQL_DATABASE, SQL_USER, SQL_PASSWORD
--                         the PostgreSQL (its TLS, SQL_SSL=1, is libpq's
--                         PGSSLMODE, set by entrypoint.sh)
--   TURN_SECRET           shared with the TURN server beside (compose/prosody.yaml)
--   PUSH_SECRET           push.<domain>'s, apushd
--   APUSHD                0: no apushd of ours at push.<domain>; mod_apush is
--                         off, and push is mod_cloud_notify's alone, for
--                         whatever App Server takes the address (else 1)
--   MUX, TACKYGRAM, DELTAGRAM
--                         1: the component mux., telegram., delta.<domain>
--   GUESTS_ENABLED        1: the domain takes the rooms' guests (mod_guests)
--   GUESTS_DIFFICULTY     their proof of work in hex digits, 0 none, auto as CAPTCHA_DIFFICULTY
--   PUBLIC_IP             the bytestreams proxy's address
--   MUX_SECRET, TELEGRAM_SECRET, DELTA_SECRET, MATRIX_SECRET, SSO_SECRET
--                         their secrets, each its own
--   ROOMS                 mux: the group rooms' component is conference.<domain>
--                         and Prosody's own rooms are not there (make env
--                         writes the line when ROOMS is not muc)
--   UPLOAD_QUOTA, MESSAGE_QUOTA
--                         an account's quotas in bytes, or unlimited (make env
--                         names both; without them 1 GiB and 128 MiB, as up
--                         to 202612.2)
--   SSO                   1: one sign-on (components/sso): the component sso.<domain>
--                         makes and shuts accounts, and nobody registers
--   UPLOAD_DELETE         0: people cannot delete files they uploaded
--   UPLOAD_STORE          s3: the files' content is in a store, and Prosody
--                         gives none out itself (docs/uploads.md)
--   FEDERATION            off: no federation (make env writes the line when
--                         FEDERATION is not on); else with every server
--
-- Beside ejabberd/ejabberd.yml, which this follows wherever Prosody can;
-- where it cannot, docs/servers.md says so.

local domain = ENV_XMPP_DOMAIN

-- UPLOAD_URL's parts: https://host[:port] and /path
local upload_origin, upload_path = ENV_UPLOAD_URL:match("^(https?://[^/]+)(.-)/*$")
local upload_host = upload_origin:match("^https?://([^:]+)")

-- No admin by name: a name could be registered by whoever holds an
-- invitation. `prosodyctl shell invite create_account --admin ann@<domain>`
-- (docs/prosody.md) makes one by role.
admins = { }

-- The names no invitation registers (mod_block_registrations, a community
-- module): those of a role, of the server's own voice and of its services,
-- and what looks like one (its mapping of look-alike letters). The list is
-- the repository's file reserved-names, which tests/component.sh holds
-- this one to; a deployment with a list of its own
-- (state/<domain>/reserved-names) has it in RESERVED_NAMES from make env.
-- prosodyctl makes such an account, since it asks nobody.
local reserved = { }
for name in (ENV_RESERVED_NAMES or [[
	abuse noc security postmaster hostmaster webmaster usenet news uucp ftp www
	info marketing sales support tech.support mailer-daemon mailerdaemon mail
	email smtp imap pop pop3 noreply no-reply donotreply bounce bounces dmarc
	dkim spf autoconfig autodiscover mta-sts root sys system sysadmin sysop
	sysadm adm admin admins administrator administrators superuser sudo daemon
	nobody operator owner hostadmin netadmin devops ops backup monitoring
	server service services localhost guest guests anonymous user users test
	null undefined none staff team moderator mod moderators mods official help
	helpdesk billing payment payments legal privacy contact feedback account
	accounts register registration login password verify verification bot bots
	api oauth push notify notifications xmpp jabber ejabberd prosody openfire
	conference muc pubsub upload proxy turn stun telegram matrix deltachat irc
	sip]]):gmatch("%S+") do
	reserved[#reserved + 1] = name
end
block_registrations_users = reserved

pidfile = "/run/prosody/prosody.pid"
log = { { levels = { min = "info" }, to = "console" } }
plugin_paths = { "/usr/local/lib/prosody/modules" }

---- Storage: PostgreSQL for everything but the uploaded files
storage = "sql"
sql = {
	driver = "PostgreSQL";
	host = ENV_SQL_HOST;
	port = Lua.tonumber(ENV_SQL_PORT);
	-- LuaDBI hands this to libpq as the database's name, and libpq takes a whole connection string there. Prosody waits for
	-- each query and does nothing else meanwhile: when PostgreSQL's host is gone without a word, that was a quarter of an
	-- hour, by the kernel's own patience. What is sent and not taken for 15 s, or a connection that is silent and does not
	-- answer the kernel's question, ends it now; mod_sql_away has the rest
	database = "dbname="..ENV_SQL_DATABASE.." tcp_user_timeout=15000 keepalives_idle=10 keepalives_interval=5 keepalives_count=3";
	username = ENV_SQL_USER;
	password = ENV_SQL_PASSWORD;
}

---- Certificates: what entrypoint.sh found in /certs, a pair of files a
-- certificate; it signals Prosody when they change
certificates = "/run/prosody/certs"

---- Login: SCRAM-SHA-256 with channel binding, and FAST's tokens
-- (mod_sasl2_fast), over TLS only. One hash is kept, no password: so
-- SCRAM-SHA-1, which every client knows, cannot be offered beside it, and
-- PLAIN is there for clients that do not know SCRAM-SHA-256 (Dino 0.5), as
-- on a stock Prosody. Such a client's password passes through the server at
-- its login, inside TLS; never before TLS (c2s_require_encryption, and
-- insecure_sasl_mechanisms' default). OAUTHBEARER would
-- come with mod_tokenauth (mod_client_management loads it); nothing here
-- issues such tokens.
authentication = "internal_hashed"
password_hash = "SHA-256"
disable_sasl_mechanisms = { "LOGIN"; "DIGEST-MD5"; "SCRAM-SHA-1"; "SCRAM-SHA-1-PLUS"; "OAUTHBEARER" }
c2s_require_encryption = true
c2s_ports = { 5222 }
c2s_direct_tls_ports = { 5223 }
c2s_timeout = 120

---- Federation: TLS and a certificate that is valid for the name. With
-- FEDERATION=off (make env) there is none: no listener, and mod_s2s, which
-- Prosody loads by itself, is not loaded on any host, so nothing goes out
-- either (the components' hosts included).
local federation = ENV_FEDERATION ~= "off"
s2s_ports = federation and { 5269 } or { }
-- (a list of its own, set once: an option that is read back is a stand-in, and
-- what is put into that is lost without a word)
local disabled = federation and { } or { "s2s"; "s2s_bidi"; "dialback" }
-- closed: what makes accounts is not there at all, whatever becomes of mod_registration.
-- With one sign-on (SSO=1) accounts are the company's to give and to take: nobody
-- invites, or changes a password in a client, either
if ENV_REGISTRATION == "closed" or ENV_SSO == "1" then
	for _, name in ipairs { "register_ibr"; "invites_register" } do disabled[#disabled + 1] = name end
end
if ENV_SSO == "1" then
	for _, name in ipairs { "registration"; "register_limits"; "user_account_management"; "invites"; "invites_adhoc"; "block_registrations" } do
		disabled[#disabled + 1] = name
	end
end
modules_disabled = disabled
s2s_require_encryption = true
s2s_secure_auth = true

---- Limits: bytes a second of one connection (kb is 1000; mod_limits has no
-- burst on a connection of net.server's epoll, so none is given), the size of
-- a stanza. A new device sends about 50 kB, its OMEMO keys among them, before
-- the others know it: at 10kb/s that took five seconds, in which nobody wrote
-- to it readably
limits = {
	c2s = { rate = "50kb/s" };
	s2sin = { rate = "100kb/s" };
}
c2s_stanza_size_limit = 262144
s2s_stanza_size_limit = 524288
-- A message's size and structure (mod_message_bounds, ours): one past a bound
-- is refused to its sender with <policy-violation/> (the two limits above are
-- for every stanza and end the stream); 0 is no limit (docs/settings.md)
message_max_size = 262144
message_max_elements = 4096
message_max_depth = 64
-- A connection silent for four minutes is asked for an acknowledgement
-- (XEP-0198; others get a space, a WebSocket a ping), and closed when it is
-- as silent four minutes more
network_settings = { read_timeout = 240 }

---- Components (XEP-0114), on the loopback, or where COMPONENT_LISTEN says
-- (compose/prosody.yaml: every address of the container). The seven ports are the
-- ones ejabberd's listeners have, so that a component's settings are the
-- same on both servers; Prosody knows a component by its name and secret,
-- on any of them, and lets it send from its own name alone.
component_ports = { 5347; 5348; 5350; 5351; 5352; 5353; 5354 }
component_interfaces = { ENV_COMPONENT_LISTEN or "127.0.0.1" }

proxy65_ports = { 7777 }

---- HTTP: 5443 with the domain's certificate (the WebSocket, host-meta,
-- uploads, the proof of work's page), 5445 plain, for the operator's TLS proxy to the uploads
https_ports = { 5443 }
http_ports = { 5445 }
-- not the loopback alone, Prosody's default for it: compose publishes it on
-- the host's
http_interfaces = { "*"; "::" }
http_paths = { websocket = "/websocket" }
-- A body larger than this is written to the disk as it comes. Prosody's 10 MiB
-- keeps a smaller upload in memory and looks at its token once it is whole,
-- so that one that takes more than ten minutes would be refused at its end
http_max_content_size = 16384
http_max_buffer_size = 1048576
http_external_url = "https://"..domain..":5443/"

modules_enabled = {
	-- Prosody's own
	"disco"; "roster"; "saslauth"; "tls"; "s2s_bidi"; "dialback"; "limits"; "admin_shell";
	"blocklist"; "bookmarks"; "carbons"; "csi_simple"; "lastactivity"; "mam"; "offline";
	"pep"; "ping"; "private"; "smacks"; "time"; "vcard4"; "vcard_legacy"; "version";
	"http"; "websocket"; "http_altconnect"; "turn_external";
	-- accounts: XEP-0077, invitations (XEP-0401, XEP-0445), a
	-- deleted account's name never registered again
	"register_ibr"; "register_limits"; "registration"; "user_account_management"; "tombstones"; "tombstones_stored";
	"invites"; "invites_adhoc"; "invites_register"; "block_registrations";
	-- XEP-0357 push, and another.im's decisions and sealed summaries (ours)
	"cloud_notify"; "apush";
	-- community modules (prosody/upstream.txt): XEP-0388 SASL2, XEP-0386
	-- Bind 2, XEP-0198 inline, XEP-0484 FAST, XEP-0494 client access
	"sasl2"; "sasl2_bind2"; "sasl2_sm"; "sasl2_fast"; "client_management";
	-- ours: a token's session may not change the password; a login begun
	-- before a password change ends with it; what goes wrong while
	-- PostgreSQL is away; a storage quota
	-- per account; the bytestreams proxy's last block; a limit on a message;
	-- what waits for somebody kept in the archive alone
	-- (each file says why)
	"token_session"; "password_fence"; "sql_away"; "account_quota"; "upload_quota"; "proxy65_flush"; "message_bounds"; "offline_archived";
}

---- Registration (mod_registration, ours): closed, open, or by the ways of
-- REGISTRATION_VIA. Prosody's own switch stays on "by invitation only": what
-- the module lets in counts as invited, and without it nobody else comes in
local function words(s) local list = { } for w in (s or ""):gmatch("%S+") do list[#list + 1] = w end return list end
allow_registration = true
registration_invite_only = true
registration_open = ENV_REGISTRATION == "open"
registration_via = ENV_REGISTRATION == "closed" and { } or words(ENV_REGISTRATION_VIA or "invite")
registration_interval = ENV_REGISTRATION_INTERVAL ~= "infinity" and Lua.tonumber(ENV_REGISTRATION_INTERVAL or 600) or 0
registration_lan = words(ENV_REGISTRATION_LAN)
registration_not_lan = words(ENV_REGISTRATION_NOT_LAN)
registration_own_networks = ENV_REGISTRATION_OWN and words(ENV_REGISTRATION_OWN)
captcha_pow = Lua.tonumber(ENV_CAPTCHA_DIFFICULTY or 6)
captcha_image = ENV_CAPTCHA_ENABLED == "image"
allow_user_invites = ENV_INVITES_ENABLED == "1"
allow_contact_invites = true

---- Archives: kept until deleted or, past the account's quota, the oldest
-- first (mod_account_quota)
archive_expires_after = "never"
default_archive_policy = true
max_archive_query_results = 250

---- An account's quotas, unless it was given its own (quota.sh; prosodyctl
-- shell quota): the archive and the rest, and the files it sent
account_quota = ENV_ACCOUNT_QUOTA or ENV_MESSAGE_QUOTA or "134217728" -- ACCOUNT_QUOTA: a small one in tests alone
upload_quota = ENV_UPLOAD_QUOTA or "1073741824"

pep_max_items = 10000

-- mod_tombstones_stored, when a deleted account's name is freed: these keep things by the address and do not all hear of a
-- deletion. free-name.sh ends them first
if ENV_MUX == "1" or ENV_TACKYGRAM == "1" or ENV_DELTAGRAM == "1" then
	tombstones_parts = "MUX, the Telegram gateway or mail"
end

-- mod_apush decides the pushes of another.im's apps; off, it only keeps
-- their registrations
apush_enabled = ENV_APUSHD ~= "0"
---- A dropped session is held for resumption five minutes, one with push
-- enabled a day, five minutes again from its first push
smacks_hibernation_time = 300
push_max_hibernation_timeout = 86400

---- STUN and TURN: the server beside (XEP-0215, credentials for a day)
turn_external_host = domain
turn_external_port = 3478
turn_external_tcp = true
turn_external_secret = ENV_TURN_SECRET

---- XEP-0356 (mod_privilege, a community module): what a gateway may do for
-- this domain's users, by its name alone: read and write their rosters, and
-- send iqs of pubsub as them (bookmarks); the Telegram one messages and iqs of the
-- blocklist too. Of pubsub each gets the nodes it needs, by name
-- (patches/prosody-modules/02-privilege-nodes.patch), never all of it: that would be
-- everybody's OMEMO device lists too. The Delta Chat one also publishes the
-- OpenPGP public key it holds for a user (XEP-0373): the list of keys, and
-- each key in a node named after its fingerprint. The Telegram one may also
-- raise max_items and persist_items of the bookmarks node (pubsub#owner, by node).
-- Loaded only with a gateway.
local xmlns_pubsub, with_gateway = "http://jabber.org/protocol/pubsub", false
local gateways, uploaders = { }, { }
if ENV_TACKYGRAM == "1" then
	gateways["telegram."..domain] = { roster = "both"; message = "outgoing";
		iq = { [xmlns_pubsub] = { nodes = { ["urn:xmpp:bookmarks:1"] = "both" } };
			["http://jabber.org/protocol/pubsub#owner"] = { nodes = { ["urn:xmpp:bookmarks:1"] = "both" } };
			["urn:xmpp:blocking"] = "both" } }
	uploaders[#uploaders + 1] = "telegram."..domain
	with_gateway = true
end
if ENV_DELTAGRAM == "1" then
	gateways["delta."..domain] = { roster = "both";
		iq = { [xmlns_pubsub] = { nodes = { ["urn:xmpp:bookmarks:1"] = "both";
			["urn:xmpp:openpgp:0:public-keys"] = "set"; ["urn:xmpp:openpgp:0:public-keys:*"] = "set" } } } }
	uploaders[#uploaders + 1] = "delta."..domain
	with_gateway = true
end

local rooms_mux = ENV_ROOMS == "mux"
local with_parts = { }
if with_gateway then with_parts[#with_parts + 1] = "privilege" end
-- (a state from before GUESTS_ENABLED: with MUX)
if (ENV_GUESTS_ENABLED or ENV_MUX) == "1" then with_parts[#with_parts + 1] = "guests" end
-- the proof of work or the picture and its page, https://<domain>:5443/captcha/<id> (ours):
-- for the registration, and for Prosody's own rooms whose owner wants it
local with_captcha = ENV_CAPTCHA_ENABLED ~= "0"
if with_captcha then with_parts[#with_parts + 1] = "captcha_pow" end
if ENV_SSO == "1" then with_parts[#with_parts + 1] = "admin_adhoc" end

VirtualHost (domain)
	modules_enabled = with_parts
	-- anonymous logins for the group rooms' guests (mod_guests)
	guests_services = rooms_mux and { "conference."..domain } or { "conference."..domain; "mux."..domain }
	-- auto: the registration's number, also with CAPTCHA_ENABLED=0
	guests_pow = Lua.tonumber(ENV_GUESTS_DIFFICULTY or ENV_ANONYMOUS_POW) or Lua.tonumber(ENV_CAPTCHA_DIFFICULTY) or 6
	privileged_entities = gateways
	-- one sign-on's connector makes, shuts and opens this domain's accounts by
	-- XEP-0133's commands: it is this host's admin, and no operator
	admins = ENV_SSO == "1" and { "sso."..domain } or { }

-- The rooms, conference.<domain>: Prosody's own, or with ROOMS=mux (make
-- env) the group rooms' component under that name, with its secret, and no
-- muc of Prosody's.
if rooms_mux then
	Component ("conference."..domain)
		component_secret = ENV_MUX_SECRET
else
	Component ("conference."..domain) "muc"
		name = "Rooms"
		modules_enabled = { "muc_mam"; "muc_moderation"; "sql_away"; "muc_sub"; "muc_account_gone"; with_captcha and "muc_captcha" or nil }
		restrict_room_creation = "local"
		muc_room_default_persistent = true
		-- a new room takes others at once, as ejabberd's, not once it is configured
		muc_room_locking = false
		muc_log_expires_after = "never"
		max_archive_query_results = 250
end

Component ("upload."..domain) "http_file_share"
	name = "Uploads"
	http_host = upload_host
	http_external_url = upload_origin.."/"
	http_paths = { file_share = upload_path ~= "" and upload_path or "/" }
	http_file_share_size_limit = 104857600
	-- what an account may store (upload_quota above): a slot past it is
	-- refused, no file is deleted. In place of Prosody's quota of a day, which
	-- would stop an account whose own limit is larger, and so is out of reach
	-- (mod_upload_quota). mod_upload_delete: people delete files they uploaded,
	-- as proposed for XEP-0363 (xsf/xeps 1584)
	modules_enabled = { "upload_quota", "upload_content", ENV_UPLOAD_DELETE ~= "0" and "upload_delete" or nil }
	-- with UPLOAD_STORE=s3 another program gives the files out, and Prosody none (mod_upload_content)
	upload_downloads = ENV_UPLOAD_STORE ~= "s3"
	http_file_share_daily_quota = 9007199254740991
	http_file_share_expires_after = "never"
	http_file_share_access = uploaders

-- XEP-0065 bytestreams, the relay of file transfers whose two clients
-- cannot connect to each other, for the accounts, by address: no DNS name
Component ("proxy."..domain) "proxy65"
	proxy65_address = ENV_PUBLIC_IP

-- the sticker catalogue (docs/uploads.md): nodes made by the admins
Component ("pubsub."..domain) "pubsub"
	name = "Publish-subscribe"
	pubsub_max_items = 10000

-- apushd, the push App Server
Component ("push."..domain)
	component_secret = ENV_PUSH_SECRET
	-- for this server's accounts alone: closed to other servers
	modules_enabled = { "push_fence" }

if ENV_MUX == "1" and not rooms_mux then
	Component ("mux."..domain)
		component_secret = ENV_MUX_SECRET
end

if ENV_TACKYGRAM == "1" then
	Component ("telegram."..domain)
		component_secret = ENV_TELEGRAM_SECRET
		modules_enabled = { "privilege" }
end

if ENV_DELTAGRAM == "1" then
	Component ("delta."..domain)
		component_secret = ENV_DELTA_SECRET
		modules_enabled = { "privilege" }
	-- deltagram 0.1's second name, ordinary mail: granted nothing
	if ENV_EMAIL_SECRET then
		Component ("email."..domain)
			component_secret = ENV_EMAIL_SECRET
	end
end

-- the Matrix gateway, matrigram: a plain component, no privilege
if ENV_MATRIGRAM == "1" then
	Component ("matrix."..domain)
		component_secret = ENV_MATRIX_SECRET
end

-- the telephone, FreeSWITCH with mod_jingle: a plain component, no privilege
if ENV_SIP == "1" then
	Component ("sip."..domain)
		component_secret = ENV_SIP_SECRET
end
-- one sign-on's connector
if ENV_SSO == "1" then
	Component ("sso."..domain)
		component_secret = ENV_SSO_SECRET
end
