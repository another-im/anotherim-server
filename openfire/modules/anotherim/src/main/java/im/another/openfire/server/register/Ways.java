/*
 * Copyright (c) 2026 Another Foundation MTÜ
 * SPDX-License-Identifier: MPL-2.0
 */
package im.another.openfire.server.register;

import im.another.openfire.server.captcha.Asker;
import im.another.openfire.server.common.Networks;
import im.another.openfire.server.common.Settings;
import org.jivesoftware.openfire.nio.NettyConnection;
import org.jivesoftware.openfire.session.LocalClientSession;

import java.net.UnknownHostException;
import java.util.Set;

/**
 * Who may make an account in an app, as `make env` REGISTRATION says on every server: everybody (OPEN), nobody (no way at
 * all), or by any of invite, captcha and lan. The property register.by has the words; without it Openfire's own
 * register.inband says whether it is "invite captcha" or closed.
 *
 * LAN: from register.lan, but never from the loopback, a link-local address, register.not-lan or register.own-networks
 * (own-networks.sh says why; without that property nobody counts), and over a plain connection alone: the WebSocket and
 * BOSH are made for proxies, whose address it would be.
 */
record Ways(boolean open, boolean invite, boolean captcha, boolean lan) {
    private static final String NEVER = "127.0.0.0/8 ::1 169.254.0.0/16 fe80::/10 0.0.0.0/8 ::";

    static Ways now(boolean inband) {
        String by = Settings.text("register.by").trim();
        Set<String> words = Set.of((by.isEmpty() ? inband ? "invite captcha" : "closed" : by).split("\\s+"));
        boolean open = words.contains("open");
        return new Ways(open, open || words.contains("invite"), words.contains("captcha") && Asker.asks(),
            words.contains("lan"));
    }

    boolean closed() {
        return !(open || invite || captcha || lan);
    }

    boolean fromLan(LocalClientSession session) {
        String own = Settings.text("register.own-networks");
        if (!lan || own.isEmpty() || !(session.getConnection() instanceof NettyConnection)) {
            return false;
        }
        try {
            String address = session.getHostAddress();
            return new Networks(Settings.text("register.lan")).has(address)
                && !new Networks(NEVER + " " + own + " " + Settings.text("register.not-lan")).has(address);
        } catch (UnknownHostException e) {
            return false;
        }
    }

    /** What somebody is told who has no way in. */
    String refusal() {
        return closed() ? "Registration is closed on this server"
            : !invite ? "Registration on this server is from its own network only"
            : lan ? "Registration on this server is by invitation, or from its own network"
            : "Registration on this server is by invitation only";
    }
}
