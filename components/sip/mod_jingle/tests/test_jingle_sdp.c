/* Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0 */
/*
 * The Jingle <-> SDP translator: what a call needs, and what a hostile or
 * broken client sends. make test.
 */
#include "check.h"
#include "../src/jingle_sdp.h"

static xmpp_ctx_t *ctx;

#define FP "02:1A:CC:54:27:AB:EB:9C:53:3F:3E:4B:65:2E:7D:46:3F:54:42:CD:54:F1:7A:03:A2:7D:F9:B0:7F:46:19:B2"

/* a libwebrtc client's session-initiate, each value to be put in another's place */
enum { SID, NAME, PT, CODEC, RATE, CHANNELS, PARAM, VALUE, UFRAG, PWD, HASH, SETUP, PRINT, FOUNDATION, COMPONENT, IP, PORT, PRIORITY, PROTOCOL, TYPE, VALUES };
static const char *const good[VALUES] = { "a73sjjvkla37jfea", "0", "111", "opus", "48000", "2", "useinbandfec", "1", "8hhy", "asd88fgpdd777uzjYhagZg",
	"sha-256", "actpass", FP, "1", "1", "10.0.1.1", "8998", "2130706431", "udp", "host" };
static const char *const what[VALUES] = { "sid", "content name", "payload id", "codec", "clockrate", "channels", "parameter", "its value", "ufrag", "pwd",
	"hash", "setup", "fingerprint", "foundation", "component", "ip", "port", "priority", "protocol", "candidate type" };

static jsdp_t *parse(const char *xml, const char **why)
{
	xmpp_stanza_t *st = xmpp_stanza_new_from_string(ctx, xml);
	jsdp_t *j;
	*why = "no XML";
	if (!st) return NULL;
	j = jsdp_from_jingle(st, why);
	xmpp_stanza_release(st);
	return j;
}

static void offer(char *xml, size_t len, const char *const *v)
{
	snprintf(xml, len, "<jingle xmlns='urn:xmpp:jingle:1' action='session-initiate' initiator='romeo@montague.lit/orchard' sid='%s'>"
		"<group xmlns='urn:xmpp:jingle:apps:grouping:0' semantics='BUNDLE'><content name='0'/></group>"
		"<content creator='initiator' name='%s' senders='both'><description xmlns='urn:xmpp:jingle:apps:rtp:1' media='audio'>"
		"<payload-type id='%s' name='%s' clockrate='%s' channels='%s'><parameter name='%s' value='%s'/>"
		"<rtcp-fb xmlns='urn:xmpp:jingle:apps:rtp:rtcp-fb:0' type='transport-cc'/></payload-type><payload-type id='0' name='PCMU' clockrate='8000'/>"
		"<payload-type id='126' name='telephone-event' clockrate='8000'><parameter name='' value='0-15'/></payload-type><rtcp-mux/></description>"
		"<transport xmlns='urn:xmpp:jingle:transports:ice-udp:1' ufrag='%s' pwd='%s'>"
		"<fingerprint xmlns='urn:xmpp:jingle:apps:dtls:0' hash='%s' setup='%s'>%s</fingerprint>"
		"<candidate component='1' foundation='7' generation='0' id='a' ip='192.0.2.3' network='1' port='45664' priority='1694498815' protocol='udp' type='srflx' rel-addr='10.0.1.1' rel-port='8998'/>"
		"<candidate foundation='%s' component='%s' ip='%s' port='%s' priority='%s' protocol='%s' type='%s' generation='0' id='b'/>"
		"</transport></content></jingle>",
		v[SID], v[NAME], v[PT], v[CODEC], v[RATE], v[CHANNELS], v[PARAM], v[VALUE], v[UFRAG], v[PWD], v[HASH], v[SETUP], v[PRINT],
		v[FOUNDATION], v[COMPONENT], v[IP], v[PORT], v[PRIORITY], v[PROTOCOL], v[TYPE]);
}

/* the good offer with one value changed; the SDP, or NULL when it is refused */
static char *with(int which, const char *value, const char **why)
{
	const char *v[VALUES], *dummy;
	char xml[8192], *sdp = NULL;
	jsdp_t *j;
	memcpy(v, good, sizeof(v));
	if (which < VALUES) v[which] = value;
	offer(xml, sizeof(xml), v);
	j = parse(xml, why ? why : &dummy);
	if (j && !jsdp_incomplete(j)) sdp = jsdp_to_sdp(j, 4);
	free(j);
	return sdp;
}

static void test_offer(void)
{
	char *sdp = with(VALUES, NULL, NULL);
	HAS("offer", sdp, "m=audio 8998 UDP/TLS/RTP/SAVPF 111 0 126\r\n");
	HAS("offer", sdp, "c=IN IP4 10.0.1.1\r\n");
	HAS("offer", sdp, "a=mid:0\r\na=sendrecv\r\na=rtcp-mux\r\n");
	HAS("offer", sdp, "a=group:BUNDLE 0\r\n");
	HAS("offer", sdp, "a=ice-ufrag:8hhy\r\na=ice-pwd:asd88fgpdd777uzjYhagZg\r\na=fingerprint:sha-256 " FP "\r\na=setup:actpass\r\n");
	HAS("offer", sdp, "a=rtpmap:111 opus/48000/2\r\na=fmtp:111 useinbandfec=1\r\n");
	HAS("offer", sdp, "a=rtpmap:126 telephone-event/8000\r\na=fmtp:126 0-15\r\n");
	HAS("offer", sdp, "a=candidate:7 1 udp 1694498815 192.0.2.3 45664 typ srflx generation 0\r\n");
	HAS("offer", sdp, "a=candidate:1 1 udp 2130706431 10.0.1.1 8998 typ host generation 0\r\n");
	free(sdp);
}

/* a line break, and the other signs that mean something to SDP, a log or a dial string */
static void test_injection(void)
{
	static const char *const evil[] = { "x&#13;&#10;a=injected:1", "x&#10;a=injected:1", "x&#13;a=injected:1", "x&#9;a=injected:1", "x a=injected:1",
		"injected&quot;", "injected&lt;x&gt;", "injected${uuid_kill}", "injected;", "injected{a=b}", "injected\\", "injected\xc3\xa9", "injected%n" };
	size_t e;
	int i;
	for (i = 0; i < VALUES; i++) {
		for (e = 0; e < sizeof(evil) / sizeof(*evil); e++) {
			char *sdp = with(i, evil[e], NULL);
			if (sdp) HASNT(what[i], sdp, "injected");
			else checks++;
			free(sdp);
		}
	}
}

static char *repeat(char c, int n, char *out) { memset(out, c, (size_t) n); out[n] = '\0'; return out; }

static void refused(int which, const char *value, const char *reason)
{
	const char *why;
	char *sdp = with(which, value, &why);
	CHECK(what[which], !sdp);
	if (!sdp) SAME(what[which], why, reason);
	free(sdp);
}
static void taken(int which, const char *value)
{
	char *sdp = with(which, value, NULL);
	CHECK(what[which], sdp);
	free(sdp);
}
/* the call goes on without the item that has it */
static void dropped(int which, const char *value, const char *needle)
{
	char *sdp = with(which, value, NULL);
	HASNT(what[which], sdp, needle);
	free(sdp);
}

static void test_bounds(void)
{
	char s[400], *sdp;

	taken(SID, repeat('a', 128, s));
	refused(SID, repeat('a', 129, s), "sid");
	refused(SID, "", "sid");
	taken(NAME, repeat('a', 64, s));
	refused(NAME, repeat('a', 65, s), "content name");
	refused(UFRAG, "abc", "ICE ufrag");
	taken(UFRAG, repeat('a', 256, s));
	refused(UFRAG, repeat('a', 257, s), "ICE ufrag");
	refused(PWD, repeat('a', 21, s), "ICE pwd");
	taken(PWD, repeat('a', 256, s));
	refused(PWD, repeat('a', 257, s), "ICE pwd");
	refused(HASH, "sha-1", "DTLS fingerprint");
	refused(HASH, "sha-384", "DTLS fingerprint");	/* of 32 bytes */
	refused(HASH, "", "DTLS fingerprint");
	refused(SETUP, "holdconn", "DTLS fingerprint");
	refused(PRINT, "", "DTLS fingerprint");
	refused(PRINT, FP ":AA", "DTLS fingerprint");
	refused(PRINT, "ZZ:1A:CC:54:27:AB:EB:9C:53:3F:3E:4B:65:2E:7D:46:3F:54:42:CD:54:F1:7A:03:A2:7D:F9:B0:7F:46:19:B2", "DTLS fingerprint");
	sdp = with(PRINT, "\n  02:1a:cc:54:27:ab:eb:9c:53:3f:3e:4b:65:2e:7d:46:3f:54:42:cd:54:f1:7a:03:a2:7d:f9:b0:7f:46:19:b2 \n", NULL);
	HAS("small letters and blanks around", sdp, "a=fingerprint:sha-256 " FP "\r\n");
	free(sdp);
	dropped(PT, "128", "opus");
	dropped(PT, "-1", "opus");
	dropped(PT, "", "opus");
	dropped(CODEC, "", "/48000");
	dropped(CODEC, repeat('a', 33, s), "/48000");
	dropped(RATE, "0", "opus");
	dropped(RATE, "99999999999999999999", "opus");
	dropped(CHANNELS, "9", "opus");
	dropped(PARAM, repeat('a', 33, s), "fmtp:111");
	dropped(VALUE, repeat('1', 65, s), "fmtp:111");
	dropped(PORT, "0", "10.0.1.1");
	dropped(PORT, "65536", "10.0.1.1");
	dropped(COMPONENT, "0", "10.0.1.1");
	dropped(COMPONENT, "3", "10.0.1.1");
	dropped(PRIORITY, "4294967296", "10.0.1.1");
	dropped(PROTOCOL, "tcp", "10.0.1.1");
	dropped(IP, "phone.local", "phone.local");
	dropped(IP, "10.0.1", "10.0.1");
	dropped(IP, "127.0.0.1", "127.0.0.1");
	dropped(IP, "0.0.0.0", "8998");
	dropped(IP, "169.254.169.254", "169.254");
	dropped(IP, "224.0.0.1", "224.0");
	dropped(IP, "255.255.255.255", "255.255");
	/* the type is always one of four words: the core compares it without looking */
	sdp = with(TYPE, "strange", NULL);
	HAS("an unknown type", sdp, "10.0.1.1 8998 typ host ");
	free(sdp);
}

static void test_family(void)
{
	static const char *const none[] = { "::1", "::", "fe80::1", "ff02::1", "::ffff:127.0.0.1", "2001:db8::7%eth0" };
	const char *why, *v[VALUES];
	char xml[8192], *sdp;
	jsdp_t *j;
	size_t i;

	memcpy(v, good, sizeof(v));
	v[IP] = "2001:db8::7";
	offer(xml, sizeof(xml), v);
	j = parse(xml, &why);
	CHECK("one of each family", jsdp_candidates(j, 4) == 1 && jsdp_candidates(j, 6) == 1);
	sdp = jsdp_to_sdp(j, 4);
	HAS("IPv4 alone", sdp, "c=IN IP4 192.0.2.3\r\n");
	HASNT("IPv4 alone", sdp, "2001:db8");
	free(sdp);
	sdp = jsdp_to_sdp(j, 6);
	HAS("IPv6 alone", sdp, "c=IN IP6 2001:db8::7\r\n");
	HASNT("IPv6 alone", sdp, "192.0.2.3");
	free(sdp);
	free(j);
	for (i = 0; i < sizeof(none) / sizeof(*none); i++) {
		v[IP] = none[i];
		offer(xml, sizeof(xml), v);
		j = parse(xml, &why);
		CHECK(none[i], j && jsdp_candidates(j, 6) == 0);
		free(j);
	}
}

/* caps: one over each is left out, not written past the end */
static void test_many(void)
{
	const char *why;
	char *xml = malloc(200000), *sdp;
	size_t n = 0;
	int i;
	jsdp_t *j;
#define ADD(...) n += (size_t) snprintf(xml + n, 200000 - n, __VA_ARGS__)
	ADD("<jingle xmlns='urn:xmpp:jingle:1' action='session-initiate' sid='s'>");
	ADD("<content name='v'><description xmlns='urn:xmpp:jingle:apps:rtp:1' media='video'/></content>");
	ADD("<content name='a'><description xmlns='urn:xmpp:jingle:apps:rtp:1' media='audio'><payload-type id='96' name='x' clockrate='8000'>");
	for (i = 0; i < 40; i++) ADD("<parameter name='p%d' value='1'/>", i);
	ADD("</payload-type>");
	for (i = 0; i < 90; i++) ADD("<payload-type id='%d' name='c%d' clockrate='8000'/>", i, i);
	ADD("</description>");
	ADD("<transport xmlns='urn:xmpp:jingle:transports:ice-udp:1' ufrag='abcd' pwd='0123456789012345678901'>");
	ADD("<fingerprint xmlns='urn:xmpp:jingle:apps:dtls:0' hash='sha-256' setup='active'>" FP "</fingerprint>");
	for (i = 0; i < 100; i++) ADD("<candidate component='1' ip='192.0.2.%d' port='%d' priority='%d'/>", i + 1, i + 1, i);
	ADD("</transport></content>");
	for (i = 0; i < 20; i++) ADD("<content name='b%d'><description xmlns='urn:xmpp:jingle:apps:rtp:1' media='audio'/></content>", i);
	ADD("</jingle>");
	j = parse(xml, &why);
	CHECK("many of everything", j);
	if (!j) return;
	CHECK("payloads", j->npayloads == JSDP_MAX_PAYLOADS);
	CHECK("parameters", j->payloads[0].nparams == JSDP_MAX_PARAMS);
	CHECK("candidates", j->ncandidates == JSDP_MAX_CANDIDATES);
	CHECK("one audio content, the first", j->others == 21 && !strcmp(j->name, "a"));
	sdp = jsdp_to_sdp(j, 4);
	HAS("many of everything", sdp, "typ host");
	free(sdp);
	CHECK("nothing fits any more", jsdp_merge(j, j) == 0);
	free(j);
	free(xml);
}

static jsdp_t *action(const char *name, const char *inside)
{
	const char *why;
	char xml[2048];
	snprintf(xml, sizeof(xml), "<jingle xmlns='urn:xmpp:jingle:1' action='%s' sid='s'>%s</jingle>", name, inside);
	return parse(xml, &why);
}

static jsdp_t *later(const char *content, const char *ufrag)
{
	char s[1024];
	snprintf(s, sizeof(s), "<content creator='initiator' name='%s'><transport xmlns='urn:xmpp:jingle:transports:ice-udp:1' ufrag='%s' pwd='asd88fgpdd777uzjYhagZg'>"
		"<candidate component='1' foundation='3' ip='198.51.100.9' port='50000' priority='5' protocol='udp' type='relay'/>"
		"<candidate component='1' foundation='1' ip='10.0.1.1' port='8998' priority='6' protocol='udp' type='host'/></transport></content>", content, ufrag);
	return action("transport-info", s);
}

static void test_other_actions(void)
{
	const char *why;
	char all[8192], *sdp;
	jsdp_t *j, *t;

	j = action("session-terminate", "<reason><text>Sorry&#10;</text><busy/><text/></reason>");
	SAME("reason", j ? j->reason : NULL, "busy");
	free(j);
	j = action("session-info", "<ringing xmlns='urn:xmpp:jingle:apps:rtp:info:1'/>");
	SAME("info", j ? j->info : NULL, "ringing");
	free(j);
	CHECK("no action", !parse("<jingle xmlns='urn:xmpp:jingle:1' sid='s'/>", &why));
	CHECK("another namespace", !parse("<jingle xmlns='urn:x' action='a' sid='s'/>", &why));
	j = action("session-initiate", "");
	SAME("nothing in it", j ? jsdp_incomplete(j) : NULL, "no audio");
	free(j);
	j = action("session-initiate", "<content name='0'><description xmlns='urn:xmpp:jingle:apps:rtp:1' media='audio'/></content>");
	SAME("no codec", j ? jsdp_incomplete(j) : NULL, "no codec");
	free(j);

	offer(all, sizeof(all), good);
	j = parse(all, &why);
	t = later("0", "8hhy");
	CHECK("one new, one there already", jsdp_merge(j, t) == 1 && j->ncandidates == 3);
	free(t);
	j->ncandidates = 0;
	t = later("0", "other");
	CHECK("another ufrag is an ICE restart", jsdp_merge(j, t) == 0);
	free(t);
	t = later("video", "8hhy");
	CHECK("another content's", jsdp_merge(j, t) == 0);
	free(t);
	sdp = jsdp_to_sdp(j, 4);
	HAS("no candidate yet", sdp, "m=audio 9 UDP/TLS/RTP/SAVPF 111 0 126\r\n");
	HASNT("no candidate yet", sdp, "a=candidate");
	free(sdp);
	free(j);
}

/* the core's local SDP, shaped as switch_core_media writes it */
static const char *LOCAL = "v=0\r\no=FreeSWITCH 1766640000 1766640001 IN IP4 203.0.113.5\r\ns=FreeSWITCH\r\nc=IN IP4 203.0.113.5\r\nt=0 0\r\n"
	"a=msid-semantic: WMS ZdG8vW4v\r\nm=audio 27446 UDP/TLS/RTP/SAVPF 111 0 126\r\na=rtpmap:111 opus/48000/2\r\n"
	"a=fmtp:111 useinbandfec=1; stereo=0\r\na=rtpmap:0 PCMU/8000\r\na=rtpmap:126 telephone-event/48000\r\na=fmtp:126 0-15\r\n"
	"a=fingerprint:sha-256 " FP "\r\na=setup:actpass\r\na=rtcp-mux\r\na=rtcp:27446 IN IP4 203.0.113.5\r\n"
	"a=ssrc:1234567 cname:ZdG8vW4v\r\na=ssrc:1234567 msid:ZdG8vW4v a0\r\na=ssrc:1234567 mslabel:ZdG8vW4v\r\n"
	"a=ice-ufrag:aBcDeFgH\r\na=ice-pwd:0123456789abcdefghijklmn\r\n"
	"a=candidate:9187348191 1 udp 2130706431 203.0.113.5 27446 typ host generation 0\r\na=end-of-candidates\r\na=ptime:20\r\n";

static char *xml_of(xmpp_stanza_t *st)
{
	char *buf = NULL, *out;
	size_t len = 0;
	xmpp_stanza_to_text(st, &buf, &len);
	out = strdup(buf ? buf : "");
	if (buf) xmpp_free(ctx, buf);
	xmpp_stanza_release(st);
	return out;
}

static void test_ours(void)
{
	jsdp_t *j = jsdp_from_sdp(LOCAL), *k;
	const char *why;
	char *xml, *sdp;
	size_t cut;

	CHECK("the core's SDP", j);
	if (!j) return;
	strcpy(j->action, "session-initiate");
	strcpy(j->sid, "s1");
	j->bundle = 1;
	xml = xml_of(jsdp_to_jingle(ctx, j, "initiator", "+3725551234@sip.example/sip"));
	HAS("ours", xml, "action=\"session-initiate\"");
	HAS("ours", xml, "initiator=\"+3725551234@sip.example/sip\"");
	HAS("ours", xml, "senders=\"both\"");
	HAS("ours", xml, FP "</fingerprint>");
	HAS("ours", xml, "msid");
	HAS("ours", xml, "ip=\"203.0.113.5\"");
	/* and it is one our own reader takes: the same call again */
	k = parse(xml, &why);
	CHECK("ours read back", k && !jsdp_incomplete(k));
	sdp = k ? jsdp_to_sdp(k, 4) : NULL;
	HAS("ours read back", sdp, "m=audio 27446 UDP/TLS/RTP/SAVPF 111 0 126\r\n");
	HAS("ours read back", sdp, "a=fmtp:111 useinbandfec=1;stereo=0\r\n");
	free(sdp);
	free(xml);
	free(k);

	/* a held side, as each role says it */
	j->direction = "sendonly";
	xml = xml_of(jsdp_to_jingle(ctx, j, "initiator", "a@b"));
	HAS("sendonly initiator", xml, "senders=\"initiator\"");
	free(xml);
	xml = xml_of(jsdp_to_jingle(ctx, j, "responder", "a@b"));
	HAS("sendonly responder", xml, "senders=\"responder\"");
	free(xml);
	free(j);

	CHECK("SDP without ICE is not ours", !jsdp_from_sdp("v=0\r\nm=audio 5 RTP/AVP 0\r\n"));
	CHECK("no SDP", !jsdp_from_sdp(NULL) && !jsdp_from_sdp(""));
	for (cut = 0; cut < strlen(LOCAL); cut++) {	/* cut off anywhere */
		char *part = strndup(LOCAL, cut);
		free(jsdp_from_sdp(part));
		free(part);
	}

	xml = xml_of(jsdp_terminate(ctx, "s1", "busy", "Used up."));
	HAS("terminate", xml, "<reason><busy/><text>Used up.</text></reason>");
	free(xml);
	xml = xml_of(jsdp_info(ctx, "s1", "ringing"));
	HAS("info", xml, "<ringing xmlns=\"urn:xmpp:jingle:apps:rtp:info:1\"/>");
	free(xml);
}

int main(void)
{
	xmpp_initialize();
	ctx = xmpp_ctx_new(NULL, NULL);
	test_offer();
	test_injection();
	test_bounds();
	test_family();
	test_many();
	test_other_actions();
	test_ours();
	xmpp_ctx_free(ctx);
	xmpp_shutdown();
	DONE("jingle_sdp");
}
