/* Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0 */
/*
 * people.h -- whose number is whose, who may call where, and how long.
 *
 * The operator's table (one line a person) and, in memory only, the calls
 * out that run and the seconds used today. No FreeSWITCH and no XMPP here;
 * safe from several threads.
 */
#ifndef PEOPLE_H
#define PEOPLE_H

#include <stddef.h>
#include <time.h>

#define NUMBER_MAX 24		/* "+", 15 digits of E.164, and room */
#define ADDRESS_MAX 512
#define KEY_MAX 64

typedef struct people people_t;

typedef enum {
	PEOPLE_OK = 0,
	PEOPLE_STRANGER,		/* no line in the table */
	PEOPLE_SHORT,			/* 112, +3721182, +3720...: no full international number */
	PEOPLE_FORBIDDEN,		/* no prefix of the line allows it */
	PEOPLE_COSTLY,			/* a costly range that no prefix of the line names */
	PEOPLE_BUSY,			/* the line's calls at once are running */
	PEOPLE_SPENT			/* the line's minutes of the day are used */
} people_verdict_t;

/*
 * A dialled number as "+" and its digits, for "+372 5123-4567" and
 * "003725...". 1, or 0 when it is no international number (out is "").
 */
int number_normal(const char *in, char *out, size_t len);
/*
 * The same for a number to be called: it must also be as long as numbers of
 * its country are, without a 0 behind the country's code where none belongs.
 */
int number_dialled(const char *in, char *out, size_t len);
/* The costly range it is in ("+37290"), "" when in none: what a line's prefix must name to open it. */
const char *number_range(const char *number, char *out, size_t len);
/* A caller's number as an operator sends it: also without "+". 0: none that can be shown. */
int number_caller(const char *in, char *out, size_t len);
/* "+3725...67": for the log. */
const char *number_short(const char *number, char *out, size_t len);

people_t *people_new(void);
void people_free(people_t *p);
/*
 * The table's text in place of the one there is; the calls and the seconds
 * used stay. A line that is not understood is left out and said by complain
 * (1-based line number, why). Returns the number of people.
 */
int people_load(people_t *p, const char *text, void (*complain)(int line, const char *why));
/* The address of the n-th line, from 0. 0: there is none. */
int people_nth(people_t *p, int n, char *out, size_t len);
int people_known(people_t *p, const char *address);
/* Their own number, "" when the line has none. 0: not in the table. */
int people_number(people_t *p, const char *address, char *out, size_t len);
/*
 * Whose number was called: as it stands in the table, or, for an operator
 * that sends the national form, the one number that ends with it (6 digits
 * at least). 0: nobody's.
 */
int people_by_number(people_t *p, const char *called, char *address, size_t len);

people_verdict_t people_may_call(people_t *p, const char *address, const char *number, time_t now);
/* The same, and when it is PEOPLE_OK the call named key counts from here on. */
people_verdict_t people_begin(people_t *p, const char *key, const char *address, const char *number, time_t now);
void people_answered(people_t *p, const char *key, time_t now);
/* The call is over; its seconds are added to the day. Harmless for a key that is not there. */
void people_end(people_t *p, const char *key, time_t now);
/* The answered calls of those whose minutes are used up: up to max keys. */
int people_over(people_t *p, time_t now, char keys[][KEY_MAX], int max);
/* What the person is told, "" for PEOPLE_OK. */
const char *people_words(people_verdict_t v);

#endif
