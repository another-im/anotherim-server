/* Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0 */
/*
 * what the unit tests share.
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
static int failures, checks;
#define CHECK(what, cond) do { checks++; if (!(cond)) { failures++; printf("FAIL  %s (%s:%d)\n", what, __FILE__, __LINE__); } } while (0)
#define HAS(what, hay, needle) do { const char *h_ = (hay); checks++; if (!h_ || !strstr(h_, needle)) { failures++; printf("FAIL  %s: no '%s' in\n%s\n", what, needle, h_ ? h_ : "(null)"); } } while (0)
#define HASNT(what, hay, needle) do { const char *h_ = (hay); checks++; if (!h_ || strstr(h_, needle)) { failures++; printf("FAIL  %s: '%s' in\n%s\n", what, needle, h_ ? h_ : "(null)"); } } while (0)
#define SAME(what, a, b) do { const char *a_ = (a), *b_ = (b); checks++; if (!a_ || strcmp(a_, b_)) { failures++; printf("FAIL  %s: '%s', not '%s'\n", what, a_ ? a_ : "(null)", b_); } } while (0)
#define DONE(name) do { printf("%s: %d checks, %d failed\n", name, checks, failures); return failures != 0; } while (0)
