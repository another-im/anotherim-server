/* Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0 */
/*
 * jingle_xmpp.c -- the component's connection and everything that is
 * answered on it: XEP-0114, 0030, 0115, 0199, 0100 (jabber:iq:gateway),
 * presence of the numbers, 0353 and the 0166 requests of the calls.
 */
#include <limits.h>
#include <netdb.h>
#include <openssl/evp.h>
#include <sys/stat.h>
#include "mod_jingle.h"

#define NS_INFO    "http://jabber.org/protocol/disco#info"
#define NS_ITEMS   "http://jabber.org/protocol/disco#items"
#define NS_CAPS    "http://jabber.org/protocol/caps"
#define NS_PING    "urn:xmpp:ping"
#define NS_GATEWAY "jabber:iq:gateway"
#define NS_ERRORS  "urn:xmpp:jingle:errors:1"
#define CAPS_NODE  "https://dev.another.im/another-im/anotherim-server"
#define NAME       "Telephone"

/* in the order XEP-0115 hashes them (i;octet) */
static const char *const features[] = {
	NS_CAPS, NS_INFO, JSDP_NS_JMI, JSDP_NS_JINGLE, JSDP_NS_DTLS, JSDP_NS_GROUPING, JSDP_NS_RTP, "urn:xmpp:jingle:apps:rtp:audio",
	JSDP_NS_SSMA, JSDP_NS_ICE_UDP, NS_PING, NULL
};
static const char *const gateway_features[] = { NS_INFO, NS_ITEMS, NS_GATEWAY, NS_PING, NULL };

/* more than FreeSWITCH lets run (max-sessions in freeswitch.xml) */
#define CALLS_MAX 1000
/* the server has so long to take the connection and the secret */
#define CONNECT_SECONDS 10
/* it is asked for a sign of life this often, and is gone after so long without one */
#define PING_SECONDS 10
#define SILENT_SECONDS 30

static time_t heard;		/* anything from the server */

/* ---- small things ---- */

const char *jingle_shown(const char *s, char *buf, size_t len)
{
	size_t i;
	if (len > 81) len = 81;
	for (i = 0; s && s[i] && i + 1 < len; i++) buf[i] = s[i] > ' ' && s[i] < 0x7f ? s[i] : '?';
	buf[i] = '\0';
	return buf;
}

void jingle_queue(xmpp_stanza_t *st)
{
	if (switch_queue_trypush(jingle.queue, st) != SWITCH_STATUS_SUCCESS) {
		switch_log_printf(SWITCH_CHANNEL_LOG, SWITCH_LOG_ERROR, "a thousand stanzas wait for the server: one is dropped\n");
		xmpp_stanza_release(st);
	}
}

/*
 * A server that is gone without a word takes what is sent to it for half a
 * minute more, and nobody has it. The ends of calls are kept until the server
 * has answered a ping sent behind them; after a new connection what is left is
 * sent once more, or a device would ring on, or stand in a call that is over.
 * (One that has it already answers with an error, which ends nothing.)
 */
#define KEPT_MAX 256
static struct { unsigned long after; xmpp_stanza_t *st; } kept[KEPT_MAX];	/* after: how many pings went before it */
static int nkept;
static unsigned long pings;
#define PING_ID "ping-"

static int ends_a_call(xmpp_stanza_t *st)
{
	xmpp_stanza_t *e = xmpp_stanza_get_child_by_ns(st, JSDP_NS_JINGLE);
	const char *action = e ? xmpp_stanza_get_attribute(e, "action") : NULL, *name;
	if (action) return !strcmp(action, "session-terminate");
	e = xmpp_stanza_get_child_by_ns(st, JSDP_NS_JMI);
	name = e ? xmpp_stanza_get_name(e) : NULL;
	return name && (!strcmp(name, "retract") || !strcmp(name, "reject"));
}

/* the server has had all that was sent before the ping of this number */
static void kept_drop(unsigned long ping)
{
	int i, n = 0;
	for (i = 0; i < nkept; i++) {
		if (kept[i].after < ping) xmpp_stanza_release(kept[i].st);
		else kept[n++] = kept[i];
	}
	nkept = n;
}

/* on the connection's own thread */
static void send_now(xmpp_stanza_t *st)
{
	xmpp_send(jingle.conn, st);
	if (ends_a_call(st) && nkept < KEPT_MAX) {
		kept[nkept].after = pings;
		kept[nkept++].st = st;
	} else {
		xmpp_stanza_release(st);
	}
}

static void kept_again(void)
{
	int i;
	for (i = 0; i < nkept; i++) {
		xmpp_send(jingle.conn, kept[i].st);
		kept[i].after = pings;
	}
	if (nkept) switch_log_printf(SWITCH_CHANNEL_LOG, SWITCH_LOG_NOTICE, "%d ends of calls sent once more\n", nkept);
}

static xmpp_stanza_t *reply(xmpp_stanza_t *iq, const char *type)
{
	xmpp_stanza_t *r = xmpp_iq_new(jingle.ctx, type, xmpp_stanza_get_id(iq));
	xmpp_stanza_set_to(r, xmpp_stanza_get_from(iq));
	xmpp_stanza_set_from(r, xmpp_stanza_get_to(iq));
	return r;
}

static void result(xmpp_stanza_t *iq, xmpp_stanza_t *payload)
{
	xmpp_stanza_t *r = reply(iq, "result");
	if (payload) jsdp_add(r, payload);
	send_now(r);
}

static void error(xmpp_stanza_t *iq, const char *type, const char *condition, const char *jingle_condition)
{
	xmpp_stanza_t *r = reply(iq, "error"), *e = jsdp_el(jingle.ctx, "error", NULL);
	xmpp_stanza_set_attribute(e, "type", type);
	jsdp_add(e, jsdp_el(jingle.ctx, condition, "urn:ietf:params:xml:ns:xmpp-stanzas"));
	if (jingle_condition) jsdp_add(e, jsdp_el(jingle.ctx, jingle_condition, NS_ERRORS));
	jsdp_add(r, e);
	send_now(r);
}

/* 0 when the address is too long for its place: then it is nobody's */
static int bare(const char *jid, char *out, size_t len)
{
	size_t n = jid ? strcspn(jid, "/") : 0;
	if (!n || n >= len) return 0;
	memcpy(out, jid, n);
	out[n] = '\0';
	return 1;
}

/* the part before @, "" for the component itself */
static int node(const char *jid, char *out, size_t len)
{
	const char *at = jid ? strchr(jid, '@') : NULL;
	size_t n = at ? (size_t) (at - jid) : 0;
	if (n >= len) return 0;
	memcpy(out, jid ? jid : "", n);
	out[n] = '\0';
	return 1;
}

/* an address with its resource, ours when it has none. 0: it does not fit, and is never cut */
static int full(const char *jid, char *out, size_t len)
{
	return (size_t) snprintf(out, len, "%s%s", jid, strchr(jid, '/') ? "" : "/" JINGLE_RESOURCE) < len;
}

static int of_ours(const char *address)
{
	const char *at = strchr(address, '@');
	return at && !strcmp(at + 1, jingle.users);
}

/* ---- to the peers ---- */

void jingle_send(call_t *c, xmpp_stanza_t *element)
{
	const char *action = xmpp_stanza_get_attribute(element, "action");
	char id[SWITCH_UUID_FORMATTED_LENGTH + 48];
	xmpp_stanza_t *iq;

	switch_mutex_lock(c->mutex);
	/* request_failed reads it: whose, what, and a number to tell one from the next */
	snprintf(id, sizeof(id), "%s:%s:%u", switch_core_session_get_uuid(c->session), action ? action : "", ++c->seq);
	iq = xmpp_iq_new(jingle.ctx, "set", id);
	xmpp_stanza_set_from(iq, c->ours);
	xmpp_stanza_set_to(iq, c->peer);
	switch_mutex_unlock(c->mutex);
	jsdp_add(iq, element);
	jingle_queue(iq);
}

static xmpp_stanza_t *jmi(const char *from, const char *to, const char *action, const char *sid, xmpp_stanza_t *inside)
{
	xmpp_stanza_t *m = xmpp_message_new(jingle.ctx, "chat", to, NULL), *a = jsdp_el(jingle.ctx, action, JSDP_NS_JMI);
	char id[JSDP_SID_MAX + 32];
	snprintf(id, sizeof(id), "%s-%s", action, sid);
	xmpp_stanza_set_id(m, id);
	xmpp_stanza_set_from(m, from);
	xmpp_stanza_set_id(a, sid);
	if (inside) jsdp_add(a, inside);
	jsdp_add(m, a);
	jsdp_add(m, jsdp_el(jingle.ctx, "store", JSDP_NS_HINTS));
	return m;
}

void jingle_jmi(call_t *c, const char *action)
{
	xmpp_stanza_t *d = NULL;
	if (!strcmp(action, "propose")) {
		d = jsdp_el(jingle.ctx, "description", JSDP_NS_RTP);
		xmpp_stanza_set_attribute(d, "media", "audio");
	}
	jingle_queue(jmi(c->ours, *c->peer ? c->peer : c->bare, action, c->sid, d));
}

void jingle_tell(const char *ours, const char *to, const char *words)
{
	char id[SWITCH_UUID_FORMATTED_LENGTH + 1], from[1100];
	xmpp_stanza_t *m;

	if (zstr(words) || !bare(ours, from, sizeof(from))) return;
	switch_uuid_str(id, sizeof(id));
	m = xmpp_message_new(jingle.ctx, "chat", to, id);
	xmpp_stanza_set_from(m, from);
	xmpp_message_set_body(m, words);
	jingle_queue(m);
}

/* ---- disco and caps ---- */

/* XEP-0115 5.1, for a number */
void jingle_caps(void)
{
	char text[2048];
	unsigned char md[EVP_MAX_MD_SIZE];
	unsigned int n = 0;
	size_t len = (size_t) snprintf(text, sizeof(text), "client/phone//" NAME "<");
	int i;
	for (i = 0; features[i]; i++) len += (size_t) snprintf(text + len, sizeof(text) - len, "%s<", features[i]);
	EVP_Digest(text, len, md, &n, EVP_sha1(), NULL);
	EVP_EncodeBlock((unsigned char *) jingle.caps, md, (int) n);
}

static void disco_info(xmpp_stanza_t *iq, int gateway)
{
	xmpp_stanza_t *q = jsdp_el(jingle.ctx, "query", NS_INFO), *x = jsdp_el(jingle.ctx, "identity", NULL);
	const char *asked = xmpp_stanza_get_attribute(xmpp_stanza_get_child_by_ns(iq, NS_INFO), "node");
	const char *const *f = gateway ? gateway_features : features;

	if (asked) xmpp_stanza_set_attribute(q, "node", asked);
	/* gateway/pstn is what Cheogram's app looks for, to offer a dial pad */
	xmpp_stanza_set_attribute(x, "category", gateway ? "gateway" : "client");
	xmpp_stanza_set_attribute(x, "type", gateway ? "pstn" : "phone");
	xmpp_stanza_set_attribute(x, "name", NAME);
	jsdp_add(q, x);
	for (; *f; f++) {
		x = jsdp_el(jingle.ctx, "feature", NULL);
		xmpp_stanza_set_attribute(x, "var", *f);
		jsdp_add(q, x);
	}
	result(iq, q);
}

/* jabber:iq:gateway: a number typed in becomes an address */
static void gateway_query(xmpp_stanza_t *iq, int set)
{
	xmpp_stanza_t *q = xmpp_stanza_get_child_by_ns(iq, NS_GATEWAY), *p, *r;
	char number[NUMBER_MAX], jid[512], *t = NULL;
	int ok;

	if (!set) {
		r = jsdp_el(jingle.ctx, "query", NS_GATEWAY);
		jsdp_add(r, jsdp_el_text(jingle.ctx, "desc", NULL, "The number in its international form, such as +37251234567"));
		jsdp_add(r, jsdp_el_text(jingle.ctx, "prompt", NULL, "Telephone number"));
		result(iq, r);
		return;
	}
	if ((p = xmpp_stanza_get_child_by_name(q, "prompt"))) t = xmpp_stanza_get_text(p);
	ok = number_dialled(t, number, sizeof(number));
	if (t) xmpp_free(jingle.ctx, t);
	if (!ok) { error(iq, "modify", "not-acceptable", NULL); return; }
	snprintf(jid, sizeof(jid), "%s@%s", number, jingle.domain);
	r = jsdp_el(jingle.ctx, "query", NS_GATEWAY);
	jsdp_add(r, jsdp_el_text(jingle.ctx, "jid", NULL, jid));
	result(iq, r);
}

/* ---- Jingle ---- */

/* the refusal of a call that has no channel: ended, and said why */
static void refuse(const char *ours, const char *from, const char *person, const char *sid, people_verdict_t v)
{
	xmpp_stanza_t *q = xmpp_iq_new(jingle.ctx, "set", "refused");
	xmpp_stanza_set_from(q, ours);
	xmpp_stanza_set_to(q, from);
	jsdp_add(q, jsdp_terminate(jingle.ctx, sid, v == PEOPLE_BUSY ? "busy" : "decline", people_words(v)));
	send_now(q);
	jingle_tell(ours, person, people_words(v));
}

static void log_refused(const char *person, const char *number, people_verdict_t v)
{
	char a[96], b[32], range[NUMBER_MAX];
	int costly = v == PEOPLE_COSTLY;
	switch_log_printf(SWITCH_CHANNEL_LOG, SWITCH_LOG_NOTICE, "%s may not call %s: %s%s%s\n", jingle_shown(person, a, sizeof(a)),
		number_short(number, b, sizeof(b)), people_words(v), costly ? " Their line would have to name " : "", costly ? number_range(number, range, sizeof(range)) : "");
}

static void initiate(xmpp_stanza_t *iq, const char *from, const char *person, jsdp_t *j)
{
	const char *to = xmpp_stanza_get_to(iq), *missing;
	char dialled[256], ours[1100];
	people_verdict_t v;
	call_t *c;

	if (!node(to, dialled, sizeof(dialled))) *dialled = '\0';
	if (!full(to, ours, sizeof(ours))) {
		error(iq, "cancel", "item-not-found", NULL);
	} else if ((c = call_get(person, j->sid))) {
		call_put(c);
		error(iq, "cancel", "conflict", NULL);
	} else if ((missing = jsdp_incomplete(j))) {
		char a[96];
		switch_log_printf(SWITCH_CHANNEL_LOG, SWITCH_LOG_NOTICE, "%s: a call without %s\n", jingle_shown(person, a, sizeof(a)), missing + 3);
		error(iq, "cancel", "bad-request", j->has_audio ? NULL : "unsupported-applications");
	} else if ((v = people_may_call(jingle.people, person, dialled, time(NULL))) != PEOPLE_OK) {
		log_refused(person, dialled, v);
		result(iq, NULL);
		refuse(ours, from, person, j->sid, v);
	} else {
		char number[NUMBER_MAX];
		number_normal(dialled, number, sizeof(number));
		result(iq, NULL);
		if (call_new_inbound(from, ours, number, j) == SWITCH_STATUS_SUCCESS) return;	/* j is the channel's */
		refuse(ours, from, person, j->sid, PEOPLE_BUSY);
	}
	free(j);
}

/* of a call that is there, from its own device */
static void within(xmpp_stanza_t *iq, call_t *c, jsdp_t *j)
{
	if (!strcmp(j->action, "session-accept")) {
		const char *missing = jsdp_incomplete(j);
		if (!call_has(c, CALL_OUTBOUND) || !call_has(c, CALL_INITIATED) || c->remote) {
			error(iq, "wait", "unexpected-request", "out-of-order");
		} else if (missing) {
			error(iq, "cancel", "bad-request", NULL);
			call_hangup(c, SWITCH_CAUSE_INCOMPATIBLE_DESTINATION, NULL);
		} else {
			switch_mutex_lock(c->mutex);
			c->remote = j;
			switch_mutex_unlock(c->mutex);
			result(iq, NULL);
			if (jsdp_candidates(j, jingle_family())) {
				call_accepted(c);
			} else {
				/* the candidates come in a transport-info of their own; the tick ends the wait */
				c->accept_until = time(NULL) + 4;
				call_set(c, CALL_ACCEPT_WAITS);
			}
			return;		/* j is the call's */
		}
	} else if (!strcmp(j->action, "session-terminate")) {
		switch_call_cause_t cause = jingle_reason_to_cause(j->reason);
		if (cause == SWITCH_CAUSE_NORMAL_CLEARING && !call_has(c, CALL_ANSWERED))
			cause = call_has(c, CALL_OUTBOUND) ? SWITCH_CAUSE_CALL_REJECTED : SWITCH_CAUSE_ORIGINATOR_CANCEL;
		result(iq, NULL);
		call_set(c, CALL_ENDED_BY_PEER);
		call_hangup(c, cause, NULL);
	} else if (!strcmp(j->action, "transport-info")) {
		int ready;
		switch_mutex_lock(c->mutex);
		ready = c->remote && jsdp_merge(c->remote, j) && jsdp_candidates(c->remote, jingle_family());
		switch_mutex_unlock(c->mutex);
		result(iq, NULL);
		if (ready && call_take(c, CALL_ACCEPT_WAITS)) call_accepted(c);
	} else if (!strcmp(j->action, "session-info")) {
		result(iq, NULL);
		if (!strcmp(j->info, "ringing")) call_set(c, CALL_RANG);
	} else {
		/* no second content, no other transport, no ICE restart */
		error(iq, "cancel", "feature-not-implemented", NULL);
	}
	free(j);
}

static void jingle_request(xmpp_stanza_t *iq, xmpp_stanza_t *element, const char *from, const char *person)
{
	const char *why;
	char a[96];
	jsdp_t *j = jsdp_from_jingle(element, &why);
	call_t *c;

	if (!j) {
		switch_log_printf(SWITCH_CHANNEL_LOG, SWITCH_LOG_NOTICE, "%s: a Jingle request with a bad %s\n", jingle_shown(person, a, sizeof(a)), why);
		error(iq, "modify", "bad-request", NULL);
	} else if (!strcmp(j->action, "session-initiate")) {
		initiate(iq, from, person, j);
	} else {
		if ((c = call_get(person, j->sid)) && strcmp(c->peer, from)) { call_put(c); c = NULL; }
		if (c) {
			within(iq, c, j);
			call_put(c);
		} else {
			free(j);
			error(iq, "cancel", "item-not-found", "unknown-session");
		}
	}
}

/*
 * An error to one of our requests; its id is jingle_send's. The device has no
 * such call when it refuses its beginning or our answer, and whatever runs
 * (and costs) at the operator ends with it. An error to anything else, such
 * as "it rings", ends nothing.
 */
static void request_failed(xmpp_stanza_t *iq, const char *from)
{
	const char *id = xmpp_stanza_get_id(iq), *action = id ? strchr(id, ':') : NULL;
	char uuid[SWITCH_UUID_FORMATTED_LENGTH + 1];
	switch_core_session_t *s;
	call_t *c;

	if (!action || (size_t) (action - id) >= sizeof(uuid)) return;
	if (strncmp(action, ":session-initiate:", 18) && strncmp(action, ":session-accept:", 16)) return;
	memcpy(uuid, id, (size_t) (action - id));
	uuid[action - id] = '\0';
	if (!(s = switch_core_session_locate(uuid))) return;
	if (switch_core_session_check_interface(s, jingle_endpoint) && (c = switch_core_session_get_private(s)) && !strcmp(c->peer, from)) {
		call_set(c, CALL_ENDED_BY_PEER);
		call_hangup(c, SWITCH_CAUSE_NORMAL_TEMPORARY_FAILURE, NULL);
	}
	switch_core_session_rwunlock(s);
}

static int on_iq(xmpp_conn_t *conn, xmpp_stanza_t *iq, void *data)
{
	const char *type = xmpp_stanza_get_type(iq), *from = xmpp_stanza_get_from(iq), *to = xmpp_stanza_get_to(iq);
	char person[ADDRESS_MAX], number[NUMBER_MAX], dialled[256];
	xmpp_stanza_t *e;
	int get, gateway;

	heard = time(NULL);
	if (!type || !from || !to || !bare(from, person, sizeof(person))) return 1;
	if ((!strcmp(type, "result") || !strcmp(type, "error")) && !strcmp(person, jingle.users)) {
		/* an answer to our ping, whatever it says */
		const char *id = xmpp_stanza_get_id(iq);
		if (id && !strncmp(id, PING_ID, strlen(PING_ID))) kept_drop(strtoul(id + strlen(PING_ID), NULL, 10));
	}
	if (!strcmp(type, "error")) { request_failed(iq, from); return 1; }
	get = !strcmp(type, "get");
	if (!get && strcmp(type, "set")) return 1;

	gateway = !strchr(to, '@');
	/* our server asks too, as itself; the others learn nothing, not even that there is something */
	if (!people_known(jingle.people, person) && strcmp(person, jingle.users)) {
		if (!get && of_ours(person) && (e = xmpp_stanza_get_child_by_name_and_ns(iq, "jingle", JSDP_NS_JINGLE))) {
			jingle_request(iq, e, from, person);
			return 1;
		}
		error(iq, "cancel", "service-unavailable", NULL);
		return 1;
	}
	if (!gateway && (!node(to, dialled, sizeof(dialled)) || (!number_normal(dialled, number, sizeof(number)) && get))) {
		error(iq, "cancel", "item-not-found", NULL);
	} else if (!get && !gateway && (e = xmpp_stanza_get_child_by_name_and_ns(iq, "jingle", JSDP_NS_JINGLE))) {
		jingle_request(iq, e, from, person);
	} else if (get && xmpp_stanza_get_child_by_ns(iq, NS_INFO)) {
		disco_info(iq, gateway);
	} else if (get && xmpp_stanza_get_child_by_ns(iq, NS_ITEMS)) {
		result(iq, jsdp_el(jingle.ctx, "query", NS_ITEMS));
	} else if (get && xmpp_stanza_get_child_by_ns(iq, NS_PING)) {
		result(iq, NULL);
	} else if (gateway && xmpp_stanza_get_child_by_ns(iq, NS_GATEWAY)) {
		gateway_query(iq, !get);
	} else {
		error(iq, "cancel", "service-unavailable", NULL);
	}
	return 1;
}

/* ---- XEP-0353 ---- */

/* somebody wants to call a number */
static void proposed(xmpp_stanza_t *m, xmpp_stanza_t *propose, const char *from, const char *person, const char *sid)
{
	const char *to = xmpp_stanza_get_to(m);
	char dialled[256], ours[1100];
	xmpp_stanza_t *d, *r;
	people_verdict_t v;
	int audio = 0;

	if (!strchr(from, '/') || !strchr(to, '@') || !node(to, dialled, sizeof(dialled)) || !full(to, ours, sizeof(ours))) return;
	for (d = xmpp_stanza_get_children(propose); d; d = xmpp_stanza_get_next(d)) {
		const char *media = xmpp_stanza_is_tag(d) ? xmpp_stanza_get_attribute(d, "media") : NULL;
		audio |= media && !strcmp(media, "audio");
	}
	v = people_may_call(jingle.people, person, dialled, time(NULL));
	if (v == PEOPLE_STRANGER && !of_ours(person)) return;
	if (v == PEOPLE_OK && audio) {
		send_now(jmi(ours, from, "proceed", sid, NULL));
		return;
	}
	r = jsdp_el(jingle.ctx, "reason", JSDP_NS_JINGLE);
	jsdp_add(r, jsdp_el(jingle.ctx, v == PEOPLE_BUSY ? "busy" : "decline", NULL));
	if (v != PEOPLE_OK) {
		log_refused(person, dialled, v);
		jsdp_add(r, jsdp_el_text(jingle.ctx, "text", NULL, people_words(v)));
	}
	send_now(jmi(ours, from, "reject", sid, r));
	jingle_tell(ours, person, people_words(v));
}

static int on_message(xmpp_conn_t *conn, xmpp_stanza_t *m, void *data)
{
	const char *type = xmpp_stanza_get_type(m), *from = xmpp_stanza_get_from(m), *to = xmpp_stanza_get_to(m), *ns, *what, *sid;
	char person[ADDRESS_MAX];
	xmpp_stanza_t *e;
	call_t *c;

	heard = time(NULL);
	if (!from || !to || !bare(from, person, sizeof(person))) return 1;
	for (e = xmpp_stanza_get_children(m); e; e = xmpp_stanza_get_next(e)) {
		if (xmpp_stanza_is_tag(e) && (ns = xmpp_stanza_get_ns(e)) && !strcmp(ns, JSDP_NS_JMI)) break;
	}
	if (!e || !(sid = xmpp_stanza_get_id(e)) || !*sid || strlen(sid) > JSDP_SID_MAX) return 1;
	what = xmpp_stanza_get_name(e);

	if (type && !strcmp(type, "error")) {
		/* our own propose came back: there is nobody */
		if (!strcmp(what, "propose") && (c = call_get(person, sid))) {
			if (call_take(c, CALL_PROPOSED)) call_hangup(c, SWITCH_CAUSE_USER_NOT_REGISTERED, NULL);
			call_put(c);
		}
		return 1;
	}
	if (!strcmp(what, "propose")) { proposed(m, e, from, person, sid); return 1; }

	if (!(c = call_get(person, sid))) return 1;
	if (!strcmp(what, "proceed") && strchr(from, '/') && strlen(from) < sizeof(c->peer)) {
		if (call_taken_by(c, from)) {
			if (call_initiate(c) != SWITCH_STATUS_SUCCESS) call_hangup(c, SWITCH_CAUSE_DESTINATION_OUT_OF_ORDER, NULL);
		} else if (call_has(c, CALL_OUTBOUND) && strcmp(from, c->peer)) {
			/* a second device, a moment later */
			send_now(jmi(c->ours, from, "retract", c->sid, NULL));
		}
	} else if (!strcmp(what, "ringing")) {
		call_set(c, CALL_RANG);
	} else if (!strcmp(what, "reject") && call_take(c, CALL_PROPOSED)) {
		xmpp_stanza_t *r = xmpp_stanza_get_child_by_name(e, "reason");
		call_hangup(c, r && xmpp_stanza_get_child_by_name(r, "busy") ? SWITCH_CAUSE_USER_BUSY : SWITCH_CAUSE_CALL_REJECTED, NULL);
	} else if (!strcmp(what, "retract") && !call_has(c, CALL_OUTBOUND) && !strcmp(from, c->peer)) {
		call_hangup(c, SWITCH_CAUSE_ORIGINATOR_CANCEL, NULL);
	}
	call_put(c);
	return 1;
}

/* ---- presence: a number is there for those who may call it ---- */

static void presence(const char *from, const char *to, const char *type)
{
	xmpp_stanza_t *p = xmpp_presence_new(jingle.ctx), *c;
	xmpp_stanza_set_from(p, from);
	xmpp_stanza_set_to(p, to);
	if (type) {
		xmpp_stanza_set_type(p, type);
	} else {
		c = jsdp_el(jingle.ctx, "c", NS_CAPS);
		xmpp_stanza_set_attribute(c, "hash", "sha-1");
		xmpp_stanza_set_attribute(c, "node", CAPS_NODE);
		xmpp_stanza_set_attribute(c, "ver", jingle.caps);
		jsdp_add(p, c);
	}
	send_now(p);
}

/*
 * A person's app may let nobody ring who is no contact, and says nothing of
 * it, and a caller from the telephone network never is one. An app knows the
 * callers of a gateway that is a contact (XEP-0100), so the gateway asks to be
 * one: each person once, at the start or when the line comes. The person's
 * server keeps the question until it is answered, and answers it itself where
 * that was done before. (Rights over contact lists, XEP-0356, would do it
 * unasked: more than this needs.)
 */
static void ask_people(void)
{
	char person[ADDRESS_MAX];
	xmpp_stanza_t *p;
	int n;

	for (n = 0; people_nth(jingle.people, n, person, sizeof(person)); n++) {
		if (switch_core_hash_find(jingle.asked, person)) continue;
		switch_core_hash_insert(jingle.asked, person, "1");
		p = xmpp_presence_new(jingle.ctx);
		xmpp_stanza_set_from(p, jingle.domain);
		xmpp_stanza_set_to(p, person);
		xmpp_stanza_set_type(p, "subscribe");
		jsdp_add(p, jsdp_el_text(jingle.ctx, "status", NULL, "Accept this, so that calls to your telephone number ring here."));
		jsdp_add(p, jsdp_el_text(jingle.ctx, "nick", "http://jabber.org/protocol/nick", NAME));
		send_now(p);
	}
}

static int on_presence(xmpp_conn_t *conn, xmpp_stanza_t *p, void *data)
{
	const char *type = xmpp_stanza_get_type(p), *from = xmpp_stanza_get_from(p), *to = xmpp_stanza_get_to(p);
	char person[ADDRESS_MAX], us[600], full[640], dialled[256], number[NUMBER_MAX];
	int number_there;

	heard = time(NULL);
	if (!type || !from || !to || !bare(from, person, sizeof(person)) || !bare(to, us, sizeof(us)) || !node(us, dialled, sizeof(dialled))) return 1;
	if (!strcmp(type, "subscribed") && !*dialled && people_known(jingle.people, person)) presence(us, person, NULL);
	if (strcmp(type, "subscribe") && strcmp(type, "probe")) return 1;
	number_there = people_known(jingle.people, person) && (!*dialled || number_dialled(dialled, number, sizeof(number)));
	snprintf(full, sizeof(full), "%s%s", us, *dialled ? "/" JINGLE_RESOURCE : "");
	if (!strcmp(type, "subscribe")) {
		presence(us, person, number_there ? "subscribed" : "unsubscribed");
		if (number_there) presence(full, person, NULL);
		else if (of_ours(person)) jingle_tell(us, person, people_words(people_known(jingle.people, person) ? PEOPLE_SHORT : PEOPLE_STRANGER));
	} else if (number_there) {
		presence(full, from, NULL);
	}
	return 1;
}

/* ---- the thread ---- */

static void complain(int line, const char *why)
{
	switch_log_printf(SWITCH_CHANNEL_LOG, SWITCH_LOG_WARNING, "the people's table, line %d is left out: %s\n", line, why);
}

/* the table read again when the file is another one or was written to */
static void people_reload(void)
{
	static struct stat last;
	struct stat now;
	char *text;
	FILE *f;
	size_t n;

	if (stat(jingle.people_file, &now)) memset(&now, 0, sizeof(now));
	if (now.st_ino == last.st_ino && now.st_size == last.st_size && now.st_mtim.tv_sec == last.st_mtim.tv_sec
		&& now.st_mtim.tv_nsec == last.st_mtim.tv_nsec) return;
	last = now;
	if (now.st_size > 4 * 1024 * 1024 || !(text = calloc(1, (size_t) now.st_size + 1))) return;
	if (!(f = fopen(jingle.people_file, "r"))) {
		switch_log_printf(SWITCH_CHANNEL_LOG, SWITCH_LOG_WARNING, "no table of people at %s: nobody may call\n", jingle.people_file);
		people_load(jingle.people, "", NULL);
	} else {
		n = fread(text, 1, (size_t) now.st_size, f);
		text[n] = '\0';
		fclose(f);
		switch_log_printf(SWITCH_CHANNEL_LOG, SWITCH_LOG_NOTICE, "the people's table: %d may use the telephone\n", people_load(jingle.people, text, complain));
	}
	free(text);
}

/* once a second */
static void tick(void)
{
	static char keys[CALLS_MAX][KEY_MAX];	/* (one thread alone is here) */
	switch_hash_index_t *hi;
	int n, i;

	people_reload();
	n = people_over(jingle.people, time(NULL), keys, CALLS_MAX);
	for (i = 0; i < n; i++) {
		switch_core_session_t *s = switch_core_session_locate(keys[i]);
		if (!s) { people_end(jingle.people, keys[i], time(NULL)); continue; }
		if (switch_core_session_check_interface(s, jingle_endpoint))
			call_hangup(switch_core_session_get_private(s), SWITCH_CAUSE_ALLOTTED_TIMEOUT, people_words(PEOPLE_SPENT));
		switch_core_session_rwunlock(s);
	}

	/* an accept whose candidates never came: tried without them, the core refuses it and the call ends */
	switch_mutex_lock(jingle.mutex);
	for (n = 0, hi = switch_core_hash_first(jingle.calls); hi; hi = switch_core_hash_next(&hi)) {
		void *uuid = NULL;
		switch_core_hash_this(hi, NULL, NULL, &uuid);
		if (n < CALLS_MAX) switch_copy_string(keys[n++], uuid, KEY_MAX);
	}
	switch_mutex_unlock(jingle.mutex);
	for (i = 0; i < n; i++) {
		switch_core_session_t *s = switch_core_session_locate(keys[i]);
		call_t *c = s ? switch_core_session_get_private(s) : NULL;
		if (c && call_has(c, CALL_ACCEPT_WAITS) && time(NULL) >= c->accept_until && call_take(c, CALL_ACCEPT_WAITS)) call_accepted(c);
		if (s) switch_core_session_rwunlock(s);
	}
}

/* what the container's healthcheck looks at */
static void connected(int yes)
{
	FILE *f;
	jingle.connected = yes;
	if (!yes) unlink(jingle.state_file);
	else if ((f = fopen(jingle.state_file, "w"))) fclose(f);
}

static void on_connection(xmpp_conn_t *conn, xmpp_conn_event_t event, int err, xmpp_stream_error_t *stream_error, void *data)
{
	if (event == XMPP_CONN_CONNECT) {
		xmpp_handler_add(conn, on_iq, NULL, "iq", NULL, NULL);
		xmpp_handler_add(conn, on_message, NULL, "message", NULL, NULL);
		xmpp_handler_add(conn, on_presence, NULL, "presence", NULL, NULL);
		heard = time(NULL);
		connected(1);
		kept_again();
		switch_log_printf(SWITCH_CHANNEL_LOG, SWITCH_LOG_NOTICE, "connected as %s\n", jingle.domain);
	} else if (event != XMPP_CONN_RAW_CONNECT) {
		if (jingle.connected && jingle.running) switch_log_printf(SWITCH_CHANNEL_LOG, SWITCH_LOG_WARNING, "the XMPP server is gone%s%s\n",
			stream_error && stream_error->text ? ": " : "", stream_error && stream_error->text ? stream_error->text : "");
		connected(0);
		*(int *) data = 1;
	}
}

static void on_log(void *data, xmpp_log_level_t level, const char *area, const char *msg)
{
	/* what it says at error is of the connection ("Socket closed"): said here in our words */
	if (level >= XMPP_LEVEL_ERROR) switch_log_printf(SWITCH_CHANNEL_LOG, SWITCH_LOG_DEBUG, "libstrophe %s: %s\n", area, msg);
}

/* stanzas wait while the server is away, so that a call's end is still told */
static void flush(void)
{
	void *st;
	while (jingle.connected && switch_queue_trypop(jingle.queue, &st) == SWITCH_STATUS_SUCCESS) send_now(st);
}

static void ping(void)
{
	char id[32];
	xmpp_stanza_t *iq;
	snprintf(id, sizeof(id), PING_ID "%lu", ++pings);
	iq = xmpp_iq_new(jingle.ctx, "get", id);
	xmpp_stanza_set_from(iq, jingle.domain);
	xmpp_stanza_set_to(iq, jingle.users);
	jsdp_add(iq, jsdp_el(jingle.ctx, "ping", NS_PING));
	send_now(iq);
}

/*
 * The next address of the server's name, by turns: in a cluster it is all the
 * nodes', and the one that was just lost, or takes no connection, is not
 * tried again before the others.
 */
static const char *next_address(char *out, size_t len)
{
	static unsigned int turn;
	struct addrinfo hints = { .ai_family = AF_UNSPEC, .ai_socktype = SOCK_STREAM }, *all, *a;
	unsigned int n = 0, i;

	if (getaddrinfo(jingle.server, NULL, &hints, &all)) return jingle.server;
	for (a = all; a; a = a->ai_next) n++;
	for (a = all, i = turn++ % n; i; i--) a = a->ai_next;
	if (getnameinfo(a->ai_addr, a->ai_addrlen, out, (socklen_t) len, NULL, 0, NI_NUMERICHOST)) switch_copy_string(out, jingle.server, len);
	freeaddrinfo(all);
	return out;
}

void *SWITCH_THREAD_FUNC jingle_thread(switch_thread_t *thread, void *obj)
{
	static const xmpp_log_t logger = { on_log, NULL };
	time_t last = 0, pinged = 0, now;
	void *left;
	char address[NI_MAXHOST];
	const char *at;
	int said = 0, i;

	jingle.ctx = xmpp_ctx_new(NULL, &logger);
	people_reload();
	while (jingle.running) {
		xmpp_conn_t *conn = xmpp_conn_new(jingle.ctx);
		int dead = 0;
		time_t since = time(NULL);

		xmpp_conn_set_jid(conn, jingle.domain);
		xmpp_conn_set_pass(conn, jingle.password);
		jingle.conn = conn;
		at = next_address(address, sizeof(address));
		if (xmpp_connect_component(conn, at, (unsigned short) jingle.port, on_connection, &dead) != XMPP_EOK) dead = 1;
		while (jingle.running && !dead) {
			xmpp_run_once(jingle.ctx, 20);
			flush();
			if ((now = time(NULL)) == last) continue;
			last = now;
			tick();
			if (!jingle.connected && now - since > CONNECT_SECONDS) {
				switch_log_printf(SWITCH_CHANNEL_LOG, SWITCH_LOG_WARNING, "%s (%s:%d) says nothing\n", jingle.server, at, jingle.port);
				dead = 1;
			}
			if (jingle.connected) {
				said = 0;
				ask_people();
				if (now - pinged >= PING_SECONDS) { pinged = now; ping(); }
				if (now - heard > SILENT_SECONDS) {
					switch_log_printf(SWITCH_CHANNEL_LOG, SWITCH_LOG_WARNING, "nothing from the XMPP server (%s) for %d s\n", at, SILENT_SECONDS);
					dead = 1;
				}
			}
		}
		flush();
		if (xmpp_conn_is_connected(conn) || xmpp_conn_is_connecting(conn)) {
			/* the last stanzas and the stream's end go out */
			xmpp_disconnect(conn);
			for (i = 0; i < 50 && !xmpp_conn_is_disconnected(conn); i++) xmpp_run_once(jingle.ctx, 20);
		}
		connected(0);
		jingle.conn = NULL;
		xmpp_conn_release(conn);
		if (jingle.running && !said++) switch_log_printf(SWITCH_CHANNEL_LOG, SWITCH_LOG_WARNING, "no connection to %s:%d as %s; trying on\n", jingle.server, jingle.port, jingle.domain);
		for (i = 0; i < 20 && jingle.running; i++) {
			switch_yield(100000);
			if ((now = time(NULL)) != last) { last = now; tick(); }
		}
	}
	while (switch_queue_trypop(jingle.queue, &left) == SWITCH_STATUS_SUCCESS) xmpp_stanza_release(left);
	kept_drop(ULONG_MAX);
	return NULL;
}
