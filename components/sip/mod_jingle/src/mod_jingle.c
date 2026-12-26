/* Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0 */
/*
 * mod_jingle.c -- the endpoint: configuration, channels, media
 *
 *   a person calls a number    session-initiate -> a channel in the context
 *                              from-xmpp, its destination the number
 *   the network calls a person bridge jingle/called in that call's dialplan:
 *                              the number is read off the call itself, and
 *                              whose it is, people.c knows
 */
#include <netdb.h>
#include "mod_jingle.h"
#include "trunk.h"

SWITCH_MODULE_LOAD_FUNCTION(mod_jingle_load);
SWITCH_MODULE_SHUTDOWN_FUNCTION(mod_jingle_shutdown);
SWITCH_MODULE_DEFINITION(mod_jingle, mod_jingle_load, mod_jingle_shutdown, NULL);

#define CODECS "opus,PCMA,PCMU"
#define CANDIDATE_WAIT_MS 4000
/* no sound at all for so long, not even silence: the device or the network is gone */
#define MEDIA_TIMEOUT_MS "60000"
#define NO_NETWORK "The telephone network cannot be reached at the moment."

struct jingle_globals jingle;
switch_endpoint_interface_t *jingle_endpoint;

int jingle_family(void) { return strchr(jingle.rtp_ip, ':') ? 6 : 4; }

/* ---- the calls ---- */

void call_set(call_t *c, uint32_t f)
{
	switch_mutex_lock(c->mutex);
	c->flags |= f;
	switch_mutex_unlock(c->mutex);
}

int call_take(call_t *c, uint32_t f)
{
	int was;
	switch_mutex_lock(c->mutex);
	was = (c->flags & f) != 0;
	c->flags &= ~f;
	switch_mutex_unlock(c->mutex);
	return was;
}

int call_taken_by(call_t *c, const char *device)
{
	int first;
	switch_mutex_lock(c->mutex);
	if ((first = (c->flags & CALL_PROPOSED) != 0)) {
		c->flags = (c->flags & ~CALL_PROPOSED) | CALL_INITIATED;
		switch_copy_string(c->peer, device, sizeof(c->peer));
	}
	switch_mutex_unlock(c->mutex);
	return first;
}

static void call_register(call_t *c)
{
	snprintf(c->key, sizeof(c->key), "%s %s", c->bare, c->sid);
	switch_mutex_lock(jingle.mutex);
	switch_core_hash_insert(jingle.calls, c->key, switch_core_session_get_uuid(c->session));
	switch_mutex_unlock(jingle.mutex);
}

static void call_forget(call_t *c)
{
	switch_mutex_lock(jingle.mutex);
	if (*c->key) switch_core_hash_delete(jingle.calls, c->key);
	*c->key = '\0';
	switch_mutex_unlock(jingle.mutex);
}

call_t *call_get(const char *bare, const char *sid)
{
	char key[ADDRESS_MAX + JSDP_SID_MAX + 2], uuid[SWITCH_UUID_FORMATTED_LENGTH + 1] = "";
	switch_core_session_t *s;
	const char *found;
	call_t *c;

	snprintf(key, sizeof(key), "%s %s", bare, sid);
	switch_mutex_lock(jingle.mutex);
	if ((found = switch_core_hash_find(jingle.calls, key))) switch_copy_string(uuid, found, sizeof(uuid));
	switch_mutex_unlock(jingle.mutex);
	if (!*uuid || !(s = switch_core_session_locate(uuid))) return NULL;
	if ((c = switch_core_session_get_private(s))) return c;
	switch_core_session_rwunlock(s);
	return NULL;
}

void call_put(call_t *c) { switch_core_session_rwunlock(c->session); }

void call_hangup(call_t *c, switch_call_cause_t cause, const char *words)
{
	switch_mutex_lock(c->mutex);
	if (!c->words) c->words = words;
	switch_mutex_unlock(c->mutex);
	switch_channel_hangup(c->channel, cause);
}

static const char *cause_to_reason(switch_call_cause_t cause, int answered, int outbound)
{
	switch (cause) {
	case SWITCH_CAUSE_USER_BUSY:
	case SWITCH_CAUSE_BUSY_EVERYWHERE:
		return "busy";
	case SWITCH_CAUSE_CALL_REJECTED:
	case SWITCH_CAUSE_DECLINE:
	case SWITCH_CAUSE_OUTGOING_CALL_BARRED:
		return "decline";
	case SWITCH_CAUSE_NO_ANSWER:
	case SWITCH_CAUSE_NO_USER_RESPONSE:
	case SWITCH_CAUSE_RECOVERY_ON_TIMER_EXPIRE:
	case SWITCH_CAUSE_PROGRESS_TIMEOUT:
		return "timeout";
	case SWITCH_CAUSE_ALLOTTED_TIMEOUT:
		return "expired";
	case SWITCH_CAUSE_UNALLOCATED_NUMBER:
	case SWITCH_CAUSE_NO_ROUTE_DESTINATION:
	case SWITCH_CAUSE_INVALID_NUMBER_FORMAT:
	case SWITCH_CAUSE_NUMBER_CHANGED:
	case SWITCH_CAUSE_SUBSCRIBER_ABSENT:
		return "gone";
	case SWITCH_CAUSE_INCOMPATIBLE_DESTINATION:
		return "failed-application";
	case SWITCH_CAUSE_MEDIA_TIMEOUT:
	case SWITCH_CAUSE_NETWORK_OUT_OF_ORDER:
	case SWITCH_CAUSE_DESTINATION_OUT_OF_ORDER:
	case SWITCH_CAUSE_GATEWAY_DOWN:
	case SWITCH_CAUSE_SYSTEM_SHUTDOWN:
		return "connectivity-error";
	case SWITCH_CAUSE_ORIGINATOR_CANCEL:
	case SWITCH_CAUSE_LOSE_RACE:
		return "cancel";
	case SWITCH_CAUSE_NORMAL_CLEARING:
	case SWITCH_CAUSE_NORMAL_UNSPECIFIED:
		return answered ? "success" : outbound ? "cancel" : "decline";
	default:
		return answered ? "success" : "general-error";
	}
}

switch_call_cause_t jingle_reason_to_cause(const char *reason)
{
	if (!strcmp(reason, "busy")) return SWITCH_CAUSE_USER_BUSY;
	if (!strcmp(reason, "decline")) return SWITCH_CAUSE_CALL_REJECTED;
	if (!strcmp(reason, "cancel")) return SWITCH_CAUSE_ORIGINATOR_CANCEL;
	if (!strcmp(reason, "timeout") || !strcmp(reason, "expired")) return SWITCH_CAUSE_NO_ANSWER;
	if (!strcmp(reason, "connectivity-error")) return SWITCH_CAUSE_NETWORK_OUT_OF_ORDER;
	if (!*reason || !strcmp(reason, "success") || !strcmp(reason, "gone")) return SWITCH_CAUSE_NORMAL_CLEARING;
	if (strstr(reason, "failed-") || strstr(reason, "unsupported-") || !strcmp(reason, "incompatible-parameters") || !strcmp(reason, "media-error"))
		return SWITCH_CAUSE_INCOMPATIBLE_DESTINATION;
	return SWITCH_CAUSE_NORMAL_TEMPORARY_FAILURE;
}

/* ---- media ---- */

static call_t *call_attach(switch_core_session_t *session)
{
	call_t *c = switch_core_session_alloc(session, sizeof(*c));
	switch_memory_pool_t *pool = switch_core_session_get_pool(session);
	switch_core_media_params_t *mp;

	c->session = session;
	c->channel = switch_core_session_get_channel(session);
	switch_mutex_init(&c->mutex, SWITCH_MUTEX_NESTED, pool);
	switch_core_session_add_stream(session, NULL);
	switch_core_session_set_private(session, c);
	if (switch_media_handle_create(&c->smh, session, &c->mparams) != SWITCH_STATUS_SUCCESS) return NULL;

	mp = switch_core_media_get_mparams(c->smh);
	mp->rtpip = switch_core_strdup(pool, jingle.rtp_ip);
	if (jingle_family() == 6) mp->rtpip6 = mp->rtpip; else mp->rtpip4 = mp->rtpip;
	/* always the outside address: no peer counts as local */
	mp->extrtpip = mp->extsipip = switch_core_strdup(pool, jingle.ext_rtp_ip);
	mp->local_network = "none";
	mp->inbound_codec_string = CODECS;
	mp->outbound_codec_string = CODECS;
	mp->timer_name = "soft";
	mp->sdp_username = "sip";

	switch_channel_set_cap(c->channel, CC_JITTERBUFFER);
	switch_channel_set_cap(c->channel, CC_FS_RTP);
	switch_media_handle_set_media_flag(c->smh, SCMF_SUPPRESS_CNG);
	/* which addresses are taken is jingle_sdp.c's decision, made before */
	switch_core_media_add_ice_acl(session, SWITCH_MEDIA_TYPE_AUDIO, jingle_family() == 6 ? "any_v6.auto" : "any_v4.auto");
	switch_channel_set_variable(c->channel, "media_timeout", MEDIA_TIMEOUT_MS);
	switch_channel_set_variable(c->channel, "media_webrtc", "true");
	switch_channel_set_variable(c->channel, "absolute_codec_string", CODECS);
	switch_core_session_set_ice(session);
	switch_core_media_check_dtmf_type(session);
	return c;
}

/* the peer's description to the core, and RTP up */
static switch_status_t call_media(call_t *c, switch_sdp_type_t type)
{
	uint8_t proceed = 0;
	char *sdp;
	const char *r_sdp;

	switch_mutex_lock(c->mutex);
	sdp = c->remote ? jsdp_to_sdp(c->remote, jingle_family()) : NULL;
	switch_mutex_unlock(c->mutex);
	if (!sdp) return SWITCH_STATUS_FALSE;
	r_sdp = switch_core_session_strdup(c->session, sdp);
	free(sdp);
	switch_channel_set_variable(c->channel, SWITCH_R_SDP_VARIABLE, r_sdp);

	if (type == SDP_OFFER) switch_core_media_prepare_codecs(c->session, SWITCH_TRUE);
	if (!switch_core_media_negotiate_sdp(c->session, r_sdp, &proceed, type)) return SWITCH_STATUS_FALSE;
	if (type == SDP_OFFER) {
		if (switch_core_media_choose_ports(c->session, SWITCH_TRUE, SWITCH_FALSE) != SWITCH_STATUS_SUCCESS) return SWITCH_STATUS_FALSE;
		switch_core_media_gen_local_sdp(c->session, SDP_ANSWER, NULL, 0, NULL, 0);
	}
	return switch_core_media_activate_rtp(c->session);
}

/* our description, as the core made it */
static switch_status_t call_describe(call_t *c, const char *action)
{
	switch_core_media_params_t *mp = switch_core_media_get_mparams(c->smh);
	jsdp_t *j = jsdp_from_sdp(mp->local_sdp_str);

	if (!j) {
		switch_log_printf(SWITCH_CHANNEL_SESSION_LOG(c->session), SWITCH_LOG_ERROR, "the core gave no description with ICE and DTLS\n");
		return SWITCH_STATUS_FALSE;
	}
	switch_copy_string(j->action, action, sizeof(j->action));
	switch_copy_string(j->sid, c->sid, sizeof(j->sid));
	switch_mutex_lock(c->mutex);
	if (c->remote) {	/* an answer names the content as the offer did */
		switch_copy_string(j->name, c->remote->name, sizeof(j->name));
		j->by_responder = c->remote->by_responder;
		j->bundle = c->remote->bundle;
	} else {
		j->bundle = 1;
	}
	switch_mutex_unlock(c->mutex);
	jingle_send(c, jsdp_to_jingle(jingle.ctx, j, call_has(c, CALL_OUTBOUND) ? "initiator" : "responder", c->ours));
	free(j);
	return SWITCH_STATUS_SUCCESS;
}

switch_status_t call_initiate(call_t *c)
{
	/* the caller hung up in this very moment: the device, which said proceed, waits for nothing */
	if (!switch_channel_up(c->channel)) {
		jingle_jmi(c, "retract");
		return SWITCH_STATUS_SUCCESS;
	}
	return call_describe(c, "session-initiate");
}

void call_accepted(call_t *c)
{
	if (call_media(c, SDP_ANSWER) == SWITCH_STATUS_SUCCESS) {
		call_set(c, CALL_ANSWERED);
		switch_channel_mark_answered(c->channel);
	} else {
		call_hangup(c, SWITCH_CAUSE_INCOMPATIBLE_DESTINATION, NULL);
	}
}

static int candidates(call_t *c)
{
	int n;
	switch_mutex_lock(c->mutex);
	n = c->remote ? jsdp_candidates(c->remote, jingle_family()) : 0;
	switch_mutex_unlock(c->mutex);
	return n;
}

/* the network's side answered: so do we */
static switch_status_t call_answer(call_t *c)
{
	int waited;
	for (waited = 0; !candidates(c) && waited < CANDIDATE_WAIT_MS && switch_channel_up(c->channel); waited += 50) switch_yield(50000);
	if (call_media(c, SDP_OFFER) != SWITCH_STATUS_SUCCESS || call_describe(c, "session-accept") != SWITCH_STATUS_SUCCESS) {
		call_hangup(c, SWITCH_CAUSE_INCOMPATIBLE_DESTINATION, NULL);
		return SWITCH_STATUS_FALSE;
	}
	call_set(c, CALL_ANSWERED);
	people_answered(jingle.people, switch_core_session_get_uuid(c->session), time(NULL));
	return SWITCH_STATUS_SUCCESS;
}

/* ---- a call begins ---- */

switch_status_t call_new_inbound(const char *from, const char *ours, const char *number, jsdp_t *j)
{
	switch_core_session_t *session;
	switch_caller_profile_t *profile;
	char shown[NUMBER_MAX] = "", a[96], b[32], *sdp;
	const char *uuid;
	call_t *c;

	if (strlen(from) >= sizeof(c->peer) || strlen(ours) >= sizeof(c->ours)) return SWITCH_STATUS_FALSE;
	if (!(session = switch_core_session_request(jingle_endpoint, SWITCH_CALL_DIRECTION_INBOUND, SOF_NONE, NULL))) return SWITCH_STATUS_FALSE;
	uuid = switch_core_session_get_uuid(session);
	if (!(c = call_attach(session)) || !(sdp = jsdp_to_sdp(j, jingle_family()))) goto fail;

	switch_copy_string(c->sid, j->sid, sizeof(c->sid));
	switch_copy_string(c->peer, from, sizeof(c->peer));
	switch_copy_string(c->ours, ours, sizeof(c->ours));
	snprintf(c->bare, sizeof(c->bare), "%.*s", (int) strcspn(from, "/"), from);
	c->flags = CALL_INITIATED;
	switch_core_media_set_sdp_codec_string(session, sdp, SDP_OFFER);
	free(sdp);

	/* asked again, and counted: two calls that came together do not both pass a limit of one */
	if (people_begin(jingle.people, uuid, c->bare, number, time(NULL)) != PEOPLE_OK) goto fail;
	people_number(jingle.people, c->bare, shown, sizeof(shown));

	switch_channel_set_name(c->channel, "jingle/call");
	/* no address of a person goes into the dialplan: numbers alone */
	profile = switch_caller_profile_new(switch_core_session_get_pool(session), "jingle", "XML", NULL, *shown ? shown : jingle.caller,
		NULL, NULL, NULL, NULL, "mod_jingle", "from-xmpp", number);
	switch_channel_set_caller_profile(c->channel, profile);
	c->remote = j;
	call_register(c);
	switch_channel_set_state(c->channel, CS_INIT);
	switch_log_printf(SWITCH_CHANNEL_LOG, SWITCH_LOG_NOTICE, "%s calls %s\n", jingle_shown(c->bare, a, sizeof(a)), number_short(number, b, sizeof(b)));
	if (switch_core_session_thread_launch(session) == SWITCH_STATUS_SUCCESS) return SWITCH_STATUS_SUCCESS;
	call_forget(c);
	c->remote = NULL;
	people_end(jingle.people, uuid, time(NULL));
fail:
	switch_core_session_destroy(&session);
	return SWITCH_STATUS_FALSE;
}

/* our account's name at the operator, with or without a + */
static int is_account(const char *user)
{
	const char *a = jingle.caller;
	return *a && user && !strcmp(user + (*user == '+'), a + (*a == '+'));
}

/*
 * Whom the operator's call is for: the number it was sent to. A registered
 * trunk is called by our account's name instead, which may itself be
 * somebody's number: then To says it, and the account's own person has what
 * is nobody else's.
 */
static int called(switch_core_session_t *from, char *person, size_t len)
{
	switch_channel_t *channel;
	switch_caller_profile_t *profile;
	const char *sent, *to;
	if (!from || !(channel = switch_core_session_get_channel(from)) || !(profile = switch_channel_get_caller_profile(channel))) return 0;
	sent = profile->destination_number;
	to = switch_channel_get_variable(channel, "sip_to_user");
	if (is_account(sent) && people_by_number(jingle.people, to, person, len)) return 1;
	return people_by_number(jingle.people, sent, person, len) || people_by_number(jingle.people, to, person, len);
}

static switch_call_cause_t jingle_outgoing(switch_core_session_t *session, switch_event_t *vars, switch_caller_profile_t *out,
	switch_core_session_t **new_session, switch_memory_pool_t **pool, switch_originate_flag_t flags, switch_call_cause_t *cancel)
{
	switch_core_session_t *s;
	char person[ADDRESS_MAX], caller[NUMBER_MAX], sid[SWITCH_UUID_FORMATTED_LENGTH + 1], a[96], b[32];
	call_t *c;

	*new_session = NULL;
	if (!out || !called(session, person, sizeof(person))) {
		switch_log_printf(SWITCH_CHANNEL_LOG, SWITCH_LOG_NOTICE, "a call from outside for a number that is nobody's\n");
		return SWITCH_CAUSE_UNALLOCATED_NUMBER;
	}
	if (!jingle.connected) return SWITCH_CAUSE_NETWORK_OUT_OF_ORDER;
	if (!(s = switch_core_session_request(jingle_endpoint, SWITCH_CALL_DIRECTION_OUTBOUND, flags, pool))) return SWITCH_CAUSE_SWITCH_CONGESTION;
	if (!(c = call_attach(s))) {
		switch_core_session_destroy(&s);
		return SWITCH_CAUSE_DESTINATION_OUT_OF_ORDER;
	}
	c->flags = CALL_OUTBOUND;
	switch_uuid_str(sid, sizeof(sid));
	switch_copy_string(c->sid, sid, sizeof(c->sid));
	switch_copy_string(c->bare, person, sizeof(c->bare));
	/* what the operator sends as the caller becomes an address: a number, or nobody */
	if (!number_caller(out->caller_id_number, caller, sizeof(caller))) switch_copy_string(caller, "anonymous", sizeof(caller));
	snprintf(c->ours, sizeof(c->ours), "%s@%s/" JINGLE_RESOURCE, caller, jingle.domain);

	switch_channel_set_name(c->channel, "jingle/call");
	switch_channel_set_caller_profile(c->channel, switch_caller_profile_clone(s, out));
	call_register(c);
	switch_channel_set_state(c->channel, CS_INIT);
	switch_log_printf(SWITCH_CHANNEL_LOG, SWITCH_LOG_NOTICE, "%s is called by %s\n", jingle_shown(person, a, sizeof(a)),
		*caller == '+' ? number_short(caller, b, sizeof(b)) : caller);
	*new_session = s;
	return SWITCH_CAUSE_SUCCESS;
}

/* ---- the channel's states ---- */

static switch_status_t on_init(switch_core_session_t *session)
{
	call_t *c = switch_core_session_get_private(session);

	if (!call_has(c, CALL_OUTBOUND)) return SWITCH_STATUS_SUCCESS;
	switch_core_media_prepare_codecs(session, SWITCH_TRUE);
	if (switch_core_media_choose_ports(session, SWITCH_TRUE, SWITCH_FALSE) != SWITCH_STATUS_SUCCESS) {
		call_hangup(c, SWITCH_CAUSE_SWITCH_CONGESTION, NULL);
		return SWITCH_STATUS_FALSE;
	}
	switch_core_media_gen_local_sdp(session, SDP_OFFER, NULL, 0, NULL, 0);
	call_set(c, CALL_PROPOSED);
	jingle_jmi(c, "propose");
	/* it rings for the caller at once: a sleeping phone is being woken */
	switch_channel_mark_ring_ready(c->channel);
	return SWITCH_STATUS_SUCCESS;
}

static switch_status_t on_hangup(switch_core_session_t *session)
{
	call_t *c = switch_core_session_get_private(session);
	switch_call_cause_t cause = switch_channel_get_cause(switch_core_session_get_channel(session));
	int outbound, answered;
	const char *words;
	char a[96];

	if (!c) return SWITCH_STATUS_SUCCESS;
	outbound = call_has(c, CALL_OUTBOUND) != 0;
	answered = call_has(c, CALL_ANSWERED) != 0;
	words = c->words;
	if (!words && !outbound && (cause == SWITCH_CAUSE_GATEWAY_DOWN || cause == SWITCH_CAUSE_INVALID_GATEWAY || cause == SWITCH_CAUSE_NETWORK_OUT_OF_ORDER
		|| cause == SWITCH_CAUSE_DESTINATION_OUT_OF_ORDER || cause == SWITCH_CAUSE_SWITCH_CONGESTION))
		words = NO_NETWORK;
	if (!words && !outbound && (cause == SWITCH_CAUSE_UNALLOCATED_NUMBER || cause == SWITCH_CAUSE_NO_ROUTE_DESTINATION || cause == SWITCH_CAUSE_NUMBER_CHANGED))
		words = "This number is not in service.";

	if (call_has(c, CALL_ENDED_BY_PEER)) {
		words = NULL;
	} else if (call_has(c, CALL_INITIATED)) {
		jingle_send(c, jsdp_terminate(jingle.ctx, c->sid, cause_to_reason(cause, answered, outbound), words));
	} else if (call_take(c, CALL_PROPOSED)) {
		jingle_jmi(c, "retract");
	}
	jingle_tell(c->ours, c->bare, words);
	call_forget(c);
	people_end(jingle.people, switch_core_session_get_uuid(session), time(NULL));
	switch_log_printf(SWITCH_CHANNEL_LOG, SWITCH_LOG_NOTICE, "%s: the call is over (%s%s%s)\n", jingle_shown(c->bare, a, sizeof(a)),
		answered ? "" : "not answered, ", outbound && !answered && !call_has(c, CALL_RANG) ? "no device rang, " : "", switch_channel_cause2str(cause));
	return SWITCH_STATUS_SUCCESS;
}

static switch_status_t on_destroy(switch_core_session_t *session)
{
	call_t *c = switch_core_session_get_private(session);
	if (c) {
		switch_mutex_lock(c->mutex);
		free(c->remote);
		c->remote = NULL;
		switch_mutex_unlock(c->mutex);
	}
	switch_media_handle_destroy(session);
	return SWITCH_STATUS_SUCCESS;
}

static switch_state_handler_table_t states = {
	/*.on_init */ on_init,
	/*.on_routing */ NULL,
	/*.on_execute */ NULL,
	/*.on_hangup */ on_hangup,
	/*.on_exchange_media */ NULL,
	/*.on_soft_execute */ NULL,
	/*.on_consume_media */ NULL,
	/*.on_hibernate */ NULL,
	/*.on_reset */ NULL,
	/*.on_park */ NULL,
	/*.on_reporting */ NULL,
	/*.on_destroy */ on_destroy
};

/* ---- the core's io ---- */

static switch_status_t read_frame(switch_core_session_t *s, switch_frame_t **frame, switch_io_flag_t flags, int stream)
{
	return switch_core_media_read_frame(s, frame, flags, stream, SWITCH_MEDIA_TYPE_AUDIO);
}

static switch_status_t write_frame(switch_core_session_t *s, switch_frame_t *frame, switch_io_flag_t flags, int stream)
{
	return switch_core_media_write_frame(s, frame, flags, stream, SWITCH_MEDIA_TYPE_AUDIO);
}

static switch_status_t kill_channel(switch_core_session_t *s, int sig)
{
	if (!switch_core_media_ready(s, SWITCH_MEDIA_TYPE_AUDIO)) return SWITCH_STATUS_SUCCESS;
	if (sig == SWITCH_SIG_BREAK) switch_core_media_break(s, SWITCH_MEDIA_TYPE_AUDIO);
	else if (sig == SWITCH_SIG_KILL) switch_core_media_kill_socket(s, SWITCH_MEDIA_TYPE_AUDIO);
	return SWITCH_STATUS_SUCCESS;
}

static switch_status_t send_dtmf(switch_core_session_t *s, const switch_dtmf_t *dtmf)
{
	switch_rtp_t *rtp = switch_core_media_get_rtp_session(s, SWITCH_MEDIA_TYPE_AUDIO);
	return rtp && switch_rtp_ready(rtp) ? switch_rtp_queue_rfc2833(rtp, dtmf) : SWITCH_STATUS_FALSE;
}

static switch_status_t receive_message(switch_core_session_t *s, switch_core_session_message_t *msg)
{
	call_t *c = switch_core_session_get_private(s);

	if (!c || switch_channel_down(c->channel)) return SWITCH_STATUS_FALSE;
	switch (msg->message_id) {
	case SWITCH_MESSAGE_INDICATE_RINGING:
	case SWITCH_MESSAGE_INDICATE_PROGRESS:
		if (!call_has(c, CALL_OUTBOUND | CALL_ANSWERED | CALL_RINGING_SENT)) {
			call_set(c, CALL_RINGING_SENT);
			jingle_send(c, jsdp_info(jingle.ctx, c->sid, "ringing"));
		}
		break;
	case SWITCH_MESSAGE_INDICATE_ANSWER:
		if (!call_has(c, CALL_OUTBOUND | CALL_ANSWERED)) return call_answer(c);
		break;
	default:
		break;
	}
	return SWITCH_STATUS_SUCCESS;
}

static switch_jb_t *get_jb(switch_core_session_t *s, switch_media_type_t type) { return switch_core_media_get_jb(s, type); }

static switch_io_routines_t io = {
	/*.outgoing_channel */ jingle_outgoing,
	/*.read_frame */ read_frame,
	/*.write_frame */ write_frame,
	/*.kill_channel */ kill_channel,
	/*.send_dtmf */ send_dtmf,
	/*.receive_message */ receive_message,
	/*.receive_event */ NULL,
	/*.state_change */ NULL,
	/*.read_video_frame */ NULL,
	/*.write_video_frame */ NULL,
	/*.read_text_frame */ NULL,
	/*.write_text_frame */ NULL,
	/*.state_run */ NULL,
	/*.get_jb */ get_jb
};

/* ---- the log ----
 *
 * FreeSWITCH in a container has no console, and the core's own lines have
 * whole numbers and addresses. So what is printed is this module's lines,
 * the trunk's registration when it fails, and the core's worst; all of it
 * with debug.
 */
static switch_status_t on_log_line(const switch_log_node_t *node, switch_log_level_t level)
{
	static const char *const ours[] = { "mod_jingle.c", "jingle_xmpp.c", NULL };
	const char *line = zstr(node->content) ? "" : node->content + strspn(node->content, " ");
	/* (level 0 is the console's chatter; and the core's words about a channel carry the name of our file) */
	int i, wanted = jingle.debug || (node->level <= SWITCH_LOG_CRIT && node->level > SWITCH_LOG_CONSOLE);

	if (!jingle.debug && (!strncmp(line, "Hangup ", 7) || !strncmp(line, "Ring-Ready ", 11) || !strncmp(line, "Channel [", 9))) return SWITCH_STATUS_SUCCESS;
	for (i = 0; ours[i] && !wanted; i++) wanted = node->level <= SWITCH_LOG_NOTICE && !strcmp(node->file, ours[i]);
	if (!wanted) wanted = node->level <= SWITCH_LOG_WARNING && !strcmp(node->file, "sofia_reg.c");
	if (wanted && *line) {
		time_t t = (time_t) (node->timestamp / 1000000);
		struct tm tm;
		char at[32];
		size_t n = strcspn(line, "\r\n");
		strftime(at, sizeof(at), "%Y-%m-%d %H:%M:%S", gmtime_r(&t, &tm));
		if (jingle.debug) fprintf(stderr, "%s [%s] %s:%d %.*s\n", at, switch_log_level2str(node->level), node->file, node->line, (int) n, line);
		else fprintf(stderr, "%s [%s] %.*s\n", at, switch_log_level2str(node->level), (int) n, line);
	}
	return SWITCH_STATUS_SUCCESS;
}

/* ---- the operator's addresses ----
 *
 * Calls are taken from them alone (apply-inbound-acl in freeswitch.xml). The
 * name may have none yet when we start, after a power cut for one, and may
 * have another tomorrow: it is looked up again and again, and FreeSWITCH
 * makes its lists anew when something changed. A list is asked at the
 * beginning of a call and at no other time, so a running one stays.
 */

/* the core asks for acl.conf */
static switch_xml_t trunk_config(const char *section, const char *tag_name, const char *key_name, const char *key_value, switch_event_t *params, void *data)
{
	char *xml = NULL;
	if (!key_value || strcmp(key_value, "acl.conf")) return NULL;
	switch_mutex_lock(jingle.mutex);
	if (jingle.trunk_xml) xml = strdup(jingle.trunk_xml);
	switch_mutex_unlock(jingle.mutex);
	return xml ? switch_xml_parse_str_dynamic(xml, SWITCH_FALSE) : NULL;	/* (it frees the text) */
}

/* the addresses the name has now; unfit: one it has that no operator can be at, "" */
static int trunk_look(char ips[][46], int max, char *unfit, size_t len)
{
	trunk_net_t own[16];
	struct addrinfo hints = { .ai_family = AF_UNSPEC, .ai_socktype = SOCK_DGRAM }, *all, *a;
	int n = 0, nown = trunk_own(own, 16);

	*unfit = '\0';
	if (getaddrinfo(jingle.trunk, NULL, &hints, &all)) return 0;
	for (a = all; a && n < max; a = a->ai_next) {
		const void *at = a->ai_family == AF_INET ? (void *) &((struct sockaddr_in *) a->ai_addr)->sin_addr
			: a->ai_family == AF_INET6 ? (void *) &((struct sockaddr_in6 *) a->ai_addr)->sin6_addr : NULL;
		if (!at || !inet_ntop(a->ai_family, at, ips[n], 46)) continue;
		if (trunk_fit(ips[n], own, nown, jingle.trunk_near)) n++;
		else switch_copy_string(unfit, ips[n], len);
	}
	freeaddrinfo(all);
	return n;
}

/* a registration that failed for want of an address is tried again after half a minute and more: now is better */
static void trunk_register(void)
{
	switch_stream_handle_t stream = { 0 };
	SWITCH_STANDARD_STREAM(stream);
	switch_api_execute("sofia", "profile trunk register trunk", NULL, &stream);
	switch_safe_free(stream.data);
}

static void *SWITCH_THREAD_FUNC trunk_run(switch_thread_t *thread, void *obj)
{
	static trunk_t t;
	char ips[TRUNK_MAX][46], unfit[46], said[46] = "", bad[46], *xml;
	int first = 1, waited = 0, i;
	FILE *f;

	while (jingle.running) {
		int changed = *jingle.trunk ? trunk_looked(&t, ips, trunk_look(ips, TRUNK_MAX, unfit, sizeof(unfit))) : 0;
		if (!*jingle.trunk) *unfit = '\0';
		if (*unfit && strcmp(unfit, said)) {
			switch_log_printf(SWITCH_CHANNEL_LOG, SWITCH_LOG_WARNING, "the operator's name %s leads to %s, where no operator can be: no call is taken from there "
				"(a filter in the DNS answers 0.0.0.0; for a PBX beside us, SIP_NEAR=1)\n", jingle.trunk, unfit);
			switch_copy_string(said, unfit, sizeof(said));
		}
		if ((changed || first) && (xml = trunk_lists(&t, jingle.trunk_from, bad, sizeof(bad)))) {
			if (first && *bad) switch_log_printf(SWITCH_CHANNEL_LOG, SWITCH_LOG_WARNING, "SIP_FROM: '%s' is no address or network: left out\n", bad);
			switch_mutex_lock(jingle.mutex);
			free(jingle.trunk_xml);
			jingle.trunk_xml = xml;
			switch_mutex_unlock(jingle.mutex);
			switch_load_network_lists(SWITCH_TRUE);
			if (t.n) {
				char line[512];
				size_t len = 0;
				for (i = 0; i < t.n && len < sizeof(line); i++) len += (size_t) snprintf(line + len, sizeof(line) - len, " %s", t.at[i].ip);
				switch_log_printf(SWITCH_CHANNEL_LOG, SWITCH_LOG_NOTICE, "the operator is at%s: its calls are taken from there\n", line);
				if ((f = fopen(jingle.trunk_file, "w"))) fclose(f);
				if (waited) trunk_register();
				waited = 0;
			} else if (*jingle.trunk && zstr(jingle.trunk_from)) {
				switch_log_printf(SWITCH_CHANNEL_LOG, SWITCH_LOG_WARNING, "the operator's name %s has no address we can take calls from: its calls to us are refused until it has one, "
					"or SIP_FROM names it; trying on\n", jingle.trunk);
			}
			first = 0;
			waited = !t.n;
		}
		/* nothing known yet: soon again */
		for (i = 0; i < 10 * (t.n || !*jingle.trunk || jingle.trunk_seconds < 5 ? jingle.trunk_seconds : 5) && jingle.running; i++) switch_yield(100000);
	}
	return NULL;
}

/* ---- load ---- */

static switch_status_t configure(void)
{
	switch_xml_t cfg, xml, param;
	struct { const char *name; char **to; } want[] = {
		{ "domain", &jingle.domain }, { "users", &jingle.users }, { "server", &jingle.server }, { "password", &jingle.password },
		{ "rtp-ip", &jingle.rtp_ip }, { "ext-rtp-ip", &jingle.ext_rtp_ip }, { "people", &jingle.people_file }, { "caller", &jingle.caller },
		{ "state", &jingle.state_file },
		{ "trunk", &jingle.trunk }, { "trunk-from", &jingle.trunk_from }, { "trunk-state", &jingle.trunk_file }
	};
	size_t i;

	if (!(xml = switch_xml_open_cfg("jingle.conf", &cfg, NULL))) return SWITCH_STATUS_FALSE;
	for (param = switch_xml_child(switch_xml_child(cfg, "settings"), "param"); param; param = param->next) {
		const char *name = switch_xml_attr_soft(param, "name"), *value = switch_xml_attr_soft(param, "value");
		if (!strcmp(name, "port")) jingle.port = atoi(value);
		if (!strcmp(name, "debug")) jingle.debug = switch_true(value);
		if (!strcmp(name, "trunk-seconds")) jingle.trunk_seconds = atoi(value);
		if (!strcmp(name, "trunk-near")) jingle.trunk_near = switch_true(value);
		for (i = 0; i < sizeof(want) / sizeof(*want); i++) if (!strcmp(name, want[i].name)) *want[i].to = switch_core_strdup(jingle.pool, value);
	}
	switch_xml_free(xml);
	for (i = 0; i < sizeof(want) / sizeof(*want); i++) {
		if (zstr(*want[i].to) && want[i].to != &jingle.caller && want[i].to != &jingle.trunk && want[i].to != &jingle.trunk_from) {
			switch_log_printf(SWITCH_CHANNEL_LOG, SWITCH_LOG_CRIT, "jingle.conf has no %s\n", want[i].name);
			return SWITCH_STATUS_FALSE;
		}
	}
	if (!jingle.caller) jingle.caller = "";
	if (!jingle.trunk) jingle.trunk = "";
	if (!jingle.trunk_from) jingle.trunk_from = "";
	if (jingle.trunk_seconds < 1) jingle.trunk_seconds = 60;
	return jingle.port > 0 && jingle.port < 65536 ? SWITCH_STATUS_SUCCESS : SWITCH_STATUS_FALSE;
}

SWITCH_MODULE_LOAD_FUNCTION(mod_jingle_load)
{
	switch_threadattr_t *attr = NULL;

	memset(&jingle, 0, sizeof(jingle));
	jingle.pool = pool;
	switch_mutex_init(&jingle.mutex, SWITCH_MUTEX_NESTED, pool);
	switch_core_hash_init(&jingle.calls);
	switch_core_hash_init(&jingle.asked);
	switch_queue_create(&jingle.queue, 1000, pool);
	if (configure() != SWITCH_STATUS_SUCCESS || !(jingle.people = people_new())) return SWITCH_STATUS_TERM;
	switch_log_bind_logger(on_log_line, SWITCH_LOG_DEBUG, SWITCH_FALSE);
	xmpp_initialize();
	jingle_caps();

	*module_interface = switch_loadable_module_create_module_interface(pool, modname);
	jingle_endpoint = switch_loadable_module_create_interface(*module_interface, SWITCH_ENDPOINT_INTERFACE);
	jingle_endpoint->interface_name = "jingle";
	jingle_endpoint->io_routines = &io;
	jingle_endpoint->state_handler = &states;

	jingle.running = 1;
	switch_threadattr_create(&attr, pool);
	switch_threadattr_stacksize_set(attr, SWITCH_THREAD_STACKSIZE);
	switch_thread_create(&jingle.thread, attr, jingle_thread, NULL, pool);
	switch_xml_bind_search_function(trunk_config, SWITCH_XML_SECTION_CONFIG, NULL);
	switch_thread_create(&jingle.trunk_thread, attr, trunk_run, NULL, pool);
	return SWITCH_STATUS_SUCCESS;
}

/* the core has hung every call up by now: what their ends had to say still goes out */
SWITCH_MODULE_SHUTDOWN_FUNCTION(mod_jingle_shutdown)
{
	switch_status_t st;

	jingle.running = 0;
	if (jingle.thread) switch_thread_join(&st, jingle.thread);
	if (jingle.trunk_thread) switch_thread_join(&st, jingle.trunk_thread);
	switch_xml_unbind_search_function_ptr(trunk_config);
	free(jingle.trunk_xml);
	switch_log_unbind_logger(on_log_line);
	if (jingle.ctx) xmpp_ctx_free(jingle.ctx);
	xmpp_shutdown();
	switch_core_hash_destroy(&jingle.calls);
	switch_core_hash_destroy(&jingle.asked);
	people_free(jingle.people);
	return SWITCH_STATUS_SUCCESS;
}
