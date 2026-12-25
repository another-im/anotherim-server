/*
 * Copyright (C) 2026 Paavel A.
 * SPDX-License-Identifier: MIT
 */
package im.another.openfire.server.common;

import org.junit.jupiter.api.Test;

import static org.junit.jupiter.api.Assertions.*;

class RateLimitTest {
    @Test
    void threePerWindowThenRefusedUntilItEnds() {
        RateLimit rate = new RateLimit(10);
        for (int i = 0; i < 3; i++) {
            assertTrue(rate.acquire("a", 3, 1000, 100));
        }
        assertFalse(rate.acquire("a", 3, 1000, 1099));
        assertTrue(rate.acquire("b", 3, 1000, 1099));
        assertTrue(rate.acquire("a", 3, 1000, 1100));
    }

    @Test
    void noLimitCountsNothing() {
        RateLimit rate = new RateLimit(1);
        for (int i = 0; i < 100; i++) {
            assertTrue(rate.acquire("a" + i, 0, 1000, 0));
            assertTrue(rate.acquire("a" + i, 1, 0, 0));
        }
        assertEquals(0, rate.size());
    }

    @Test
    void whatCameToNothingIsGivenBack() {
        RateLimit rate = new RateLimit(10);
        assertTrue(rate.acquire("a", 1, 1000, 0));
        rate.release("a");
        assertEquals(0, rate.size());
        assertTrue(rate.acquire("a", 1, 1000, 0));
        assertFalse(rate.acquire("a", 1, 1000, 0));
    }

    @Test
    void aFloodOfAddressesNeitherGrowsNorFrees() {
        RateLimit rate = new RateLimit(100);
        for (int i = 0; i < 1000; i++) {
            assertEquals(i < 100, rate.acquire("a" + i, 1, 1000, 0));
        }
        assertEquals(100, rate.size());
        assertFalse(rate.acquire("a5", 1, 1000, 500));
        assertTrue(rate.acquire("new", 1, 1000, 2000), "the ended windows went");
        assertEquals(1, rate.size());
    }

    @Test
    void anIpv6AddressCountsByIts64AMappedOneAsIpv4() {
        assertEquals("192.0.2.7", Addresses.key("192.0.2.7"));
        assertEquals("192.0.2.7", Addresses.key("::ffff:192.0.2.7"));
        assertEquals(Addresses.key("2001:db8:1:2::1"), Addresses.key("2001:db8:1:2:9:9:9:9%eth0"));
        assertNotEquals(Addresses.key("2001:db8:1:2::1"), Addresses.key("2001:db8:1:3::1"));
        assertEquals("?", Addresses.key(null));
        assertEquals("no:address", Addresses.key("no:address"));
    }
}
