/* Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0 */
/*
 * trunk.c -- see trunk.h
 */
#include <arpa/inet.h>
#include <ifaddrs.h>
#include <net/if.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "trunk.h"

int trunk_fit(const char *ip, const trunk_net_t *own, int nown, int near)
{
	static const unsigned char zero[16], mapped[12] = { 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0xff, 0xff };
	unsigned char a[16];
	int family = strchr(ip, ':') ? AF_INET6 : AF_INET, i, k, n = family == AF_INET ? 4 : 16;

	if (inet_pton(family, ip, a) != 1) return 0;
	if (family == AF_INET) {
		if (!a[0] || a[0] >= 224 || (((a[0] == 169 && a[1] == 254) || a[0] == 127) && !near)) return 0;
	} else {
		if (!memcmp(a, zero, 16) || a[0] == 0xff || (a[0] == 0xfe && (a[1] & 0xc0) == 0x80) || !memcmp(a, mapped, 12)) return 0;
		if (!memcmp(a, zero, 15) && a[15] == 1 && !near) return 0;
	}
	if (nown < 0 && !near) return 0;	/* not known: then none, until the next look */
	for (k = 0; k < nown && !near; k++) {
		if (own[k].family != family) continue;
		for (i = 0; i < n && !((a[i] ^ own[k].ip[i]) & own[k].mask[i]); i++) ;
		if (i == n) return 0;
	}
	return 1;
}

int trunk_own(trunk_net_t *own, int max)
{
	struct ifaddrs *all, *a;
	int n = 0;

	if (getifaddrs(&all)) return -1;
	for (a = all; a && n < max; a = a->ifa_next) {
		if (!a->ifa_addr || !a->ifa_netmask || (a->ifa_flags & IFF_LOOPBACK)) continue;
		own[n].family = a->ifa_addr->sa_family;
		if (own[n].family == AF_INET) {
			memcpy(own[n].ip, &((struct sockaddr_in *) a->ifa_addr)->sin_addr, 4);
			memcpy(own[n++].mask, &((struct sockaddr_in *) a->ifa_netmask)->sin_addr, 4);
		} else if (own[n].family == AF_INET6) {
			memcpy(own[n].ip, &((struct sockaddr_in6 *) a->ifa_addr)->sin6_addr, 16);
			memcpy(own[n++].mask, &((struct sockaddr_in6 *) a->ifa_netmask)->sin6_addr, 16);
		}
	}
	freeifaddrs(all);
	return n;
}

int trunk_looked(trunk_t *t, char ips[][46], int n)
{
	int i, k, keep, changed = 0;

	if (n <= 0) return 0;
	for (i = 0; i < t->n; i++) t->at[i].missed++;
	for (k = 0; k < n; k++) {
		for (i = 0; i < t->n && strcmp(t->at[i].ip, ips[k]); i++) ;
		if (i == t->n) {
			if (t->n == TRUNK_MAX) continue;
			snprintf(t->at[t->n++].ip, sizeof(t->at[0].ip), "%s", ips[k]);
			changed = 1;
		}
		t->at[i].missed = 0;
	}
	for (i = keep = 0; i < t->n; i++) if (t->at[i].missed < TRUNK_KEEP) t->at[keep++] = t->at[i];
	if (keep != t->n) changed = 1;
	t->n = keep;
	return changed;
}

/*
 * An address or a network into the list, written anew from what it is. The
 * core does not look whether it could read one, and takes 0.0.0.0 and what
 * maps to it for everybody: so nothing gets here that is not plainly one.
 */
static int node(FILE *f, const char *s, size_t n)
{
	static const unsigned char zero[16], mapped[12] = { 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0xff, 0xff };
	unsigned char a[16];
	char text[64], ip[46], *slash, *end;
	int family;
	long width, most;

	if (n >= sizeof(text)) return 0;
	memcpy(text, s, n);
	text[n] = '\0';
	if ((slash = strchr(text, '/'))) *slash++ = '\0';
	family = strchr(text, ':') ? AF_INET6 : AF_INET;
	width = most = family == AF_INET ? 32 : 128;
	if (inet_pton(family, text, a) != 1 || !memcmp(a, zero, family == AF_INET ? 4 : 16) || (family == AF_INET6 && !memcmp(a, mapped, 12))) return 0;
	if (slash) {
		if (*slash < '1' || *slash > '9') return 0;
		width = strtol(slash, &end, 10);
		if (*end || width > most) return 0;
	}
	fprintf(f, "<node type=\"allow\" cidr=\"%s/%ld\"/>", inet_ntop(family, a, ip, sizeof(ip)), width);
	return 1;
}

char *trunk_lists(const trunk_t *t, const char *from, char *bad, size_t badlen)
{
	char *out = NULL;
	size_t len = 0, n;
	FILE *f = open_memstream(&out, &len);
	int i;

	if (bad && badlen) *bad = '\0';
	if (!f) return NULL;
	fputs("<document type=\"freeswitch/xml\"><section name=\"configuration\"><configuration name=\"acl.conf\"><network-lists>"
		"<list name=\"trunk\" default=\"deny\">", f);
	for (i = 0; i < t->n; i++) node(f, t->at[i].ip, strlen(t->at[i].ip));
	for (from = from ? from : ""; *(from += strspn(from, " ")); from += n) {
		n = strcspn(from, " ");
		if (!node(f, from, n) && bad) snprintf(bad, badlen, "%.*s", (int) n, from);
	}
	fputs("</list></network-lists></configuration></section></document>", f);
	if (fclose(f)) { free(out); return NULL; }
	return out;
}
