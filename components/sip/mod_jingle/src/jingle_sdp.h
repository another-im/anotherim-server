/* Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0 */
/*
 * jingle_sdp.h -- one audio call between Jingle and SDP
 * (XEP-0166, 0167, 0176, 0320, 0338, 0339; RFC 8866, 8839, 8122)
 *
 *   Jingle  --jsdp_from_jingle-->  jsdp_t  --jsdp_to_sdp-->     SDP for the core
 *   SDP     --jsdp_from_sdp---->   jsdp_t  --jsdp_to_jingle-->  Jingle
 *
 * What a stranger's client sends goes into SDP only through jsdp_from_jingle,
 * and nothing gets into a jsdp_t from there that is not checked: every text
 * has its own narrow alphabet and length, every number its range, every
 * address is parsed. So no value can end a line of the SDP or be taken for
 * something else by the parser behind it.
 *
 * Only ICE with DTLS-SRTP, and one audio content; the other contents of a
 * session-initiate are counted and left out.
 *
 * No FreeSWITCH here: libstrophe's stanzas and libc. Licensed under the
 */
#ifndef JINGLE_SDP_H
#define JINGLE_SDP_H

#include <strophe.h>

#define JSDP_NS_JINGLE        "urn:xmpp:jingle:1"
#define JSDP_NS_RTP           "urn:xmpp:jingle:apps:rtp:1"
#define JSDP_NS_RTP_INFO      "urn:xmpp:jingle:apps:rtp:info:1"
#define JSDP_NS_SSMA          "urn:xmpp:jingle:apps:rtp:ssma:0"
#define JSDP_NS_GROUPING      "urn:xmpp:jingle:apps:grouping:0"
#define JSDP_NS_DTLS          "urn:xmpp:jingle:apps:dtls:0"
#define JSDP_NS_ICE_UDP       "urn:xmpp:jingle:transports:ice-udp:1"
#define JSDP_NS_JMI           "urn:xmpp:jingle-message:0"
#define JSDP_NS_HINTS         "urn:xmpp:hints"

#define JSDP_MAX_PAYLOADS   32
#define JSDP_MAX_PARAMS     16
#define JSDP_MAX_CANDIDATES 32
#define JSDP_SID_MAX        128

typedef struct {
	char name[33];
	char value[65];
} jsdp_param_t;

typedef struct {
	int id;
	char name[33];
	int clockrate;
	int channels;
	jsdp_param_t params[JSDP_MAX_PARAMS];
	int nparams;
} jsdp_payload_t;

typedef struct {
	char foundation[33];
	int component;
	unsigned int priority;
	char ip[46];		/* as inet_ntop writes it */
	int port;
	const char *type;	/* host, srflx, prflx or relay: never NULL, the core compares it unseen */
} jsdp_candidate_t;

typedef struct {
	char action[32];
	char sid[JSDP_SID_MAX + 1];

	/* the audio content */
	int has_audio;
	int others;		/* contents that are not it */
	char name[65];
	int by_responder;	/* creator='responder' */
	const char *direction;	/* sendrecv, sendonly, recvonly, inactive: of the party that sent it */
	jsdp_payload_t payloads[JSDP_MAX_PAYLOADS];
	int npayloads;
	int rtcp_mux;
	int bundle;		/* the peer grouped it (XEP-0338) */
	int ptime;

	char ufrag[257];
	char pwd[257];
	char fp_hash[8];	/* sha-256, sha-384, sha-512 */
	char fp_value[192];
	char fp_setup[8];	/* actpass, active, passive */
	jsdp_candidate_t candidates[JSDP_MAX_CANDIDATES];
	int ncandidates;

	/* our own sound's source, from the core's SDP (XEP-0339) */
	char ssrc[11];
	char cname[130];
	char msid[130];

	char reason[33];	/* session-terminate */
	char info[16];		/* session-info: ringing, hold, ... */
} jsdp_t;

/*
 * The <jingle/> element, checked. NULL when it is none or a value the call
 * cannot do without is wrong; *why is then a few words for the log.
 */
jsdp_t *jsdp_from_jingle(xmpp_stanza_t *jingle, const char **why);
/* Is the description there whole: a payload, ICE credentials, a fingerprint. NULL, or what is missing. */
const char *jsdp_incomplete(const jsdp_t *j);

/*
 * The SDP of a checked description. Candidates of the family (4 or 6) of the
 * address the core listens at alone, since its socket has one family; m= and
 * c= are those of the best of them. malloc'd.
 */
char *jsdp_to_sdp(const jsdp_t *j, int family);
int jsdp_candidates(const jsdp_t *j, int family);	/* how many of that family */
/* The candidates of a transport-info that are not there yet. How many were added. */
int jsdp_merge(jsdp_t *to, const jsdp_t *from);

/* The core's own SDP. NULL when it has no audio with ICE and DTLS. */
jsdp_t *jsdp_from_sdp(const char *sdp);
/* session-initiate and session-accept; action, sid, name and by_responder are the model's. */
xmpp_stanza_t *jsdp_to_jingle(xmpp_ctx_t *ctx, const jsdp_t *j, const char *role, const char *jid);
xmpp_stanza_t *jsdp_terminate(xmpp_ctx_t *ctx, const char *sid, const char *reason, const char *text);
xmpp_stanza_t *jsdp_info(xmpp_ctx_t *ctx, const char *sid, const char *info);

/* a new element, and one with text; a child given to its parent */
xmpp_stanza_t *jsdp_el(xmpp_ctx_t *ctx, const char *name, const char *ns);
xmpp_stanza_t *jsdp_el_text(xmpp_ctx_t *ctx, const char *name, const char *ns, const char *text);
void jsdp_add(xmpp_stanza_t *parent, xmpp_stanza_t *child);

#endif
