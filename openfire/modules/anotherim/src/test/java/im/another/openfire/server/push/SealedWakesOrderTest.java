/*
 * Copyright (c) 2026 Another Foundation MTÜ
 * SPDX-License-Identifier: MPL-2.0
 */
package im.another.openfire.server.push;

import im.another.openfire.server.push.Fakes.Push;
import im.another.openfire.server.push.Server.Device;
import org.dom4j.Element;
import org.junit.jupiter.api.Test;

import java.util.ArrayList;
import java.util.HashMap;
import java.util.HashSet;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Random;
import java.util.Set;

import static im.another.openfire.server.push.Fakes.ANN;
import static im.another.openfire.server.push.Fakes.PUSH;
import static im.another.openfire.server.push.Fakes.ROOM;
import static im.another.openfire.server.push.Fakes.body;
import static im.another.openfire.server.push.Fakes.event;
import static im.another.openfire.server.push.Fakes.stanza;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertTrue;

/**
 * The sealed wake in any order of what can happen (CASES.md, 7), five registrations and three rooms:
 * a line that wants a wake, its room not read after it, has one at last or the device was looked at after it, a signed
 * line a signed wake; no line wakes a device twice, nor once its room was read,
 * and none of our own does.
 */
class SealedWakesOrderTest {
    private static final int RUNS = 600;
    private static final int STEPS = 6;
    private static final List<String> ROOMS = List.of(ROOM, "work@conference.example.com", "home@conference.example.com");
    private static final int DEVICES = 5;
    private static final String LINE = "<encrypted xmlns='urn:xmpp:omemo:2'/>" + body("x");
    private static final String SIGNED = "<mention xmlns='https://ns.another.im/hints/0' any='1'/>";

    /** One run: the server, and what each device is still to be told. */
    private static final class Run {
        final int seed;
        final Random random;
        /** By which way a line is seen. */
        final Random ways;
        final Fakes ann = new Fakes();
        /** By device: a line's id, whether it is signed. */
        final Map<String, Map<String, Boolean>> untold = new LinkedHashMap<>();
        final Set<String> woke = new HashSet<>();
        final Map<String, String> roomOf = new HashMap<>();
        final Set<String> read = new HashSet<>();
        final StringBuilder steps = new StringBuilder();
        int ids;

        Run(int seed) {
            this.seed = seed;
            random = new Random(seed);
            ways = new Random(seed);
            for (int d = 0; d < DEVICES; d++) {
                Element form = Fakes.form("apushSealed=1", "apushEncryptionPublicKey=" + Fakes.deviceKey());
                Element field = form.addElement("field").addAttribute("var", "apushMentionsOnly");
                ROOMS.forEach(r -> field.addElement("value").setText(r + " ann"));
                assertNull(ann.decider.enable("ann", "d" + d, PUSH, "n" + d, form));
                untold.put("d" + d, new LinkedHashMap<>());
            }
        }

        void say(String what) {
            steps.append(what).append("; ");
        }

        String about() {
            return "run " + seed + ": " + steps;
        }

        /** What went out since the last look. */
        void look() {
            for (Push p : ann.pushes) {
                String device = "d" + p.node().substring(1);
                String id = p.summary().getString("id");
                assertTrue(!id.startsWith("own"), () -> "our own line woke, " + about());
                boolean signed = p.summary().getBoolean("any");
                assertTrue(!read.contains(id), () -> id + " woke after it was read, " + about());
                assertTrue(woke.add(device + " " + id), () -> id + " woke " + device + " twice, " + about());
                untold.get(device).values().removeIf(s -> signed || !s);
            }
            ann.pushes.clear();
        }

        void pass(long ms) {
            ann.pass(ms);
            look();
        }

        String room() {
            return ROOMS.get(random.nextInt(ROOMS.size()));
        }

        String device() {
            return "d" + random.nextInt(DEVICES);
        }

        Event line(String room, boolean signed) {
            String id = "g" + ++ids;
            roomOf.put(id, room);
            steps.append(id).append(signed ? " signed " : " ").append(room, 0, 4).append(' ');
            return event(stanza(room + "/bob", ANN, "groupchat", id, LINE + (signed ? SIGNED : "")), ann.now());
        }

        /** Lines to the devices with no session. */
        void lines(List<Event> lines) {
            for (Event e : lines) {
                untold.forEach((device, of) -> {
                    if (ann.device("ann", device) == Device.NONE) {
                        of.put(e.id(), "1".equals(e.any()));
                    }
                });
                boolean isIn = ways.nextBoolean(); // the desktop stands in the room, or it does not
                ann.present.put(e.bare(), isIn ? Set.of("ann/laptop") : Set.of());
                if (isIn) {
                    ann.decider.stands("ann", e);
                }
                if (!isIn || ways.nextBoolean()) {
                    ann.decider.arrived("ann", e);
                }
                ann.decider.stands("ann", event(stanza(e.bare() + "/ann", ANN, "groupchat", "own" + e.id(), LINE + SIGNED), ann.now()));
                look();
            }
            say("come");
        }

        /** Lines that waited at one device's session. */
        void queue(String device) {
            ann.devices.put(device, random.nextBoolean() ? Device.HELD : Device.AWAY);
            List<Event> lines = new ArrayList<>();
            for (int i = random.nextInt(4); i >= 0; i--) {
                Event e = line(room(), random.nextInt(3) > 0);
                untold.get(device).put(e.id(), "1".equals(e.any()));
                lines.add(e);
                if (random.nextInt(3) == 0) {
                    pass(1_000);
                }
            }
            say("queued at " + device);
            pass(random.nextInt(2) * 5_000);
            for (Event e : lines) {
                ann.decider.queued("ann", device, e, true);
                look();
            }
            if (random.nextBoolean()) {
                reads(lines.get(lines.size() - 1).bare(), random.nextBoolean());
            }
            if (random.nextInt(3) == 0) { // the session ends
                ann.devices.put(device, Device.NONE);
            }
        }

        /** The user reads a room on the desktop, and stays in it or not. */
        void reads(String room, boolean stays) {
            say((stays ? "in " : "reads ") + room.substring(0, 4));
            ann.devices.put("laptop", stays ? Device.ACTIVE : Device.NONE);
            if (stays) {
                ann.sends("laptop", room, body("here"));
            } else {
                ann.reads("laptop", room);
            }
            roomOf.forEach((id, r) -> {
                if (r.equals(room)) {
                    read.add(id);
                    untold.values().forEach(of -> of.remove(id));
                }
            });
            look();
        }

        void step() {
            switch (random.nextInt(13)) {
                case 0, 1 -> lines(List.of(line(room(), random.nextInt(3) > 0)));
                case 2 -> { // a line of each room and kind
                    List<Event> all = new ArrayList<>();
                    ROOMS.forEach(r -> all.addAll(List.of(line(r, false), line(r, true))));
                    lines(all);
                }
                case 3, 4 -> queue(device());
                case 5 -> reads(room(), true);
                case 6 -> ROOMS.forEach(r -> reads(r, true));
                case 7 -> reads(room(), false);
                case 8 -> {
                    say("the desktop goes");
                    ann.devices.put("laptop", Device.NONE);
                }
                case 9 -> {
                    say("a window");
                    pass(60_000);
                }
                case 10 -> {
                    say("the App Server goes or comes");
                    if (!ann.away.remove(PUSH)) {
                        ann.away.add(PUSH);
                    }
                }
                case 11 -> {
                    if (random.nextBoolean()) {
                        long back = 1_000L << random.nextInt(12);
                        say("the clock back by " + back / 1000 + " s");
                        ann.now -= back;
                    } else if (ann.away.isEmpty()) {
                        String device = device();
                        say("the brake at " + device);
                        Registration r = ann.of("ann").stream().filter(o -> o.resource.equals(device)).findFirst().orElseThrow();
                        for (int i = 0; i < 10; i++) {
                            ann.decider.sealed.take(r, ann.now());
                        }
                    }
                }
                default -> {
                    String device = device();
                    say(device + " looks");
                    ann.devices.put(device, Device.ACTIVE);
                    pass(2_000);
                    untold.get(device).clear();
                    ann.devices.put(device, random.nextBoolean() ? Device.HELD : Device.NONE);
                }
            }
        }

        void end() {
            ann.away.clear();
            ann.devices.put("laptop", Device.NONE);
            for (int i = 0; i < 1500; i++) { // 2 hours: the brake's whole store
                ann.now += 5_000;
                ann.decider.tick();
                look();
            }
            untold.forEach((device, of) -> assertEquals(Map.of(), of, () -> device + " never hears of them, " + about()));
        }
    }

    @Test
    void inAnyOrder() {
        for (int seed = 1; seed <= RUNS; seed++) {
            Run run = new Run(seed);
            for (int step = 0; step < STEPS; step++) {
                run.pass(run.random.nextInt(3) * 1_000);
                run.step();
                run.look();
            }
            run.end();
        }
    }
}
