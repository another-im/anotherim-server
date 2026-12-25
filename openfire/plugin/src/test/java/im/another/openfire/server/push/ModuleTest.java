/*
 * Copyright (C) 2026 Paavel A.
 * SPDX-License-Identifier: MIT
 */
package im.another.openfire.server.push;

import org.junit.jupiter.api.Test;
import org.xmpp.packet.IQ;
import org.xmpp.packet.JID;

import java.util.ArrayList;
import java.util.Collections;
import java.util.List;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertTrue;

/** The parts around the decisions that need no server. */
class ModuleTest {
    @Test
    void anotherAccountsRegistrationsAreNotToBeAskedFor() {
        JID ann = new JID("ann@example.com/phone");
        assertTrue(PushIqHandler.isOwn(ann, null, "example.com"));
        assertTrue(PushIqHandler.isOwn(ann, new JID("example.com"), "example.com"));
        assertTrue(PushIqHandler.isOwn(ann, new JID("ann@example.com"), "example.com"));
        for (String to : List.of("bob@example.com", "ann@example.com/phone", "example.com/x", "ann@elsewhere.example", "elsewhere.example")) {
            assertFalse(PushIqHandler.isOwn(ann, new JID(to), "example.com"), to);
        }
    }

    @Test
    void aPublishIsXep0357sFromTheServersOwnName() throws Exception {
        Registration r = Fakes.reg("pushModule=m", "secret=s", "apushTag=t", "apushMuted=bob@example.com");
        IQ iq = OpenfireServer.publishIq(r, Fakes.form("FORM_TYPE=urn:xmpp:push:summary"), "example.com");
        assertEquals("example.com", iq.getFrom().toString());
        assertEquals("push.example.com", iq.getTo().toString());
        assertEquals("tok", iq.getChildElement().element("publish").attributeValue("node"));
        String xml = iq.toXML();
        assertTrue(xml.contains("urn:xmpp:push:summary") && xml.contains("<value>s</value>"));
        for (String ours : List.of("bob@example.com", "apushMuted", "apushEncryptionPublicKey", "ann")) {
            assertFalse(xml.contains(ours), ours);
        }
        Registration plain = Registration.of("ann", "p.example", "n", "r", null, 1, 1);
        IQ bare = OpenfireServer.publishIq(plain, null, "example.com");
        assertNull(bare.getChildElement().element("publish-options"));
        assertNull(bare.getChildElement().element("publish").element("item").element("notification").element("x"));
    }

    @Test
    void aSessionIsHeldADayThenWokenThenEnds() {
        long min = 60_000;
        long day = 24 * 60 * min;
        long since = 1_000_000;
        assertEquals(Track.Hold.KEEP, Track.decide(since + day - 1, since, 0, 0, 5 * min, day));
        assertEquals(Track.Hold.WAKE, Track.decide(since + day + 1, since, 0, 0, 5 * min, day));
        assertEquals(Track.Hold.KEEP, Track.decide(since + day + min, since, 0, since + day, 5 * min, day));
        assertEquals(Track.Hold.END, Track.decide(since + day + 3 * min, since, 0, since + day, 5 * min, day));
        // a push of something gives it the server's own time from there
        assertEquals(Track.Hold.KEEP, Track.decide(since + 14 * min, since, since + 10 * min, 0, 5 * min, day));
        assertEquals(Track.Hold.END, Track.decide(since + 16 * min, since, since + 10 * min, 0, 5 * min, day));
        // one before it was last detached does not count
        assertEquals(Track.Hold.KEEP, Track.decide(since + 16 * min, since, since - min, since - min, 5 * min, day));
        assertEquals(Track.Hold.KEEP, Track.decide(since + 4 * min, since, 0, 0, 5 * min, 0));
    }

    @Test
    void theBaseShowsItsUnacknowledgedStanzas() throws Exception {
        assertNotNull(UnackedQueue.open());
    }

    @Test
    void anAccountsWorkIsDoneInOrderAndWhatDoesNotFitIsRefused() throws Exception {
        Lanes lanes = new Lanes(() -> new Fakes().decider, () -> Settings.DEFAULTS);
        List<Integer> done = Collections.synchronizedList(new ArrayList<>());
        CountDownLatch gate = new CountDownLatch(1);
        CountDownLatch last = new CountDownLatch(1);
        lanes.submit("ann", d -> {
            try {
                gate.await();
            } catch (InterruptedException e) {
                Thread.currentThread().interrupt();
            }
        });
        lanes.submit("ann", d -> {
            throw new IllegalStateException("one that fails stops nothing");
        });
        int taken = 0;
        for (int i = 0; i < 5000; i++) {
            int n = i;
            taken += lanes.submit("ann", d -> done.add(n)) ? 1 : 0;
        }
        assertTrue(taken <= 2000 && taken >= 1990, "" + taken);
        gate.countDown();
        while (!lanes.submit("ann", d -> last.countDown())) {
            Thread.sleep(1);
        }
        assertTrue(last.await(5, TimeUnit.SECONDS));
        assertEquals(taken, done.size());
        assertEquals(done.stream().sorted().toList(), done);

        CountDownLatch checked = new CountDownLatch(1);
        lanes.start();
        lanes.later("ann", 300, d -> checked.countDown());
        assertFalse(checked.await(200, TimeUnit.MILLISECONDS));
        assertTrue(checked.await(5, TimeUnit.SECONDS));
        lanes.stop();
        assertFalse(lanes.submit("ann", d -> { }));
    }

    @Test
    void theLogSaysWhatFailedAndWhereAndNoStanza() {
        String said = Lanes.where(new IllegalStateException("<body>secret</body>", new RuntimeException("<body>secret</body>")));
        assertFalse(said.contains("secret"));
        assertTrue(said.startsWith("java.lang.IllegalStateException at ") && said.contains("ModuleTest"), said);
    }

    @Test
    void whatConcernsManyIsSortedOutOnTheLanes() throws Exception {
        Lanes lanes = new Lanes(() -> new Fakes().decider, () -> Settings.DEFAULTS);
        java.util.Set<Seats.Seat> all = new java.util.HashSet<>();
        for (int i = 0; i < 200; i++) {
            all.add(new Seats.Seat("u" + i / 2, "d" + i % 2));
        }
        java.util.Map<String, Integer> seats = new java.util.concurrent.ConcurrentHashMap<>();
        java.util.Set<Thread> threads = java.util.concurrent.ConcurrentHashMap.newKeySet();
        CountDownLatch done = new CountDownLatch(100);
        lanes.each(all, Seats.Seat::username, (d, user, its) -> {
            seats.merge(user, its.size(), Integer::sum);
            threads.add(Thread.currentThread());
            done.countDown();
        });
        assertTrue(done.await(5, TimeUnit.SECONDS));
        assertEquals(100, seats.size());
        assertTrue(seats.values().stream().allMatch(n -> n == 2) && threads.size() == 4 && !threads.contains(Thread.currentThread()));
        lanes.stop();
    }

    @Test
    void whatIsRememberedIsBoundedAndPasses() {
        Bounded<Integer> b = new Bounded<>(3, 1000);
        for (int i = 0; i < 10; i++) {
            b.put("k" + i, i, 0);
        }
        assertEquals(3, b.size());
        assertNull(b.get("k6", 0));
        assertEquals(9, b.get("k9", 999));
        assertNull(b.get("k9", 1000));
        assertTrue(Bounded.key("a", "x".repeat(5000)).length() < 40);
    }
}
