/* Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0 */
/*
 * people.c -- see people.h
 */
#include <ctype.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "people.h"
#include "countries.h"

#define PREFIXES_MAX 64

/*
 * Ranges that cost more than an ordinary call, or are used to steal by
 * telephone, beside those of countries.h: satellites and networks without a
 * country, the islands that share "+1", directory services, and what would
 * begin a second call abroad behind a country code. A line's prefix opens
 * one only when it is at least as long. The list is a help and is not
 * complete: the operator's own limit at the provider is what counts.
 */
static const char *costly[] = {
	/* no country: satellite, networks, international premium */
	"870", "878", "881", "882", "883", "979",
	/* North America: premium, and the other countries of +1 */
	"1900", "1976", "1242", "1246", "1264", "1268", "1284", "1345", "1441", "1473", "1649", "1658", "1664", "1721",
	"1758", "1767", "1784", "1809", "1829", "1849", "1868", "1869", "1876",
	/* Europe */
	"3090", "31900", "31906", "31909", "3290", "3389", "34803", "34806", "34807", "34905", "35176", "35315",
	"358600", "358700", "3690", "37090", "37190", "37290", "38090", "39892", "39894", "39895", "39899", "41900", "41901",
	"41906", "42090", "4390", "4393", "4470", "4484", "4487", "449", "4590", "46900", "46939", "46944", "47829",
	"4870", "49137", "49180", "49900", "7809",
	/* directory services that are as long as a telephone number is there (not 44118: Reading) */
	"34118", "351118", "358118", "370118", "371118", "372118", "386118", "39124", "39125", "40118", "41181", "420118", "421118", "43118",
	"45118", "47180", "48118", "49118", "90118",
	/* an international prefix behind the country code */
	"7810", "23516", "35899", "375810", "53119", "85099", "992810", "993810",
	/* elsewhere */
	"61190", "64900", "81990", "852900", "9721900",
	NULL
};

typedef struct person {
	char address[ADDRESS_MAX];
	char number[NUMBER_MAX];		/* "+..." or "" */
	char prefix[PREFIXES_MAX][NUMBER_MAX];	/* digits */
	int prefixes;
	int at_once;
	int minutes;
	struct person *next;
} person_t;

typedef struct used {
	char address[ADDRESS_MAX];
	long day;
	long seconds;
	struct used *next;
} used_t;

typedef struct call {
	char key[KEY_MAX];
	char address[ADDRESS_MAX];
	time_t answered;			/* 0: not yet */
	struct call *next;
} call_t;

struct people {
	pthread_mutex_t mutex;
	person_t *persons;
	used_t *used;
	call_t *calls;
};

/* ---- numbers ---- */

static int digits(const char *s)
{
	int n = 0;
	for (; *s; s++, n++) if (*s < '0' || *s > '9') return 0;
	return n;
}

/* in without the signs people write between digits; 0 when it holds anything else */
static int squeeze(const char *in, char *out, size_t len)
{
	size_t n = 0;
	const char *p;
	for (p = in; *p; p++) {
		if (strchr(" -.()", *p)) continue;
		if (!((*p >= '0' && *p <= '9') || (*p == '+' && n == 0)) || n + 1 >= len) return 0;
		out[n++] = *p;
	}
	out[n] = '\0';
	return n > 0;
}

int number_normal(const char *in, char *out, size_t len)
{
	char s[2 * NUMBER_MAX];
	const char *d;
	int n;

	if (len) *out = '\0';
	if (!in || !squeeze(in, s, sizeof(s))) return 0;
	if (*s == '+') d = s + 1;
	else if (!strncmp(s, "00", 2)) d = s + 2;
	else return 0;
	n = digits(d);
	if (n < 7 || n > 15 || *d == '0' || (size_t) n + 2 > len) return 0;
	snprintf(out, len, "+%s", d);
	return 1;
}

/*
 * May this be dialled as it is: a country's code, and behind it as many digits
 * as a number has there? A 0 there is the trunk prefix of the country itself:
 * some networks dial past it, and then "+372 0 900..." is a premium number no
 * list knows.
 */
int number_dialled(const char *in, char *out, size_t len)
{
	size_t i, l, n;

	if (!number_normal(in, out, len)) return 0;
	for (i = 0; i < sizeof(countries) / sizeof(*countries); i++) {
		l = strlen(countries[i].code);
		if (strncmp(out + 1, countries[i].code, l)) continue;
		n = strlen(out + 1 + l);
		if (n < countries[i].min || n > countries[i].max || (out[1 + l] == '0' && !countries[i].zero)) break;
		if (l == 1 && *countries[i].code == '1' && out[2] < '2') break;	/* no area code begins so; +1 011 is the way abroad */
		return 1;
	}
	*out = '\0';
	return 0;
}

int number_caller(const char *in, char *out, size_t len)
{
	char s[2 * NUMBER_MAX];

	if (number_normal(in, out, len)) return 1;
	if (!in || !squeeze(in, s, sizeof(s)) || *s == '+' || *s == '0') return 0;
	if (digits(s) < 8 || digits(s) > 15) return 0;	/* a short or national number names nobody abroad */
	snprintf(out, len, "+%s", s);
	return 1;
}

const char *number_short(const char *number, char *out, size_t len)
{
	size_t n = number ? strlen(number) : 0;
	if (n && (*number != '+' || !digits(number + 1))) snprintf(out, len, "(no full number)");
	else if (n < 9) snprintf(out, len, "%s", n ? "(short)" : "(none)");
	else snprintf(out, len, "%.5s...%s", number, number + n - 2);
	return out;
}

/* ---- the table ---- */

people_t *people_new(void)
{
	people_t *p = calloc(1, sizeof(*p));
	if (p) pthread_mutex_init(&p->mutex, NULL);
	return p;
}

static void persons_free(person_t *x)
{
	person_t *n;
	for (; x; x = n) { n = x->next; free(x); }
}

void people_free(people_t *p)
{
	used_t *u;
	call_t *c;
	if (!p) return;
	persons_free(p->persons);
	while ((u = p->used)) { p->used = u->next; free(u); }
	while ((c = p->calls)) { p->calls = c->next; free(c); }
	pthread_mutex_destroy(&p->mutex);
	free(p);
}

static person_t *find(person_t *x, const char *address)
{
	for (; x; x = x->next) if (!strcmp(x->address, address)) return x;
	return NULL;
}

static int whole(const char *s, int min, int max, int *out)
{
	char *end;
	long v;
	if (!digits(s) || strlen(s) > 6) return 0;
	v = strtol(s, &end, 10);
	if (v < min || v > max) return 0;
	*out = (int) v;
	return 1;
}

/* one line's words into x; NULL, or why not */
static const char *parse_line(char *line, person_t *x, person_t *have)
{
	char *w[6] = { 0 }, *save = NULL, *t;
	person_t *o;
	int n = 0;

	for (t = strtok_r(line, " \t", &save); t; t = strtok_r(NULL, " \t", &save)) {
		if (n == 5) return "five words are wanted: address, number, may call, calls at once, minutes a day";
		w[n++] = t;
	}
	if (n != 5) return "five words are wanted: address, number, may call, calls at once, minutes a day";

	for (t = w[0]; *t; t++) *t = (char) tolower((unsigned char) *t);
	t = strchr(w[0], '@');
	if (!t || t == w[0] || !t[1] || strchr(t + 1, '@') || strchr(t, '/') || strlen(w[0]) >= ADDRESS_MAX) return "the first word is no address (name@domain)";
	snprintf(x->address, sizeof(x->address), "%s", w[0]);
	if (find(have, x->address)) return "the address has a line already";

	if (strcmp(w[1], "-")) {
		if (!number_normal(w[1], x->number, sizeof(x->number))) return "the number is not in the international form (+37251234567), nor -";
		for (o = have; o; o = o->next) if (!strcmp(o->number, x->number)) return "the number is somebody else's already";
	}
	if (strcmp(w[2], "-")) {
		save = NULL;
		for (t = strtok_r(w[2], ",", &save); t; t = strtok_r(NULL, ",", &save)) {
			if (*t != '+' || digits(t + 1) < 1 || digits(t + 1) > 15 || t[1] == '0') return "a prefix is + and digits (+372), several by commas, or - for none";
			if (x->prefixes == PREFIXES_MAX) return "too many prefixes";
			snprintf(x->prefix[x->prefixes++], NUMBER_MAX, "%s", t + 1);
		}
	}
	if (!whole(w[3], 0, 100, &x->at_once)) return "calls at once is a number from 0 to 100";
	if (!whole(w[4], 0, 1440, &x->minutes)) return "minutes a day is a number from 0 to 1440";
	return NULL;
}

int people_load(people_t *p, const char *text, void (*complain)(int line, const char *why))
{
	person_t *list = NULL, *old;
	char *copy = strdup(text ? text : ""), *line, *next;
	int no = 0, n = 0;

	for (line = copy; line; line = next) {
		const char *why;
		person_t *x;
		char *e;

		no++;
		if ((next = strchr(line, '\n'))) *next++ = '\0';
		if ((e = strchr(line, '#'))) *e = '\0';
		if ((e = strchr(line, '\r'))) *e = '\0';
		if (!line[strspn(line, " \t")]) continue;
		if (!(x = calloc(1, sizeof(*x)))) break;
		if ((why = parse_line(line, x, list))) {
			if (complain) complain(no, why);
			free(x);
			continue;
		}
		x->next = list;
		list = x;
		n++;
	}
	free(copy);

	pthread_mutex_lock(&p->mutex);
	old = p->persons;
	p->persons = list;
	pthread_mutex_unlock(&p->mutex);
	persons_free(old);
	return n;
}

int people_number(people_t *p, const char *address, char *out, size_t len)
{
	person_t *x;
	pthread_mutex_lock(&p->mutex);
	if ((x = find(p->persons, address)) && out) snprintf(out, len, "%s", x->number);
	pthread_mutex_unlock(&p->mutex);
	return x != NULL;
}

int people_nth(people_t *p, int n, char *out, size_t len)
{
	person_t *x;
	pthread_mutex_lock(&p->mutex);
	for (x = p->persons; x && n > 0; x = x->next) n--;
	if (x) snprintf(out, len, "%s", x->address);
	pthread_mutex_unlock(&p->mutex);
	return x != NULL;
}

int people_known(people_t *p, const char *address)
{
	return address && people_number(p, address, NULL, 0);
}

int people_by_number(people_t *p, const char *called, char *address, size_t len)
{
	char s[2 * NUMBER_MAX];
	const char *d;
	person_t *x, *hit = NULL;
	int several = 0;
	size_t n;

	if (!called || !squeeze(called, s, sizeof(s))) return 0;
	d = *s == '+' ? s + 1 : !strncmp(s, "00", 2) ? s + 2 : s;

	pthread_mutex_lock(&p->mutex);
	for (x = p->persons; x && !hit; x = x->next) if (*x->number && !strcmp(x->number + 1, d)) hit = x;
	if (!hit && d == s) {
		if (*d == '0') d++;
		n = strlen(d);
		for (x = p->persons; n >= 6 && x; x = x->next) {
			size_t l = strlen(x->number);
			if (l > n && !strcmp(x->number + l - n, d)) { several += hit != NULL; hit = x; }
		}
		if (several) hit = NULL;
	}
	if (hit) snprintf(address, len, "%s", hit->address);
	pthread_mutex_unlock(&p->mutex);
	return hit != NULL;
}

/* ---- calls out ---- */

static long used_today(people_t *p, const char *address, long day)
{
	used_t *u;
	for (u = p->used; u; u = u->next) if (!strcmp(u->address, address)) return u->day == day ? u->seconds : 0;
	return 0;
}

/* the day's seconds with those of the calls that run */
static long seconds_of(people_t *p, const char *address, time_t now)
{
	long s = used_today(p, address, (long) (now / 86400));
	call_t *c;
	for (c = p->calls; c; c = c->next) {
		if (c->answered && !strcmp(c->address, address)) {
			time_t from = c->answered, midnight = now - now % 86400;
			if (from < midnight) from = midnight;
			if (now > from) s += (long) (now - from);
		}
	}
	return s;
}

static size_t longest(const char *const *list, const char *d)
{
	size_t best = 0;
	for (; *list; list++) {
		size_t l = strlen(*list);
		if (l > best && !strncmp(d, *list, l)) best = l;
	}
	return best;
}

/* the longest costly range the number is in, its length in digits */
static size_t costly_range(const char *d)
{
	size_t best = longest(costly, d), i, n = strlen(d);
	for (i = 0; i < sizeof(premium) / sizeof(*premium); i++) {
		size_t l = strlen(premium[i].begin);
		/* (a number longer than those it is taken for is costly too: networks dial past what is too much) */
		if (l > best && !(premium[i].ordinary >> n & 1) && !strncmp(d, premium[i].begin, l)) best = l;
	}
	return best;
}

static people_verdict_t judge(people_t *p, const char *address, const char *number, time_t now)
{
	char normal[NUMBER_MAX];
	person_t *x = address ? find(p->persons, address) : NULL;
	size_t open = 0, shut;
	call_t *c;
	int i, running = 0;

	if (!x) return PEOPLE_STRANGER;
	if (!number_dialled(number, normal, sizeof(normal))) return PEOPLE_SHORT;
	for (i = 0; i < x->prefixes; i++) {
		size_t l = strlen(x->prefix[i]);
		if (l > open && !strncmp(normal + 1, x->prefix[i], l)) open = l;
	}
	if (!open) return PEOPLE_FORBIDDEN;
	shut = costly_range(normal + 1);
	if (open < shut) return PEOPLE_COSTLY;
	for (c = p->calls; c; c = c->next) if (!strcmp(c->address, address)) running++;
	if (running >= x->at_once) return PEOPLE_BUSY;
	if (seconds_of(p, address, now) >= 60L * x->minutes) return PEOPLE_SPENT;
	return PEOPLE_OK;
}

const char *number_range(const char *number, char *out, size_t len)
{
	char normal[NUMBER_MAX];
	size_t n = number_dialled(number, normal, sizeof(normal)) ? costly_range(normal + 1) : 0;
	snprintf(out, len, "%.*s", n ? (int) n + 1 : 0, normal);
	return out;
}

people_verdict_t people_may_call(people_t *p, const char *address, const char *number, time_t now)
{
	people_verdict_t v;
	pthread_mutex_lock(&p->mutex);
	v = judge(p, address, number, now);
	pthread_mutex_unlock(&p->mutex);
	return v;
}

people_verdict_t people_begin(people_t *p, const char *key, const char *address, const char *number, time_t now)
{
	people_verdict_t v;
	call_t *c;
	pthread_mutex_lock(&p->mutex);
	if ((v = judge(p, address, number, now)) == PEOPLE_OK) {
		if ((c = calloc(1, sizeof(*c)))) {
			snprintf(c->key, sizeof(c->key), "%s", key);
			snprintf(c->address, sizeof(c->address), "%s", address);
			c->next = p->calls;
			p->calls = c;
		} else {
			v = PEOPLE_BUSY;
		}
	}
	pthread_mutex_unlock(&p->mutex);
	return v;
}

void people_answered(people_t *p, const char *key, time_t now)
{
	call_t *c;
	pthread_mutex_lock(&p->mutex);
	for (c = p->calls; c; c = c->next) if (!strcmp(c->key, key) && !c->answered) c->answered = now;
	pthread_mutex_unlock(&p->mutex);
}

void people_end(people_t *p, const char *key, time_t now)
{
	call_t **at, *c;
	pthread_mutex_lock(&p->mutex);
	for (at = &p->calls; (c = *at); at = &c->next) if (!strcmp(c->key, key)) break;
	if (c) {
		if (c->answered) {
			long day = (long) (now / 86400), total = seconds_of(p, c->address, now);
			call_t *o;
			used_t *u;
			/* what the others that still run have used is theirs to add */
			for (o = p->calls; o; o = o->next) {
				if (o != c && o->answered && !strcmp(o->address, c->address)) {
					time_t from = o->answered, midnight = now - now % 86400;
					if (from < midnight) from = midnight;
					if (now > from) total -= (long) (now - from);
				}
			}
			for (u = p->used; u; u = u->next) if (!strcmp(u->address, c->address)) break;
			if (!u && (u = calloc(1, sizeof(*u)))) {
				snprintf(u->address, sizeof(u->address), "%s", c->address);
				u->next = p->used;
				p->used = u;
			}
			if (u) { u->day = day; u->seconds = total; }
		}
		*at = c->next;
		free(c);
	}
	pthread_mutex_unlock(&p->mutex);
}

int people_over(people_t *p, time_t now, char keys[][KEY_MAX], int max)
{
	call_t *c;
	int n = 0;
	pthread_mutex_lock(&p->mutex);
	for (c = p->calls; c && n < max; c = c->next) {
		person_t *x = find(p->persons, c->address);
		/* a line taken out of the table ends its calls too */
		if (c->answered && (!x || seconds_of(p, c->address, now) >= 60L * x->minutes)) snprintf(keys[n++], KEY_MAX, "%s", c->key);
	}
	pthread_mutex_unlock(&p->mutex);
	return n;
}

const char *people_words(people_verdict_t v)
{
	switch (v) {
	case PEOPLE_OK: return "";
	case PEOPLE_STRANGER: return "You may not make telephone calls here.";
	case PEOPLE_SHORT:
		return "Only full international numbers can be called here: +, the country, and no 0 behind it (+372 5123 4567). Emergency numbers do not work: use an ordinary telephone.";
	case PEOPLE_FORBIDDEN: return "Your account may not call this number.";
	case PEOPLE_COSTLY: return "This number costs more than an ordinary call, and your account may not call it.";
	case PEOPLE_BUSY: return "You already have as many telephone calls as your account may have at once.";
	case PEOPLE_SPENT: return "Your telephone minutes of today are used up.";
	}
	return "";
}
