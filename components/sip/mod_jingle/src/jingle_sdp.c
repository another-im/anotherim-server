/* Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0 */
/*
 * jingle_sdp.c -- see jingle_sdp.h
 */
#include <arpa/inet.h>
#include <ctype.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include "jingle_sdp.h"

/* ---- checks ---- */

#define ALNUM "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789"
#define ICE_CHARS ALNUM "+/"				/* RFC 8839 5.4 */
#define TOKEN ALNUM "-_."
#define VALUE ALNUM "-_.,+/="				/* a parameter's value: "0-15", "1", a base64 word */
#define SID_CHARS ALNUM "-_.+/=:~@"

/* s has min to max characters, all of the alphabet: into out (of max + 1), or 0 */
static int text(const char *s, const char *alphabet, size_t min, size_t max, char *out)
{
	size_t n = s ? strlen(s) : 0;
	if (n < min || n > max || (n && strspn(s, alphabet) != n)) return 0;
	memcpy(out, s ? s : "", n);
	out[n] = '\0';
	return 1;
}

/* s is a whole number from min to max; missing (NULL) is def, where that is one */
static int number(const char *s, unsigned long min, unsigned long max, long def, unsigned long *out)
{
	unsigned long v = 0;
	if (!s) { *out = def < 0 ? 0 : (unsigned long) def; return def >= 0; }
	if (!*s || strlen(s) > 10) return 0;
	for (; *s; s++) {
		if (*s < '0' || *s > '9') return 0;
		v = v * 10 + (unsigned long) (*s - '0');
	}
	if (v < min || v > max) return 0;
	*out = v;
	return 1;
}

static const char *one_of(const char *s, const char *const *words)
{
	for (; s && *words; words++) if (!strcmp(s, *words)) return *words;
	return NULL;
}

/* an address a peer may be at, in out as inet_ntop writes it */
static int address(const char *s, char *out, size_t len)
{
	unsigned char b[16];
	if (!s) return 0;
	if (inet_pton(AF_INET, s, b) == 1) {
		if (b[0] == 0 || b[0] == 127 || b[0] >= 224 || (b[0] == 169 && b[1] == 254)) return 0;
		return inet_ntop(AF_INET, b, out, (socklen_t) len) != NULL;
	}
	if (inet_pton(AF_INET6, s, b) == 1) {
		static const unsigned char zero[16];
		static const unsigned char mapped[12] = { 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0xff, 0xff };
		if (!memcmp(b, zero, 15) || b[0] == 0xff || (b[0] == 0xfe && (b[1] & 0xc0) == 0x80) || !memcmp(b, mapped, 12)) return 0;
		return inet_ntop(AF_INET6, b, out, (socklen_t) len) != NULL;
	}
	return 0;
}

static const char *const types[] = { "host", "srflx", "prflx", "relay", NULL };
static const char *const setups[] = { "actpass", "active", "passive", NULL };

/* a DTLS fingerprint: a hash we take and exactly its length in hex pairs */
static int fingerprint(const char *hash, const char *value, jsdp_t *j)
{
	static const struct { const char *name; int bytes; } hashes[] = { { "sha-256", 32 }, { "sha-384", 48 }, { "sha-512", 64 } };
	size_t i, n;
	const char *e;

	if (!hash || !value) return 0;
	while (isspace((unsigned char) *value)) value++;
	e = value + strlen(value);
	while (e > value && isspace((unsigned char) e[-1])) e--;
	n = (size_t) (e - value);
	for (i = 0; i < 3; i++) if (!strcasecmp(hash, hashes[i].name)) break;
	if (i == 3 || n != (size_t) hashes[i].bytes * 3 - 1) return 0;
	hash = hashes[i].name;
	for (i = 0; i < n; i++) {
		if (i % 3 == 2 ? value[i] != ':' : !isxdigit((unsigned char) value[i])) { j->fp_value[0] = '\0'; return 0; }
		j->fp_value[i] = (char) toupper((unsigned char) value[i]);
	}
	j->fp_value[n] = '\0';
	snprintf(j->fp_hash, sizeof(j->fp_hash), "%s", hash);
	return 1;
}

/* ---- Jingle -> model ---- */

static const char *attr(xmpp_stanza_t *st, const char *name) { return xmpp_stanza_get_attribute(st, name); }

static int is(xmpp_stanza_t *st, const char *name, const char *ns)
{
	const char *n, *x;
	if (!xmpp_stanza_is_tag(st) || !(n = xmpp_stanza_get_name(st)) || (name && strcmp(n, name))) return 0;
	return !ns || ((x = xmpp_stanza_get_ns(st)) && !strcmp(x, ns));
}

static xmpp_stanza_t *child(xmpp_stanza_t *st, const char *name, const char *ns)
{
	xmpp_stanza_t *c;
	for (c = xmpp_stanza_get_children(st); c; c = xmpp_stanza_get_next(c)) if (is(c, name, ns)) return c;
	return NULL;
}

/* a payload type that is not understood is left out */
static void read_payload(jsdp_t *j, xmpp_stanza_t *st)
{
	static const struct { unsigned long id; const char *name; } fixed[] = { { 0, "PCMU" }, { 8, "PCMA" }, { 9, "G722" } };
	jsdp_payload_t *p = &j->payloads[j->npayloads];
	xmpp_stanza_t *c;
	const char *name = attr(st, "name");
	unsigned long id, rate, channels;
	size_t i;

	if (j->npayloads == JSDP_MAX_PAYLOADS) return;
	if (!number(attr(st, "id"), 0, 127, -1, &id) || !number(attr(st, "clockrate"), 1, 384000, 8000, &rate)
		|| !number(attr(st, "channels"), 1, 8, 1, &channels)) return;
	for (i = 0; !name && i < sizeof(fixed) / sizeof(*fixed); i++) if (fixed[i].id == id) name = fixed[i].name;
	for (i = 0; i < (size_t) j->npayloads; i++) if (j->payloads[i].id == (int) id) return;
	if (!text(name, TOKEN, 1, sizeof(p->name) - 1, p->name)) return;
	p->id = (int) id;
	p->clockrate = (int) rate;
	p->channels = (int) channels;
	p->nparams = 0;
	for (c = xmpp_stanza_get_children(st); c && p->nparams < JSDP_MAX_PARAMS; c = xmpp_stanza_get_next(c)) {
		jsdp_param_t *x = &p->params[p->nparams];
		if (is(c, "parameter", NULL) && text(attr(c, "name"), TOKEN, 0, sizeof(x->name) - 1, x->name)
			&& text(attr(c, "value"), VALUE, 1, sizeof(x->value) - 1, x->value)) p->nparams++;
	}
	j->npayloads++;
}

/* so is a candidate */
static void read_candidate(jsdp_t *j, xmpp_stanza_t *st)
{
	jsdp_candidate_t *c = &j->candidates[j->ncandidates];
	const char *protocol = attr(st, "protocol");
	unsigned long component, port, priority;

	if (j->ncandidates == JSDP_MAX_CANDIDATES) return;
	if (protocol && strcasecmp(protocol, "udp")) return;
	if (!number(attr(st, "component"), 1, 2, 1, &component) || !number(attr(st, "port"), 1, 65535, -1, &port)
		|| !number(attr(st, "priority"), 0, 0xffffffffUL, 0, &priority)) return;
	if (!address(attr(st, "ip"), c->ip, sizeof(c->ip))) return;
	if (!text(attr(st, "foundation"), ICE_CHARS, 1, 32, c->foundation)) strcpy(c->foundation, "1");
	if (!(c->type = one_of(attr(st, "type"), types))) c->type = "host";
	c->component = (int) component;
	c->port = (int) port;
	c->priority = (unsigned int) priority;
	j->ncandidates++;
}

static const char *read_transport(jsdp_t *j, xmpp_stanza_t *st)
{
	xmpp_stanza_t *c;

	if (attr(st, "ufrag") && !text(attr(st, "ufrag"), ICE_CHARS, 4, 256, j->ufrag)) return "ICE ufrag";
	if (attr(st, "pwd") && !text(attr(st, "pwd"), ICE_CHARS, 22, 256, j->pwd)) return "ICE pwd";
	for (c = xmpp_stanza_get_children(st); c; c = xmpp_stanza_get_next(c)) {
		if (is(c, "candidate", NULL)) {
			read_candidate(j, c);
		} else if (is(c, "fingerprint", JSDP_NS_DTLS) && !*j->fp_value) {
			const char *setup = attr(c, "setup") ? one_of(attr(c, "setup"), setups) : "actpass";
			char *t = xmpp_stanza_get_text(c);
			int ok = setup && fingerprint(attr(c, "hash"), t, j);
			if (t) xmpp_free(xmpp_stanza_get_context(c), t);
			if (!ok) return "DTLS fingerprint";
			snprintf(j->fp_setup, sizeof(j->fp_setup), "%s", setup);
		}
	}
	return NULL;
}

/* senders, seen by the party that wrote it */
static const char *direction(const char *senders, int initiator)
{
	if (!senders || !strcmp(senders, "both")) return "sendrecv";
	if (!strcmp(senders, "none")) return "inactive";
	if (!strcmp(senders, "initiator")) return initiator ? "sendonly" : "recvonly";
	if (!strcmp(senders, "responder")) return initiator ? "recvonly" : "sendonly";
	return "sendrecv";
}

static const char *read_content(jsdp_t *j, xmpp_stanza_t *st)
{
	xmpp_stanza_t *d = child(st, "description", JSDP_NS_RTP), *t = child(st, "transport", JSDP_NS_ICE_UDP), *c;
	const char *creator = attr(st, "creator"), *media = d ? attr(d, "media") : NULL;
	unsigned long v;

	/* a transport-info has no description: jsdp_merge goes by the content's name */
	if (j->has_audio || (d && (!media || strcmp(media, "audio")))) { j->others++; return NULL; }
	if (!text(attr(st, "name"), TOKEN "+:=", 1, sizeof(j->name) - 1, j->name)) return "content name";
	j->has_audio = 1;
	j->by_responder = creator && !strcmp(creator, "responder");
	j->direction = direction(attr(st, "senders"), strcmp(j->action, "session-accept") != 0);
	for (c = d ? xmpp_stanza_get_children(d) : NULL; c; c = xmpp_stanza_get_next(c)) {
		if (is(c, "payload-type", NULL)) read_payload(j, c);
		else if (is(c, "rtcp-mux", NULL)) j->rtcp_mux = 1;
	}
	if (d && number(attr(d, "ptime"), 1, 200, 0, &v)) j->ptime = (int) v;
	return t ? read_transport(j, t) : NULL;
}

jsdp_t *jsdp_from_jingle(xmpp_stanza_t *jingle, const char **why)
{
	jsdp_t *j;
	xmpp_stanza_t *c, *r;
	const char *bad = NULL;

	*why = "no jingle element";
	if (!jingle || !is(jingle, "jingle", JSDP_NS_JINGLE) || !(j = calloc(1, sizeof(*j)))) return NULL;
	j->direction = "sendrecv";
	if (!text(attr(jingle, "action"), ALNUM "-", 1, sizeof(j->action) - 1, j->action)) bad = "action";
	else if (!text(attr(jingle, "sid"), SID_CHARS, 1, JSDP_SID_MAX, j->sid)) bad = "sid";

	for (c = xmpp_stanza_get_children(jingle); c && !bad; c = xmpp_stanza_get_next(c)) {
		if (is(c, "content", NULL)) {
			bad = read_content(j, c);
		} else if (is(c, "group", JSDP_NS_GROUPING)) {
			j->bundle = attr(c, "semantics") && !strcmp(attr(c, "semantics"), "BUNDLE");
		} else if (is(c, NULL, JSDP_NS_RTP_INFO)) {
			text(xmpp_stanza_get_name(c), ALNUM "-", 1, sizeof(j->info) - 1, j->info);
		} else if (is(c, "reason", NULL)) {
			for (r = xmpp_stanza_get_children(c); r && !*j->reason; r = xmpp_stanza_get_next(r)) {
				if (is(r, NULL, NULL) && strcmp(xmpp_stanza_get_name(r), "text"))
					text(xmpp_stanza_get_name(r), ALNUM "-", 1, sizeof(j->reason) - 1, j->reason);
			}
		}
	}
	if (bad) { *why = bad; free(j); return NULL; }
	*why = NULL;
	return j;
}

const char *jsdp_incomplete(const jsdp_t *j)
{
	if (!j->has_audio) return "no audio";
	if (!j->npayloads) return "no codec";
	if (!*j->ufrag || !*j->pwd) return "no ICE credentials";
	if (!*j->fp_value) return "no DTLS fingerprint";
	return NULL;
}

/* ---- model -> SDP ---- */

typedef struct { char *buf; size_t len, cap; } sb_t;

static void put(sb_t *b, const char *fmt, ...)
{
	va_list ap;
	char *more;
	size_t want;
	int n;

	while (b->buf) {
		va_start(ap, fmt);
		n = vsnprintf(b->buf + b->len, b->cap - b->len, fmt, ap);
		va_end(ap);
		if (n >= 0 && (size_t) n < b->cap - b->len) { b->len += (size_t) n; return; }
		want = b->cap * 2 + (n > 0 ? (size_t) n : 0);
		if (n < 0 || !(more = realloc(b->buf, want))) { free(b->buf); b->buf = NULL; return; }
		b->buf = more;
		b->cap = want;
	}
}

static int family_of(const char *ip) { return strchr(ip, ':') ? 6 : 4; }

int jsdp_candidates(const jsdp_t *j, int family)
{
	int i, n = 0;
	for (i = 0; i < j->ncandidates; i++) n += family_of(j->candidates[i].ip) == family && j->candidates[i].component == 1;
	return n;
}

char *jsdp_to_sdp(const jsdp_t *j, int family)
{
	sb_t b = { malloc(4096), 0, 4096 };
	const jsdp_candidate_t *best = NULL;
	const char *v = family == 6 ? "IP6" : "IP4", *ip;
	int i, k;

	for (i = 0; i < j->ncandidates; i++) {
		const jsdp_candidate_t *c = &j->candidates[i];
		if (family_of(c->ip) == family && c->component == 1 && (!best || c->priority > best->priority)) best = c;
	}
	ip = best ? best->ip : family == 6 ? "::" : "0.0.0.0";
	put(&b, "v=0\r\no=- 1 1 IN %s %s\r\ns=-\r\nc=IN %s %s\r\nt=0 0\r\n", v, ip, v, ip);
	if (j->bundle) put(&b, "a=group:BUNDLE %s\r\n", j->name);
	put(&b, "m=audio %d UDP/TLS/RTP/SAVPF", best ? best->port : 9);
	for (i = 0; i < j->npayloads; i++) put(&b, " %d", j->payloads[i].id);
	put(&b, "\r\na=mid:%s\r\na=%s\r\n", j->name, j->direction);
	if (j->rtcp_mux) put(&b, "a=rtcp-mux\r\n");
	put(&b, "a=ice-ufrag:%s\r\na=ice-pwd:%s\r\na=fingerprint:%s %s\r\na=setup:%s\r\n", j->ufrag, j->pwd, j->fp_hash, j->fp_value, j->fp_setup);
	for (i = 0; i < j->npayloads; i++) {
		const jsdp_payload_t *p = &j->payloads[i];
		put(&b, "a=rtpmap:%d %s/%d", p->id, p->name, p->clockrate);
		if (p->channels > 1) put(&b, "/%d", p->channels);
		for (k = 0; k < p->nparams; k++) {
			if (!k) put(&b, "\r\na=fmtp:%d ", p->id); else put(&b, ";");
			put(&b, "%s%s%s", p->params[k].name, *p->params[k].name ? "=" : "", p->params[k].value);
		}
		put(&b, "\r\n");
	}
	if (j->ptime) put(&b, "a=ptime:%d\r\n", j->ptime);
	for (i = 0; i < j->ncandidates; i++) {
		const jsdp_candidate_t *c = &j->candidates[i];
		if (family_of(c->ip) != family) continue;
		put(&b, "a=candidate:%s %d udp %u %s %d typ %s generation 0\r\n", c->foundation, c->component, c->priority, c->ip, c->port, c->type);
	}
	return b.buf;
}

int jsdp_merge(jsdp_t *to, const jsdp_t *from)
{
	int i, k, n = 0;

	if (!from->has_audio || strcmp(to->name, from->name)) return 0;
	/* another ufrag is an ICE restart, whose candidates are not this description's */
	if (*from->ufrag && strcmp(to->ufrag, from->ufrag)) return 0;
	for (i = 0; i < from->ncandidates && to->ncandidates < JSDP_MAX_CANDIDATES; i++) {
		const jsdp_candidate_t *c = &from->candidates[i];
		for (k = 0; k < to->ncandidates; k++) {
			const jsdp_candidate_t *h = &to->candidates[k];
			if (h->component == c->component && h->port == c->port && !strcmp(h->ip, c->ip)) break;
		}
		if (k < to->ncandidates) continue;
		to->candidates[to->ncandidates++] = *c;
		n++;
	}
	return n;
}

/* ---- SDP -> model: the core's own, so it is read, not judged ---- */

static void copy(char *out, size_t len, const char *s) { snprintf(out, len, "%s", s ? s : ""); }

static jsdp_payload_t *payload(jsdp_t *j, int id)
{
	int i;
	for (i = 0; i < j->npayloads; i++) if (j->payloads[i].id == id) return &j->payloads[i];
	return NULL;
}

static void sdp_candidate(jsdp_t *j, const char *v)
{
	jsdp_candidate_t c;
	char proto[16], ip[64], type[16];

	memset(&c, 0, sizeof(c));
	if (j->ncandidates == JSDP_MAX_CANDIDATES) return;
	if (sscanf(v, "%32s %d %15s %u %63s %d typ %15s", c.foundation, &c.component, proto, &c.priority, ip, &c.port, type) != 7) return;
	if (strcasecmp(proto, "udp") || !(c.type = one_of(type, types)) || c.port < 1 || strlen(ip) >= sizeof(c.ip)) return;
	strcpy(c.ip, ip);
	j->candidates[j->ncandidates++] = c;
}

static void sdp_fmtp(jsdp_payload_t *p, char *v)
{
	char *save = NULL, *t, *eq;
	for (t = strtok_r(v, "; ", &save); t && p->nparams < JSDP_MAX_PARAMS; t = strtok_r(NULL, "; ", &save)) {
		jsdp_param_t *x = &p->params[p->nparams++];
		if ((eq = strchr(t, '='))) *eq++ = '\0';
		copy(x->name, sizeof(x->name), eq ? t : "");
		copy(x->value, sizeof(x->value), eq ? eq : t);
	}
}

static void sdp_media(jsdp_t *j, char *line)
{
	char *save = NULL, *t;
	int n = 0;
	j->has_audio = 1;
	strcpy(j->name, "0");
	for (t = strtok_r(line, " ", &save); t; t = strtok_r(NULL, " ", &save), n++) {
		jsdp_payload_t *p = &j->payloads[j->npayloads];
		if (n < 3 || j->npayloads == JSDP_MAX_PAYLOADS) continue;
		p->id = atoi(t);
		p->clockrate = 8000;
		p->channels = 1;
		copy(p->name, sizeof(p->name), p->id == 0 ? "PCMU" : p->id == 8 ? "PCMA" : "");
		j->npayloads++;
	}
}

/* a=NAME:v; some of them may stand above the first m= too */
static void sdp_attribute(jsdp_t *j, const char *name, char *v, int audio)
{
	jsdp_payload_t *p;
	char a[33], b[130];
	int id, n = 0, rate = 8000, channels = 1;

	if (!strcmp(name, "ice-ufrag")) copy(j->ufrag, sizeof(j->ufrag), v);
	else if (!strcmp(name, "ice-pwd")) copy(j->pwd, sizeof(j->pwd), v);
	else if (!strcmp(name, "setup")) copy(j->fp_setup, sizeof(j->fp_setup), v);
	else if (!strcmp(name, "fingerprint")) {
		if (sscanf(v, "%32s %n", a, &n) == 1 && n) fingerprint(a, v + n, j);
	} else if (!audio) return;
	else if (!strcmp(name, "candidate")) sdp_candidate(j, v);
	else if (!strcmp(name, "ptime")) j->ptime = atoi(v);
	else if (!strcmp(name, "rtpmap")) {
		if (sscanf(v, "%d %32[^/]/%d/%d", &id, a, &rate, &channels) >= 2 && (p = payload(j, id))) {
			copy(p->name, sizeof(p->name), a);
			p->clockrate = rate;
			p->channels = channels;
		}
	} else if (!strcmp(name, "fmtp")) {
		if (sscanf(v, "%d %n", &id, &n) == 1 && n && (p = payload(j, id))) sdp_fmtp(p, v + n);
	} else if (!strcmp(name, "ssrc")) {
		if (sscanf(v, "%10[0-9] %32[^:]:%129[^\n]", j->ssrc, a, b) == 3) {
			if (!strcmp(a, "cname")) copy(j->cname, sizeof(j->cname), b);
			else if (!strcmp(a, "msid")) copy(j->msid, sizeof(j->msid), b);
		}
	}
}

jsdp_t *jsdp_from_sdp(const char *sdp)
{
	jsdp_t *j = calloc(1, sizeof(*j));
	char *all = strdup(sdp ? sdp : ""), *line, *save = NULL, *v;
	int audio = 0;

	if (!j || !all) { free(j); free(all); return NULL; }
	j->direction = "sendrecv";
	for (line = strtok_r(all, "\r\n", &save); line; line = strtok_r(NULL, "\r\n", &save)) {
		if (!strncmp(line, "m=", 2)) {
			audio = !strncmp(line, "m=audio ", 8) && !j->has_audio;
			if (audio) sdp_media(j, line);
		} else if (strncmp(line, "a=", 2)) {
			continue;
		} else if ((v = strchr(line, ':'))) {
			*v++ = '\0';
			sdp_attribute(j, line + 2, v, audio);
		} else if (audio && !strcmp(line, "a=rtcp-mux")) {
			j->rtcp_mux = 1;
		} else if (audio && !strcmp(line, "a=sendonly")) {
			j->direction = "sendonly";
		} else if (audio && !strcmp(line, "a=recvonly")) {
			j->direction = "recvonly";
		} else if (audio && !strcmp(line, "a=inactive")) {
			j->direction = "inactive";
		}
	}
	free(all);
	if (jsdp_incomplete(j)) { free(j); return NULL; }
	return j;
}

/* ---- model -> Jingle ---- */

xmpp_stanza_t *jsdp_el(xmpp_ctx_t *ctx, const char *name, const char *ns)
{
	xmpp_stanza_t *st = xmpp_stanza_new(ctx);
	xmpp_stanza_set_name(st, name);
	if (ns) xmpp_stanza_set_ns(st, ns);
	return st;
}

void jsdp_add(xmpp_stanza_t *parent, xmpp_stanza_t *c)
{
	xmpp_stanza_add_child(parent, c);
	xmpp_stanza_release(c);
}

xmpp_stanza_t *jsdp_el_text(xmpp_ctx_t *ctx, const char *name, const char *ns, const char *s)
{
	xmpp_stanza_t *st = jsdp_el(ctx, name, ns), *t = xmpp_stanza_new(ctx);
	xmpp_stanza_set_text(t, s);
	jsdp_add(st, t);
	return st;
}

static void set(xmpp_stanza_t *st, const char *name, const char *value) { xmpp_stanza_set_attribute(st, name, value); }

static void set_number(xmpp_stanza_t *st, const char *name, unsigned long v)
{
	char s[24];
	snprintf(s, sizeof(s), "%lu", v);
	set(st, name, s);
}

static xmpp_stanza_t *parameter(xmpp_ctx_t *ctx, const char *name, const char *value)
{
	xmpp_stanza_t *p = jsdp_el(ctx, "parameter", NULL);
	set(p, "name", name);
	set(p, "value", value);
	return p;
}

static const char *senders(const char *dir, int initiator)
{
	if (!strcmp(dir, "sendrecv")) return "both";
	if (!strcmp(dir, "inactive")) return "none";
	return (strcmp(dir, "sendonly") == 0) == initiator ? "initiator" : "responder";
}

xmpp_stanza_t *jsdp_to_jingle(xmpp_ctx_t *ctx, const jsdp_t *j, const char *role, const char *jid)
{
	xmpp_stanza_t *jingle = jsdp_el(ctx, "jingle", JSDP_NS_JINGLE), *content = jsdp_el(ctx, "content", NULL), *d, *t, *x;
	int i, k;

	set(jingle, "action", j->action);
	set(jingle, "sid", j->sid);
	set(jingle, role, jid);
	if (j->bundle) {
		xmpp_stanza_t *g = jsdp_el(ctx, "group", JSDP_NS_GROUPING), *c = jsdp_el(ctx, "content", NULL);
		set(g, "semantics", "BUNDLE");
		set(c, "name", j->name);
		jsdp_add(g, c);
		jsdp_add(jingle, g);
	}
	set(content, "creator", j->by_responder ? "responder" : "initiator");
	set(content, "name", j->name);
	set(content, "senders", senders(j->direction, !strcmp(role, "initiator")));

	d = jsdp_el(ctx, "description", JSDP_NS_RTP);
	set(d, "media", "audio");
	for (i = 0; i < j->npayloads; i++) {
		const jsdp_payload_t *p = &j->payloads[i];
		x = jsdp_el(ctx, "payload-type", NULL);
		set_number(x, "id", (unsigned long) p->id);
		if (*p->name) set(x, "name", p->name);
		set_number(x, "clockrate", (unsigned long) p->clockrate);
		if (p->channels > 1) set_number(x, "channels", (unsigned long) p->channels);
		for (k = 0; k < p->nparams; k++) jsdp_add(x, parameter(ctx, p->params[k].name, p->params[k].value));
		jsdp_add(d, x);
	}
	if (*j->ssrc) {
		x = jsdp_el(ctx, "source", JSDP_NS_SSMA);
		set(x, "ssrc", j->ssrc);
		if (*j->cname) jsdp_add(x, parameter(ctx, "cname", j->cname));
		if (*j->msid) jsdp_add(x, parameter(ctx, "msid", j->msid));
		jsdp_add(d, x);
	}
	if (j->rtcp_mux) jsdp_add(d, jsdp_el(ctx, "rtcp-mux", NULL));
	jsdp_add(content, d);

	t = jsdp_el(ctx, "transport", JSDP_NS_ICE_UDP);
	set(t, "ufrag", j->ufrag);
	set(t, "pwd", j->pwd);
	x = jsdp_el_text(ctx, "fingerprint", JSDP_NS_DTLS, j->fp_value);
	set(x, "hash", j->fp_hash);
	set(x, "setup", *j->fp_setup ? j->fp_setup : "actpass");
	jsdp_add(t, x);
	for (i = 0; i < j->ncandidates; i++) {
		const jsdp_candidate_t *c = &j->candidates[i];
		char id[16];
		snprintf(id, sizeof(id), "c%d", i + 1);
		x = jsdp_el(ctx, "candidate", NULL);
		set(x, "id", id);
		set(x, "foundation", c->foundation);
		set_number(x, "component", (unsigned long) c->component);
		set(x, "protocol", "udp");
		set_number(x, "priority", c->priority);
		set(x, "ip", c->ip);
		set_number(x, "port", (unsigned long) c->port);
		set(x, "type", c->type);
		set(x, "generation", "0");
		set(x, "network", "0");
		jsdp_add(t, x);
	}
	jsdp_add(content, t);
	jsdp_add(jingle, content);
	return jingle;
}

xmpp_stanza_t *jsdp_terminate(xmpp_ctx_t *ctx, const char *sid, const char *reason, const char *words)
{
	xmpp_stanza_t *jingle = jsdp_el(ctx, "jingle", JSDP_NS_JINGLE), *r = jsdp_el(ctx, "reason", NULL);
	set(jingle, "action", "session-terminate");
	set(jingle, "sid", sid);
	jsdp_add(r, jsdp_el(ctx, reason, NULL));
	if (words && *words) jsdp_add(r, jsdp_el_text(ctx, "text", NULL, words));
	jsdp_add(jingle, r);
	return jingle;
}

xmpp_stanza_t *jsdp_info(xmpp_ctx_t *ctx, const char *sid, const char *info)
{
	xmpp_stanza_t *jingle = jsdp_el(ctx, "jingle", JSDP_NS_JINGLE);
	set(jingle, "action", "session-info");
	set(jingle, "sid", sid);
	jsdp_add(jingle, jsdp_el(ctx, info, JSDP_NS_RTP_INFO));
	return jingle;
}
