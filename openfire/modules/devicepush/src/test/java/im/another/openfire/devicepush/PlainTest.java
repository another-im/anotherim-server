/*
 * Copyright (c) 2026 Another Foundation MTÜ
 * SPDX-License-Identifier: MPL-2.0
 */
package im.another.openfire.devicepush;

import org.junit.jupiter.api.Test;
import org.xmpp.packet.JID;

import java.util.List;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertTrue;

/** The property plain: another App Server than apushd has the name push.<domain>. */
class PlainTest {
    private final Fakes ann = new Fakes();

    PlainTest() {
        ann.decider.settings(new Settings(120_000, 120_000, 20_000, 60_000, 5_000, 2_000, true, 20, true));
    }

    private static String enable(Fakes to, String service, String node, String... fields) {
        return to.decider.enable("ann", "phone", service, node, fields.length == 0 ? null : Fakes.form(fields));
    }

    @Test
    void anyClientMayRegisterThereAndIsPushed() {
        assertNotNull(enable(new Fakes(), Fakes.PUSH, "fpush"));
        assertNull(enable(ann, Fakes.PUSH, "fpush", "pushModule=monal"));
        ann.comes("bob@example.com");
        assertEquals(List.of("fpush contentless"), ann.pushed());
    }

    @Test
    void ourAppsRegistrationIsKeptAndNothingOfItSentThere() {
        assertNull(enable(ann, Fakes.PUSH, "ours", "apushMuted=carol@example.com"));
        assertNull(enable(ann, "push.elsewhere.example", "foreign", "apushMuted=carol@example.com"));
        ann.comes("bob@example.com");
        ann.decider.wake("ann", "phone");
        assertTrue(ann.pushes.stream().allMatch(p -> p.node().equals("foreign")) && ann.pushes.size() == 2, "" + ann.pushes);
        assertEquals(List.of("foreign", "ours"), ann.nodes());
    }

    @Test
    void whatItRefusesCostsNoRegistrationThere() {
        assertNull(enable(ann, Fakes.PUSH, "fpush", "pushModule=monal"));
        assertNull(enable(ann, "push.elsewhere.example", "foreign", "pushModule=monal"));
        for (Registration r : ann.of("ann")) {
            ann.decider.answered(r, r.service, "cancel", "item-not-found");
        }
        assertEquals(List.of("fpush"), ann.nodes());
    }

    @Test
    void anotherServerIsForeignThereAndNobodyElse() {
        for (String from : List.of("elsewhere.example", "eve@elsewhere.example/x", "notexample.com")) {
            assertTrue(Taps.isForeign(new JID(from), new JID(Fakes.PUSH), "example.com"), from);
        }
        for (String from : List.of("example.com", "ann@example.com/phone", "mux.example.com")) {
            assertFalse(Taps.isForeign(new JID(from), new JID(Fakes.PUSH), "example.com"), from);
        }
        assertFalse(Taps.isForeign(new JID("elsewhere.example"), new JID("example.com"), "example.com"));
        assertFalse(Taps.isForeign(new JID(Fakes.PUSH), new JID("push.elsewhere.example"), "example.com"));
    }
}
