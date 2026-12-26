/* Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0 */
/*
 * Whose number, who may call, how long. make test.
 */
#include "check.h"
#include "../src/people.h"

static char said[4096];
static void complain(int line, const char *why)
{
	size_t n = strlen(said);
	snprintf(said + n, sizeof(said) - n, "%d: %s\n", line, why);
}

static const char *normal(const char *in)
{
	static char out[NUMBER_MAX];
	return number_normal(in, out, sizeof(out)) ? out : "no";
}
static const char *caller(const char *in)
{
	static char out[NUMBER_MAX];
	return number_caller(in, out, sizeof(out)) ? out : "no";
}

static const char *dialled(const char *in)
{
	static char out[NUMBER_MAX];
	return number_dialled(in, out, sizeof(out)) ? out : "no";
}

#define DAY 86400L
#define NOW (20000 * DAY + 3600)
#define MAY(who, number) people_may_call(p, who, number, NOW)

int main(void)
{
	people_t *p = people_new();
	char s[ADDRESS_MAX], keys[4][KEY_MAX];

	SAME("written with blanks", normal("+372 5123-4567"), "+37251234567");
	SAME("00", normal("0037251234567"), "+37251234567");
	SAME("112", normal("112"), "no");
	SAME("911", normal("+911"), "no");
	SAME("a national number", normal("51234567"), "no");
	SAME("a service code", normal("*21#"), "no");
	SAME("letters", normal("+3725123x567"), "no");
	SAME("a second plus", normal("+372+51234567"), "no");
	SAME("too long", normal("+1234567890123456"), "no");
	SAME("far too long", normal("+12345678901234567890123456789012345678901234567890123456789012345678901234567890"), "no");
	SAME("a line break", normal("+37251234567\r\nX: y"), "no");
	SAME("a dial string", normal("+37251234567,{a=b}"), "no");
	SAME("nothing", normal(""), "no");
	SAME("NULL", normal(NULL), "no");
	SAME("a caller without plus", caller("37251234567"), "+37251234567");
	SAME("a caller hidden", caller("anonymous"), "no");
	SAME("a caller of markup", caller("<b>1</b>"), "no");
	SAME("a caller's national number", caller("051234567"), "no");
	SAME("in the log", number_short("+37251234567", s, sizeof(s)), "+3725...67");
	SAME("in the log, 112", number_short("112", s, sizeof(s)), "(no full number)");
	SAME("in the log, short", number_short("+3721182", s, sizeof(s)), "(short)");

	/* what is not a whole number of its country is not dialled */
	SAME("Estonia", dialled("+372 5123 4567"), "+37251234567");
	SAME("a 0 behind the country", dialled("+372090012345"), "no");
	SAME("the same as people write it", dialled("+372 (0) 900 12345"), "no");
	SAME("a German one", dialled("+4909001234567"), "no");
	SAME("British ones", dialled("+4409001234567"), "no");
	SAME("British ones", dialled("+4407012345678"), "no");
	SAME("Italy has its 0", dialled("+390612345678"), "+390612345678");
	SAME("so has the Ivory Coast", dialled("+2250712345678"), "+2250712345678");
	SAME("and Congo", dialled("+242061234567"), "+242061234567");
	SAME("abroad out of North America", dialled("+1011447012345"), "no");
	SAME("a 0 behind +1", dialled("+10212555123"), "no");
	SAME("the operator there", dialled("+11234567890"), "no");
	SAME("North America", dialled("+12125551234"), "+12125551234");
	SAME("eleven digits there", dialled("+121255512345"), "no");
	SAME("Estonian information", dialled("+3721182"), "no");
	SAME("Estonian emergencies", dialled("+3721120"), "no");
	SAME("British information", dialled("+44118118"), "no");
	SAME("Reading", dialled("+441184960123"), "+441184960123");
	SAME("French information", dialled("+33118712"), "no");
	SAME("Swedish information", dialled("+46118118"), "no");
	SAME("Lithuania's old trunk prefix", dialled("+370890012345"), "no");
	SAME("no country", dialled("+21012345678"), "no");
	SAME("the shortest German ones", dialled("+4930123"), "+4930123");
	SAME("the range", number_range("+37290012345", s, sizeof(s)), "+37290");
	SAME("no range", number_range("+37251234567", s, sizeof(s)), "");
	SAME("in the log, no number", number_short("\nroot: \xc3\xa9vil", s, sizeof(s)), "(no full number)");

	CHECK("the table", people_load(p,
		"# comment\n\n"
		"Alice@Example.org  +37251234567  +372,+371  1  60   # a comment behind\r\n"
		"bob@example.org\t+37251234568\t+1,+37290,+44\t2\t1\n"
		"carol@example.org  +4930123456  -  1  60\n"
		"dave@example.org  -  +372  1  60\n"
		"erin@example.org  112  +372  1  60\n"
		"alice@example.org  +37251234569  +372  1  60\n"
		"frank@example.org  +37251234567  +372  1  60\n"
		"grace@example.org  +37251234570  372  1  60\n"
		"heidi@example.org  +37251234571  +  1  60\n"
		"ivan@example.org  +37251234572  +372  1\n"
		"judy@example.org  +37251234573  +372  1  1441\n"
		"kim@example.org  +37251234574  +372  1  60 more\n"
		"kim  +37251234574  +372  1  60\n"
		"kim@example.org/phone  +37251234574  +372  1  60", complain) == 4);
	HAS("said", said, "7: the number is not");
	HAS("said", said, "8: the address has a line");
	HAS("said", said, "9: the number is somebody else's");
	HAS("said", said, "10: a prefix");
	HAS("said", said, "11: a prefix");
	HAS("said", said, "12: five words");
	HAS("said", said, "13: minutes");
	HAS("said", said, "14: five words");
	HAS("said", said, "15: the first word");
	HAS("said", said, "16: the first word");

	CHECK("known", people_known(p, "alice@example.org") && !people_known(p, "mallory@example.org") && !people_known(p, NULL));
	CHECK("known by the whole address", !people_known(p, "alice@example.org.evil"));
	CHECK("each in turn", people_nth(p, 3, s, sizeof(s)) && !strcmp(s, "alice@example.org") && !people_nth(p, 4, s, sizeof(s)));
	CHECK("her number", people_number(p, "alice@example.org", s, sizeof(s)));
	SAME("her number", s, "+37251234567");
	CHECK("no number of his own", people_number(p, "dave@example.org", s, sizeof(s)) && !*s);

	CHECK("called with plus", people_by_number(p, "+37251234567", s, sizeof(s)));
	SAME("called with plus", s, "alice@example.org");
	CHECK("called without", people_by_number(p, "37251234568", s, sizeof(s)) && !strcmp(s, "bob@example.org"));
	CHECK("called in the national form", people_by_number(p, "030123456", s, sizeof(s)) && !strcmp(s, "carol@example.org"));
	CHECK("too short an end", !people_by_number(p, "34567", s, sizeof(s)));
	CHECK("nobody's", !people_by_number(p, "+37251230000", s, sizeof(s)) && !people_by_number(p, "", s, sizeof(s)) && !people_by_number(p, "trunk", s, sizeof(s)));

	CHECK("may", MAY("alice@example.org", "+37255500001") == PEOPLE_OK);
	CHECK("a stranger", MAY("mallory@evil.example", "+37255500001") == PEOPLE_STRANGER);
	CHECK("a namesake elsewhere", MAY("alice@evil.example", "+37255500001") == PEOPLE_STRANGER);
	CHECK("112", MAY("alice@example.org", "112") == PEOPLE_SHORT);
	CHECK("abroad", MAY("alice@example.org", "+4930123456") == PEOPLE_FORBIDDEN);
	CHECK("no prefix at all", MAY("carol@example.org", "+4930123456") == PEOPLE_FORBIDDEN);
	CHECK("premium", MAY("alice@example.org", "+37290012345") == PEOPLE_COSTLY);
	CHECK("premium, opened by its own prefix", MAY("bob@example.org", "+37290012345") == PEOPLE_OK);
	CHECK("an island of +1", MAY("bob@example.org", "+18765551234") == PEOPLE_COSTLY);
	CHECK("+1 itself", MAY("bob@example.org", "+12125551234") == PEOPLE_OK);
	CHECK("a British personal number", MAY("bob@example.org", "+447012345678") == PEOPLE_COSTLY);

	/* costly ranges, inside countries that are allowed whole */
	people_free(p);
	p = people_new();
	people_load(p, "all@example.org +37251234567 +372,+49,+44,+421,+32,+7,+33,+34,+31,+43,+1,+61,+91,+358,+66,+60,+855,+961,+960,+353,+56,+508,+86,+81 9 60\n"
		"info@example.org - +49118 1 60", NULL);
	{
		static const char *const shut[] = { "+37290012345", "+37270012345", "+37240123456", "+4911833", "+49118330", "+499001234567",
			"+491805123456", "+4970012345678", "+449012345678", "+448431234567", "+421900123456", "+3290012345", "+3270123456", "+78101234567890",
			"+33891123456", "+34803123456", "+34901123456", "+319001234567", "+43900123456", "+15002345678", "+19002345678", "+61190123456", "+911861123456789", "+35899012345",
			"+661900123456", "+601600123456", "+8551900123456", "+96190123456", "+96180123456", "+9609001234567", "+3531850123456", "+566001234567",
			"+508810123456", "+9118603451234", "+861096123", "+862096123", "+864001234567", "+81601234567", "+81990123456", NULL };
		static const char *const open[] = { "+37255500001", "+4930123456", "+4915123456789", "+441184960123", "+447400123456", "+421905123456",
			"+3289123456", "+79123456789", "+33612345678", "+34612345678", "+31612345678", "+436641234567", "+12125551234", "+61412345678", "+358401234567",
			"+66812345678", "+6621234567", "+60123456789", "+85591234567", "+9611123456", "+96171123456", "+9607712345", "+353850123456", "+35312345678",
			"+56221234567", "+508430123", "+861096123456", "+918123456789", "+8613123456789", "+861012345678", "+819012345678", "+81312345678", "+819061234567", "+816012345678", NULL };
		int i;
		for (i = 0; shut[i]; i++) CHECK(shut[i], MAY("all@example.org", shut[i]) == PEOPLE_COSTLY);
		for (i = 0; open[i]; i++) CHECK(open[i], MAY("all@example.org", open[i]) == PEOPLE_OK);
		CHECK("opened by name", MAY("info@example.org", "+4911833") == PEOPLE_OK);
	}
	people_load(p, "alice@example.org +37251234567 +372,+371 1 60\nbob@example.org +37251234568 +1,+37290,+44 2 1", NULL);

	/* one call at once */
	CHECK("begins", people_begin(p, "k1", "alice@example.org", "+37255500001", NOW) == PEOPLE_OK);
	CHECK("a second is one too many", people_begin(p, "k2", "alice@example.org", "+37255500001", NOW) == PEOPLE_BUSY);
	CHECK("not bob's", MAY("bob@example.org", "+12125551234") == PEOPLE_OK);
	people_end(p, "k1", NOW + 30);
	CHECK("over, never answered: nothing used", MAY("alice@example.org", "+37255500001") == PEOPLE_OK);
	people_end(p, "nobody's key", NOW);

	/* bob: one minute a day, two calls at once, which count together */
	people_begin(p, "b1", "bob@example.org", "+12125551234", NOW);
	people_begin(p, "b2", "bob@example.org", "+12125551234", NOW);
	people_answered(p, "b1", NOW);
	CHECK("29 s and none yet", !people_over(p, NOW + 29, keys, 4));
	people_answered(p, "b2", NOW + 30);
	CHECK("44 and 14", !people_over(p, NOW + 44, keys, 4));
	CHECK("45 and 15: both are to end", people_over(p, NOW + 45, keys, 4) == 2);
	people_end(p, "b1", NOW + 45);
	people_end(p, "b2", NOW + 45);
	CHECK("spent", people_may_call(p, "bob@example.org", "+12125551234", NOW + 50) == PEOPLE_SPENT);
	CHECK("a new table does not give them back", people_load(p, "bob@example.org +37251234568 +1 2 1", NULL) == 1
		&& people_may_call(p, "bob@example.org", "+12125551234", NOW + 50) == PEOPLE_SPENT);
	CHECK("the next day does", people_may_call(p, "bob@example.org", "+12125551234", NOW + DAY) == PEOPLE_OK);

	/* over midnight only the new day's part counts */
	people_begin(p, "b3", "bob@example.org", "+12125551234", 20002 * DAY - 50);
	people_answered(p, "b3", 20002 * DAY - 50);
	CHECK("50 s and 9", !people_over(p, 20002 * DAY + 9, keys, 4));
	CHECK("the new day's minute", people_over(p, 20002 * DAY + 60, keys, 4) == 1);
	SAME("whose", keys[0], "b3");

	people_load(p, "", NULL);
	CHECK("taken out of the table in a call: it ends", people_over(p, 20002 * DAY + 10, keys, 4) == 1);
	people_end(p, "b3", 20002 * DAY + 10);
	CHECK("an empty table: nobody", MAY("bob@example.org", "+12125551234") == PEOPLE_STRANGER);
	HAS("told", people_words(PEOPLE_SHORT), "Emergency numbers do not work");
	people_free(p);
	DONE("people");
}
