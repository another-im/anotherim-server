/*
 * Copyright (c) 2026 Another Foundation MTÜ
 * SPDX-License-Identifier: MPL-2.0
 */
package im.another.openfire.server.captcha;

import im.another.openfire.server.common.Hashcash;
import org.junit.jupiter.api.Test;

import java.nio.charset.StandardCharsets;
import java.util.Base64;

import static org.junit.jupiter.api.Assertions.*;

class PageTest {
    private static Challenges.Open open(String prefix, boolean room) {
        return new Challenges.Open(Challenges.Kind.HERE, "k", new Hashcash.Challenge("id1", prefix, "abc", 1), null, room ? s -> { } : null);
    }

    @Test
    void aNickPutsNothingIntoThePage() {
        String html = Page.html(open("r@c.example/'><script>alert(1)</script>@SCRIPT@@SEND@&", true));
        assertTrue(html.contains("data-prefix='r@c.example/&#39;&gt;&lt;script&gt;alert(1)&lt;/script&gt;@SCRIPT@@SEND@&amp;'"));
        assertEquals(1, html.split("<script>", -1).length - 1);
    }

    @Test
    void onlyARoomsIsSentFromThePage() {
        assertTrue(Page.html(open("p", true)).contains("id='pow-send'"));
        assertFalse(Page.html(open("p", false)).contains("id='pow-send'"));
        assertFalse(Page.html(open("p", false)).contains("if it shows none"));
    }

    @Test
    void thePolicyAllowsItsOwnScriptAlone() {
        String html = Page.html(open("p", true));
        String script = html.substring(html.indexOf("<script>") + 8, html.indexOf("</script>"));
        String hash = Base64.getEncoder().encodeToString(Hashcash.sha256(script.getBytes(StandardCharsets.UTF_8)));
        String policy = Page.policy("https://example.com:5443/captcha/");
        assertTrue(policy.startsWith("default-src 'none'; script-src 'sha256-" + hash + "'; "));
        assertTrue(policy.contains("form-action 'self' https://example.com:5443;"));
        assertFalse(html.contains("http://") && !html.contains("http://www.w3.org/1999/xhtml"));
        assertFalse(html.contains("src="));
        assertTrue(Page.policy(null).contains("form-action 'self';"));
    }

    @Test
    void aPicturesPage() {
        Picture picture = new Picture("id1", "p<", "ACEF37", new byte[] {1}, 1);
        String room = Page.html(new Challenges.Open(Challenges.Kind.HERE, "k", picture, null, s -> { }));
        String registration = Page.html(new Challenges.Open(Challenges.Kind.REGISTRATION, "k", picture, null, null));
        for (String html : new String[] {room, registration}) {
            assertTrue(html.contains("<img src='id1/image'"));
            assertFalse(html.contains("ACEF37") || html.contains("<script") || html.contains("p<"));
        }
        assertTrue(room.contains("name='key'"));
        assertFalse(registration.contains("<form"), "sent from there it would use up what the client is to answer");
    }

    @Test
    void anotherSitesForm() {
        assertTrue(Page.foreign("cross-site"));
        assertTrue(Page.foreign("same-site"));
        assertFalse(Page.foreign("same-origin"));
        assertFalse(Page.foreign(null), "a browser that does not say it, or plain http");
    }
}
