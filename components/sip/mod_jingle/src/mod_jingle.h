/* Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0 */
/*
 * mod_jingle.h -- the telephone gateway as a FreeSWITCH endpoint: the XMPP
 * component sip.<domain>, whose addresses are telephone numbers
 *
 *  - libstrophe runs on one thread of its own and is not thread safe. The
 *    channels' threads never touch the connection: they queue stanzas
 *    (jingle_queue), and that thread sends them.
 *  - Media is FreeSWITCH's core (switch_core_media): Jingle becomes SDP
 *    (jingle_sdp.c) and goes there, as mod_verto's JSON does. ICE,
 *    DTLS-SRTP, codecs, RTP and RFC 4733 digits are not here.
 *  - A call belongs to one account, and within it to one device: a stanza
 *    from anybody else is answered as if there were no such call.
 *  - Who may call is people.c's, asked before anything is answered.
 */
#ifndef MOD_JINGLE_H
#define MOD_JINGLE_H

#include <switch.h>
#include <strophe.h>
#include "jingle_sdp.h"
#include "people.h"

#define JINGLE_RESOURCE "sip"

typedef enum {
	CALL_OUTBOUND = (1 << 0),	/* from the telephone network to a person */
	CALL_PROPOSED = (1 << 1),	/* XEP-0353: every device rings, none has taken it */
	CALL_INITIATED = (1 << 2),	/* the session is there: it ends with session-terminate */
	CALL_ACCEPT_WAITS = (1 << 3),	/* accepted, and no candidate to send to yet */
	CALL_ANSWERED = (1 << 4),
	CALL_RINGING_SENT = (1 << 5),
	CALL_ENDED_BY_PEER = (1 << 6),
	CALL_RANG = (1 << 7)		/* a device said that it rings */
} call_flag_t;

typedef struct {
	switch_core_session_t *session;
	switch_channel_t *channel;
	switch_media_handle_t *smh;
	switch_core_media_params_t mparams;

	switch_mutex_t *mutex;		/* of all below */
	uint32_t flags;
	char sid[JSDP_SID_MAX + 1];
	char ours[1100];		/* +3725551234@sip.example.org/sip */
	char bare[ADDRESS_MAX];		/* the person */
	char peer[1100];		/* the device, "" until one takes the call */
	char key[ADDRESS_MAX + JSDP_SID_MAX + 2];
	jsdp_t *remote;
	time_t accept_until;
	const char *words;		/* why it ends, for the person; static text */
	unsigned int seq;
} call_t;

struct jingle_globals {
	switch_memory_pool_t *pool;
	switch_mutex_t *mutex;

	/* jingle.conf */
	char *domain;			/* sip.example.org */
	char *users;			/* example.org: whose people are told why not */
	char *password;
	char *server;
	int port;
	int debug;
	char *rtp_ip;
	char *ext_rtp_ip;
	char *people_file;
	char *caller;			/* our account at the operator; shown for a person without a number */
	char *state_file;		/* there while the component is connected: the healthcheck looks */
	char *trunk;			/* the operator's host; "": none */
	char *trunk_from;		/* more addresses of it, as the settings name them */
	char *trunk_file;		/* there while an address of it is known: the healthcheck looks */
	int trunk_seconds;		/* between two looks at its name */
	int trunk_near;			/* it may be on this host or in our own networks */

	people_t *people;
	switch_hash_t *calls;		/* call_t.key -> the channel's uuid */
	switch_hash_t *asked;		/* the people asked for a contact since the start */

	volatile int running;
	volatile int connected;
	switch_thread_t *thread;
	switch_thread_t *trunk_thread;
	char *trunk_xml;		/* acl.conf as it is now; under the mutex */
	switch_queue_t *queue;		/* xmpp_stanza_t * */
	xmpp_ctx_t *ctx;
	xmpp_conn_t *conn;
	char caps[64];
};
extern struct jingle_globals jingle;
extern switch_endpoint_interface_t *jingle_endpoint;

/* mod_jingle.c */
#define call_has(c, f) ((c)->flags & (f))
void call_set(call_t *c, uint32_t f);
/* clears f and says whether it was set: of two threads one gets a yes */
int call_take(call_t *c, uint32_t f);
/* A device takes the ringing call: the first one does (1), and is c->peer from then on. */
int call_taken_by(call_t *c, const char *device);
/* The call of this account and sid, its session read-locked (call_put). NULL: none. */
call_t *call_get(const char *bare, const char *sid);
void call_put(call_t *c);
/* A session-initiate, checked and allowed: the channel, which owns j then. */
switch_status_t call_new_inbound(const char *from, const char *ours, const char *number, jsdp_t *j);
switch_status_t call_initiate(call_t *c);
/* The peer's description is in c->remote: media up and the channel answered, or hung up. */
void call_accepted(call_t *c);
void call_hangup(call_t *c, switch_call_cause_t cause, const char *words);
switch_call_cause_t jingle_reason_to_cause(const char *reason);
int jingle_family(void);

/* jingle_xmpp.c */
void *SWITCH_THREAD_FUNC jingle_thread(switch_thread_t *thread, void *obj);
void jingle_queue(xmpp_stanza_t *st);
void jingle_send(call_t *c, xmpp_stanza_t *jingle_element);
/* XEP-0353, to the device or, before there is one, to the person */
void jingle_jmi(call_t *c, const char *action);
/* an ordinary message: why a call did not come about */
void jingle_tell(const char *ours, const char *to, const char *words);
void jingle_caps(void);
/* somebody's text for the log: printable, and at most 80 characters of it */
const char *jingle_shown(const char *s, char *buf, size_t len);

#endif
