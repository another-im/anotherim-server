/*
 * Copyright (c) 2026 Another Foundation MTÜ
 * SPDX-License-Identifier: MPL-2.0
 */
package im.another.openfire.server.quota;

import org.dom4j.DocumentHelper;
import org.dom4j.Element;
import org.junit.jupiter.api.Test;

import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import static org.junit.jupiter.api.Assertions.*;

/** The words for a limit, a slot as the plugin reads and writes it, and which slots are given. */
class LimitsTest {
    @Test
    void words() {
        assertEquals(5L << 30, Limits.parse("uploads", "5G"));
        assertEquals(500L << 20, Limits.parse("messages", "500M"));
        assertEquals(1L << 40, Limits.parse("uploads", "1T"));
        assertEquals(64L << 10, Limits.parse("uploads", "64K"));
        assertEquals(12, Limits.parse("uploads", "12"));
        assertEquals(0, Limits.parse("uploads", "0"));
        assertEquals(Limits.NONE, Limits.parse("messages", "unlimited"));
        for (String bad : new String[] {"", "-1", "5g", "5 G", "05", "1.5G", "lots", "9999999999T"}) {
            assertThrows(IllegalArgumentException.class, () -> Limits.parse("uploads", bad), bad);
        }
        for (String slip : new String[] {"0", "128", "1000K"}) {
            assertThrows(IllegalArgumentException.class, () -> Limits.parse("messages", slip), slip);
        }
        assertEquals(1L << 20, Limits.parse("messages", "1M"));
    }

    @Test
    void options() {
        assertEquals(Limits.NONE, Limits.option("uploads", null));
        assertEquals(Limits.NONE, Limits.option("uploads", "unlimited"));
        assertEquals(0, Limits.option("uploads", "0"));
        assertEquals(Limits.NONE, Limits.option("messages", "0"));
        assertEquals(7, Limits.option("messages", " 7 "));
    }

    @Test
    void sizesForPeople() {
        assertEquals("0 bytes", Limits.human(0));
        assertEquals("1000 bytes", Limits.human(1000));
        assertEquals("1.5 KiB", Limits.human(1536));
        assertEquals("100 MiB", Limits.human(100L << 20));
        assertEquals("1 GiB", Limits.human(1L << 30));
        assertEquals("2 TiB", Limits.human(2L << 40));
    }

    private static Element xml(String xml) throws Exception {
        return DocumentHelper.parseText(xml).getRootElement();
    }

    @Test
    void aSlotAsThePluginHasIt() throws Exception {
        assertEquals(7, UploadsModule.size(xml("<request xmlns='urn:xmpp:http:upload:0' filename='a' size=' 7 '/>")));
        assertEquals(8, UploadsModule.size(xml("<request xmlns='urn:xmpp:http:upload' size='7'><size>8</size></request>")));
        assertEquals(-1, UploadsModule.size(xml("<request xmlns='urn:xmpp:http:upload:0'/>")));
        assertEquals(-1, UploadsModule.size(xml("<request xmlns='urn:xmpp:http:upload:0' size='many'/>")));
        assertEquals("ab-1", UploadsModule.id(xml("<slot xmlns='urn:xmpp:http:upload:0'><put url='https://u.test/httpfileupload/ab-1/a%20b.jpg'/></slot>")));
        assertEquals("ab-1", UploadsModule.id(xml("<slot xmlns='urn:xmpp:http:upload'><put>https://u.test/x/ab-1/a.jpg</put></slot>")));
        assertNull(UploadsModule.id(xml("<slot xmlns='urn:xmpp:http:upload:0'/>")));
        assertNull(UploadsModule.id(xml("<slot xmlns='urn:xmpp:http:upload:0'><put url='https://u.test/../a'/></slot>")));
    }

    private long stored;
    private long clock;
    private int counts;
    private String given = "";
    private final Accounting accounting = new Accounting(owner -> {
        counts++;
        return new Uploads.Counted(stored, 0);
    }, (id, owner, size) -> {
        given += id + " " + owner + " " + size + ";";
        stored += size;
    }, () -> clock * 1_000_000_000L, new Accounting.Elsewhere() {
        @Override
        public Map<String, Long> others(String owner) {
            return others.size() > 1 ? others.remove(0) : others.get(0);
        }

        @Override
        public void tell(String owner, long bytes) {
            told += bytes + ";";
        }
    });
    /** What the others have at each look; the last stays. */
    private final List<Map<String, Long>> others = new ArrayList<>(List.of(Map.of()));
    private String told = "";

    @Test
    void whatOthersHaveCounts() throws Exception {
        assertTrue(ask("0", 100));
        assertEquals("", told, "whom nobody else has is not told of");
        others.set(0, Map.of("cloud", 300L));
        assertTrue(ask("1", 600), "to the byte");
        assertFalse(ask("2", 1));
        assertEquals("700;", told);
        assertEquals(700, accounting.bytes("ann"));
        // room at the first look, none at the second
        others.set(0, Map.of("cloud", 0L));
        others.add(Map.of("cloud", 300L));
        assertEquals(Accounting.Answer.FULL, accounting.ask("ann", "3", 1, 1000));
        assertEquals("700;701;700;", told, "taken back");
        accounting.delete("ann", "f", (o, i) -> new Uploads.Deletion(Uploads.Deleted.DONE, 600));
        stored = 10;
        accounting.answer("ann", "0", null);
        accounting.answer("ann", "1", null);
        assertEquals(List.of("ann"), accounting.open());
        accounting.tell("ann");
        assertEquals(List.of(), accounting.open());
        assertTrue(told.endsWith(";10;"), told);
        stored = 11; // changed by hand
        accounting.tell("ann");
        others.set(0, Map.of());
        accounting.tell("ann");
        assertTrue(told.endsWith(";10;11;"), told);
        assertEquals(0, accounting.bytes("eve"));
    }

    @Test
    void theRefusalNamesTheParts() {
        assertEquals("Your storage for files on this server is full (1 GiB)", UploadsModule.full(1L << 30, 5, Map.of("cloud", 0L)));
        assertEquals("Your storage for files on this server is full (1 GiB: chats 700 MiB, Nextcloud 324 MiB, voicemail 1 KiB)",
            UploadsModule.full(1L << 30, 700L << 20, new java.util.TreeMap<>(Map.of("cloud", 324L << 20, "voicemail", 1024L))));
    }

    private boolean ask(String key, long size) throws Exception {
        return accounting.ask("ann", key, size, 1000) == Accounting.Answer.YES;
    }

    @Test
    void toTheLimitAndNoFurther() throws Exception {
        stored = 100;
        assertTrue(ask("1", 500));
        assertTrue(ask("2", 400), "to the byte");
        assertFalse(ask("3", 1));
        accounting.answer("ann", "1", "id1");
        accounting.answer("ann", "2", null); // the plugin gave none
        assertEquals("id1 ann 500;", given);
        assertFalse(ask("3", 1), "counted again only after a while");
        assertEquals(1, counts);
        clock += 10;
        assertTrue(ask("3", 400), "the refused one no longer counts");
        assertEquals(2, counts);
        assertEquals(Accounting.Answer.YES, accounting.ask("bob", "1", 100, 1000), "another account");
    }

    @Test
    void whatIsNotAnsweredYetCounts() throws Exception {
        assertTrue(ask("1", 600));
        clock += 10;
        assertFalse(ask("2", 401));
        clock += 61;
        assertTrue(ask("2", 1000), "not for ever");
        // two of one id: neither is lost
        assertEquals(Accounting.Answer.YES, accounting.ask("ann", "2", 5, Limits.NONE));
        accounting.answer("ann", "2", "a");
        accounting.answer("ann", "2", "b");
        accounting.answer("ann", "2", "c");
        assertEquals("a ann 1000;b ann 5;c ann 0;", given);
    }

    @Test
    void whatCameWithoutALimitCountsUnderOne() throws Exception {
        assertTrue(ask("1", 10));
        assertEquals(Accounting.Answer.YES, accounting.ask("ann", "2", 5000, Limits.NONE));
        accounting.answer("ann", "2", "x");
        assertFalse(ask("3", 1));
    }

    @Test
    void whatIsDeletedMakesRoomAtOnce() throws Exception {
        stored = 1000;
        assertFalse(ask("1", 400));
        assertEquals(Uploads.Deleted.DONE, accounting.delete("ann", "f", (o, i) -> new Uploads.Deletion(Uploads.Deleted.DONE, 500)));
        accounting.delete("ann", "f", (o, i) -> new Uploads.Deletion(Uploads.Deleted.NONE, 500));
        assertTrue(ask("1", 400));
        assertFalse(ask("2", 101), "for its own bytes alone");
        assertEquals(1, counts, "and not by counting all again");
        accounting.delete("bob", "f", (o, i) -> new Uploads.Deletion(Uploads.Deleted.DONE, 5)); // never counted: nothing to do
    }

    @Test
    void oneFileDeletedManyTimesAtOnceIsFreedOnce() throws Exception {
        stored = 1000;
        assertFalse(ask("1", 1));
        java.util.concurrent.atomic.AtomicBoolean there = new java.util.concurrent.atomic.AtomicBoolean(true);
        java.util.concurrent.CountDownLatch go = new java.util.concurrent.CountDownLatch(1);
        Thread[] threads = new Thread[8];
        for (int i = 0; i < threads.length; i++) {
            threads[i] = new Thread(() -> {
                try {
                    go.await();
                    // as Uploads.delete: it looks, then removes
                    accounting.delete("ann", "f", (owner, id) -> {
                        boolean found = there.get();
                        try {
                            Thread.sleep(20);
                        } catch (InterruptedException e) {
                            throw new IllegalStateException(e);
                        }
                        there.set(false);
                        return new Uploads.Deletion(found ? Uploads.Deleted.DONE : Uploads.Deleted.NONE, 100);
                    });
                } catch (Exception e) {
                    throw new IllegalStateException(e);
                }
            });
            threads[i].start();
        }
        go.countDown();
        for (Thread t : threads) {
            t.join();
        }
        assertFalse(ask("2", 101));
        assertTrue(ask("2", 100));
    }

    @Test
    void noMoreThan200Open() throws Exception {
        for (int i = 0; i < 200; i++) {
            assertTrue(ask("k" + i, 1));
        }
        assertEquals(Accounting.Answer.MANY, accounting.ask("ann", "x", 1, 1000));
        assertEquals(Accounting.Answer.FULL, accounting.ask("ann", "x", 900, 1000));
        for (int i = 0; i < 200; i++) {
            accounting.answer("ann", "k" + i, "id" + i); // counted by the table from now on, as used
        }
        clock += 10;
        assertTrue(ask("x", 1));
    }

    @Test
    void manyAtOnce() throws Exception {
        java.util.concurrent.atomic.AtomicInteger yes = new java.util.concurrent.atomic.AtomicInteger();
        Thread[] threads = new Thread[16];
        for (int i = 0; i < threads.length; i++) {
            String key = "k" + i;
            threads[i] = new Thread(() -> {
                try {
                    if (ask(key, 300)) {
                        yes.incrementAndGet();
                    }
                } catch (Exception e) {
                    throw new IllegalStateException(e);
                }
            });
            threads[i].start();
        }
        for (Thread t : threads) {
            t.join();
        }
        assertEquals(3, yes.get());
    }
}
