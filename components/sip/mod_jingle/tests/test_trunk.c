/* Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0 */
/* The operator's addresses: which are known after which looks, and the list made of them. make test. */
#include <sys/socket.h>
#include "check.h"
#include "../src/trunk.h"

static char a[2][46] = { "192.0.2.1", "192.0.2.2" }, b[1][46] = { "2001:db8::1" }, many[TRUNK_MAX + 5][46];

static char bad[46];
static const char *lists(const trunk_t *t, const char *from)
{
	static char *s;
	free(s);
	return s = trunk_lists(t, from, bad, sizeof(bad));
}

int main(void)
{
	trunk_t t = { 0 };
	int i;

	CHECK("a name without an address: nothing known", !trunk_looked(&t, a, 0) && !t.n);
	HAS("everybody is refused then", lists(&t, ""), "<list name=\"trunk\" default=\"deny\"></list>");
	CHECK("it appears: another list", trunk_looked(&t, a, 1) && t.n == 1);
	HAS("its address is taken", lists(&t, ""), "<node type=\"allow\" cidr=\"192.0.2.1/32\"/>");
	CHECK("the same again: nothing to do", !trunk_looked(&t, a, 1));
	CHECK("a look that fails takes nothing away", !trunk_looked(&t, a, 0) && !trunk_looked(&t, a, -1) && t.n == 1);
	CHECK("another beside it", trunk_looked(&t, a, 2) && t.n == 2);
	for (i = 1; i < TRUNK_KEEP; i++) CHECK("one of the two alone: both stay for a while", !trunk_looked(&t, a + 1, 1) && t.n == 2);
	CHECK("both again: the count begins anew", !trunk_looked(&t, a, 2) && !trunk_looked(&t, a + 1, 1) && t.n == 2);
	CHECK("the company moves: the new address at once", trunk_looked(&t, b, 1) && t.n == 3);
	for (i = 1; i < TRUNK_KEEP; i++) trunk_looked(&t, b, 1);
	CHECK("the old ones are gone after a few looks", t.n == 1);
	HAS("IPv6", lists(&t, ""), "cidr=\"2001:db8::1/128\"");
	HASNT("not the old one", lists(&t, ""), "192.0.2");
	HAS("those of the settings beside them", lists(&t, "203.0.113.7  198.51.100.0/24"), "cidr=\"203.0.113.7/32\"/><node type=\"allow\" cidr=\"198.51.100.0/24\"");
	HASNT("nothing but addresses", lists(&t, "\"/><evil 10.0.0.0/8"), "evil");
	for (i = 0; i < TRUNK_MAX + 5; i++) snprintf(many[i], sizeof(many[i]), "10.0.0.%d", i);
	CHECK("more than there is room for", trunk_looked(&t, many, TRUNK_MAX + 5) && t.n == TRUNK_MAX);
	free(trunk_lists(&t, NULL, NULL, 0));
	lists(&t, "");

	/* what SIP_FROM may put into the list */
	{
		static const char *const no[] = { "0.0.0.0", "0.0.0.0/32", "0.0.0.0/8", "::", "::/128", "::ffff:0.0.0.0/32", "::ffff:0.0.0.0", "::ffff:192.0.2.1", "203.0.113", "300.1.1.1", "/32",
			"00.0.0.0", "192.0.2.0/0", "192.0.2.0/33", "192.0.2.0/", "192.0.2.0/2x", "192.0.2.0/-1", "2001:db8::/129", "10.0.0.0/0", "192.0.2.1/24/8", NULL };
		trunk_t none = { 0 };
		for (i = 0; no[i]; i++) {
			HAS(no[i], lists(&none, no[i]), "default=\"deny\"></list>");
			SAME("and it is named", bad, no[i]);
		}
		HAS("the good beside the bad", lists(&none, "300.1.1.1 192.0.2.0/24 2001:db8::/32"), "deny\"><node type=\"allow\" cidr=\"192.0.2.0/24\"/><node type=\"allow\" cidr=\"2001:db8::/32\"/></list>");
		SAME("all good: nothing named", (lists(&none, "192.0.2.7"), bad), "");
		CHECK("our networks not known: no address is taken for that look", !trunk_fit("192.0.2.1", NULL, -1, 0) && trunk_fit("192.0.2.1", NULL, -1, 1));
	}

	/* which addresses can be an operator's */
	{
		static const char *const no[] = { "0.0.0.0", "0.1.2.3", "::", "169.254.1.2", "fe80::1", "224.0.0.1", "239.1.2.3", "ff02::1", "255.255.255.255", "240.0.0.1",
			"::ffff:192.0.2.1", "127.0.0.1", "127.9.9.9", "::1", "10.98.77.60", "2001:db8:1::5", "", "192.0.2.0/24", "company", NULL };
		static const char *const yes[] = { "192.0.2.1", "10.98.78.60", "10.0.0.5", "172.16.1.1", "192.168.1.10", "100.64.0.9", "2001:db8:2::5", "fd00::5", NULL };
		trunk_net_t own[16] = { { AF_INET, { 10, 98, 77, 50 }, { 255, 255, 255, 0 } }, { AF_INET6, { 0x20, 1, 0xd, 0xb8, 0, 1 }, { 255, 255, 255, 255, 255, 255 } } };
		for (i = 0; no[i]; i++) CHECK(no[i], !trunk_fit(no[i], own, 2, 0));
		for (i = 0; yes[i]; i++) CHECK(yes[i], trunk_fit(yes[i], own, 2, 0));
		CHECK("a PBX beside us, when that is said", trunk_fit("10.98.77.60", own, 2, 1) && trunk_fit("127.0.0.1", own, 2, 1) && trunk_fit("::1", own, 2, 1) && trunk_fit("169.254.1.2", own, 2, 1));
		CHECK("never everybody, whatever is said", !trunk_fit("0.0.0.0", own, 2, 1) && !trunk_fit("::", own, 2, 1) && !trunk_fit("255.255.255.255", own, 2, 1));
		CHECK("our own networks", trunk_own(own, 16) >= 0);
	}
	DONE("trunk");
}
