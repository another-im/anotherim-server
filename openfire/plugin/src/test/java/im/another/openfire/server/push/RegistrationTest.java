/*
 * Copyright (C) 2026 Paavel A.
 *
 * Licensed under the GNU General Public License, version 3 (the "License");
 * you may not use this file except in compliance with the License.
 * You may obtain a copy of the License at
 *
 *     https://www.gnu.org/licenses/gpl-3.0.txt
 *
 * Unless required by applicable law or agreed to in writing, software
 * distributed under the License is distributed on an "AS IS" BASIS,
 * WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
 * See the License for the specific language governing permissions and
 * limitations under the License.
 */
package im.another.openfire.server.push;

import org.dom4j.Element;
import org.junit.jupiter.api.Test;

import java.util.Base64;
import java.util.List;
import java.util.stream.IntStream;

import static im.another.openfire.server.push.Fakes.form;
import static im.another.openfire.server.push.Fakes.reg;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

/** As mod_apush_tests' bind, bind_refuses, list_limits, parse, and Prosody's low-order key. */
class RegistrationTest {
    private static Registration of(Element form) throws Registration.Refused {
        return Registration.of("ann", Fakes.PUSH, "tok", "phone", form, 1, 2);
    }

    private static List<String> vars(Element form) {
        return form.elements("field").stream().map(f -> f.attributeValue("var")).toList();
    }

    @Test
    void apushIsToldByTheFieldsOnlyItsClientsSet() {
        for (String f : List.of("apushEncryptionPublicKey=x", "apushCalls=also", "apushMuted=", "apushMentionsOnly=", "apushQuiet=")) {
            assertTrue(Registration.isApush(form(f)), f);
        }
        assertFalse(Registration.isApush(null));
        assertFalse(Registration.isApush(form()));
        assertFalse(Registration.isApush(form("secret=s")));
        assertFalse(Registration.isApush(form("pushModule=monalProdiOS")));
        assertFalse(Registration.isApush(form("apushAccount=ann@example.com", "apushResource=r")));
    }

    @Test
    void theListsAreNormalisedAndTheAccountIsNeverTheClientsWord() {
        Registration r = reg("pushModule=anotherimIOS", "apushAccount=eve@example.com", "apushResource=x",
            "apushMuted=Bob@Example.COM", "apushMuted=carol@example.com 99", "apushMuted=bad@",
            "apushMentionsOnly=Room@Conference.example.com Ann");
        assertEquals("ann", r.username);
        assertEquals("phone", r.resource);
        assertEquals("anotherimIOS", r.module);
        assertEquals(List.of(new Registration.Muted("bob@example.com", 0), new Registration.Muted("carol@example.com", 99)), r.muted);
        assertEquals(List.of(new Registration.Chat("room@conference.example.com", "Ann")), r.mentionsOnly);
    }

    @Test
    void aBadKeyOrCallsIsRefused() throws Exception {
        for (String f : List.of("apushEncryptionPublicKey=not base64!",
            "apushEncryptionPublicKey=" + Base64.getEncoder().encodeToString(new byte[] {1, 2, 3}),
            "apushEncryptionPublicKey=" + Base64.getEncoder().encodeToString(new byte[32]), "apushCalls=sometimes")) {
            assertThrows(Registration.Refused.class, () -> of(form(f)), f);
        }
        assertTrue(of(form("apushCalls=only")).callsOnly());
        assertFalse(of(form("apushCalls=also")).callsOnly());
    }

    @Test
    void theListsHaveLimits() {
        assertEquals(1000, reg(IntStream.range(0, 1100).mapToObj(i -> "apushMuted=u" + i + "@example.com").toArray(String[]::new)).muted.size());
        assertEquals(0, reg("apushMuted=" + "a".repeat(3100) + "@example.com").muted.size());
        int kept = reg(IntStream.range(0, 160).mapToObj(i -> "apushMuted=" + "b".repeat(900) + i + "@example.com")
            .toArray(String[]::new)).muted.size();
        assertTrue(kept < 160 && kept > 130, "" + kept);
    }

    @Test
    void theEntriesOfTheLists() {
        assertEquals("bob@example.com", Registration.muted("Bob@Example.com").chat());
        assertEquals("example.com", Registration.muted("example.com").chat());
        assertEquals("x@xn--mnchen-3ya.de", Registration.muted("x@münchen.de").chat());
        assertEquals(42, Registration.muted("bob@example.com 42").until());
        for (String bad : List.of("bob@example.com/res", "@example.com", "bob@", "bob@example.com soon", "bob@example.com ",
            "bob@example.com 123456789012345678901", "a b c", "", "@", "@@")) {
            assertNull(Registration.muted(bad), bad);
        }
        assertEquals("Ann Smith", Registration.chat("room@c.example.com Ann Smith", true).nick());
        for (String bad : List.of("room@c.example.com", "room@c.example.com ", "room@c/x Ann")) {
            assertNull(Registration.chat(bad, true), bad);
        }
        assertNotNull(Registration.chat("bob@example.com", false));
    }

    @Test
    void noFieldOfOursReachesTheAppServerButTheTagOfItsPublicPath() {
        Registration r = reg("FORM_TYPE=http://jabber.org/protocol/pubsub#publish-options", "pushModule=m", "secret=s",
            "apushTag=t", "apushRead=1", "apushNickMentions=1", "apushMuted=bob@example.com");
        assertEquals(List.of("FORM_TYPE", "pushModule", "secret", "apushTag"), vars(r.options));
        assertTrue(r.read && r.nickMentions);
        assertFalse(reg("apushRead=0").read);
        assertTrue(reg("apushRead=true").read);
    }

    @Test
    void aStoredRegistrationIsReadBackTheSame() throws Exception {
        Registration r = reg("pushModule=m", "apushCalls=also", "apushRead=1", "apushMuted=Bob@example.com 1800000000",
            "apushMentionsOnly=room@c.example.com Ann B", "apushQuiet=eve@example.com");
        Registration again = of(Fakes.parse(r.stored));
        assertEquals(r.stored, again.stored);
        assertEquals(r.muted, again.muted);
        assertEquals(r.mentionsOnly, again.mentionsOnly);
        assertEquals(r.quiet, again.quiet);
        assertEquals(r.id, again.id);
        assertEquals(r.options.asXML(), again.options.asXML());
        // a list with nothing valid keeps it an apush one
        assertTrue(of(Fakes.parse(of(form("apushMuted=@")).stored)).apush);
    }

    @Test
    void anotherClientsFormIsKeptAsSentWithinALimit() throws Exception {
        Registration r = of(form("secret=s", "pushModule=monal"));
        assertFalse(r.apush);
        assertEquals(List.of("secret", "pushModule"), vars(r.options));
        assertNull(of(null).options);
        assertThrows(Registration.Refused.class, () -> of(form("secret=" + "x".repeat(20_000))));
        assertThrows(Registration.Refused.class, () -> of(form("apushCalls=also", "secret=" + "x".repeat(20_000))));
        assertThrows(Registration.Refused.class,
            () -> Registration.of("ann", Fakes.PUSH, "t".repeat(5000), "phone", null, 1, 1));
    }

    @Test
    void theLogNamesNoToken() throws Exception {
        assertFalse(of(form("secret=hush")).toString().contains("tok"));
        assertFalse(of(form("secret=hush")).toString().contains("hush"));
    }
}
