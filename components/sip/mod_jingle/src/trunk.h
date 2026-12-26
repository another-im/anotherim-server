/* Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0 */
/*
 * trunk.h -- the addresses the operator's calls are taken from: those its
 * name has, looked up again and again, and those the settings name. No
 * FreeSWITCH here.
 */
#ifndef TRUNK_H
#define TRUNK_H

#define TRUNK_MAX 64
/* An address is good for so many looks after the last that had it: a name with
 * many addresses may give some of them each time. */
#define TRUNK_KEEP 5

typedef struct {
	struct { char ip[46]; int missed; } at[TRUNK_MAX];
	int n;
} trunk_t;

/* a network one of our own interfaces is in */
typedef struct { int family; unsigned char ip[16], mask[16]; } trunk_net_t;

/*
 * Can this be where an operator is? One plain address: not "this host" (a
 * filter in the DNS answers 0.0.0.0, and FreeSWITCH takes that for everybody),
 * no loopback, link-local, multicast or broadcast, none of our own networks,
 * where the other containers are. near: these last, the loopback and
 * 169.254/16 may be (there a rootless Podman shows the host to a container).
 */
int trunk_fit(const char *ip, const trunk_net_t *own, int nown, int near);
/* our interfaces' networks, the loopback's left out; how many, -1: the system does not say (trunk_fit takes nothing then) */
int trunk_own(trunk_net_t *own, int max);

/* What a look found, as inet_ntop writes it; n 0: nothing, and what is known stays. 1: the list is another now. */
int trunk_looked(trunk_t *t, char ips[][46], int n);
/* FreeSWITCH's acl.conf with them and with from ("cidr cidr ..."), as the document its core asks for; to be freed.
 * bad: one of from that is no address or would be everybody, and is left out; "" */
char *trunk_lists(const trunk_t *t, const char *from, char *bad, size_t badlen);

#endif
