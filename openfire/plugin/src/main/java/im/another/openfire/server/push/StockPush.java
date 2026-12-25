/*
 * Copyright (C) 2026 Paavel A.
 * SPDX-License-Identifier: MIT
 */
package im.another.openfire.server.push;

import org.dom4j.DocumentHelper;
import org.dom4j.Element;
import org.dom4j.QName;
import org.jivesoftware.openfire.OfflineMessage;
import org.jivesoftware.openfire.OfflineMessageListener;
import org.jivesoftware.openfire.interceptor.PacketInterceptor;
import org.jivesoftware.openfire.session.LocalClientSession;
import org.jivesoftware.openfire.session.Session;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.xmpp.packet.Message;
import org.xmpp.packet.Packet;

import java.util.HashMap;
import java.util.LinkedHashMap;
import java.util.Map;
import java.util.Objects;
import java.util.function.BiConsumer;

/**
 * Push for a deployment without our push service (plugin.anotherim.push.plain): what the pushnotification plugin does by its
 * defaults, for the registrations our module keeps. Every message with a text that goes to a device of the account, or into the
 * offline store, is pushed to each of its App Servers, saying "New Message" and no more: once in five minutes, and not more than
 * six in a second. Nothing is decided, sealed or counted, and no registration is lost by it.
 */
final class StockPush implements PacketInterceptor, OfflineMessageListener {
    private static final Logger Log = LoggerFactory.getLogger(StockPush.class);
    private static final long AGAIN_MS = 5 * 60_000;
    private static final int A_SECOND = 6;
    private static final int REMEMBERED = 1000;

    private final Server server;
    private final Store store;
    private final BiConsumer<String, Runnable> later;
    /** By account, the messages pushed for and when, the oldest first. */
    private final Map<String, LinkedHashMap<String, Long>> recent = new HashMap<>();
    private long sweepAt;

    /** @param later runs a task of an account in its order, on a thread that may ask the database. */
    StockPush(Server server, Store store, BiConsumer<String, Runnable> later) {
        this.server = server;
        this.store = store;
        this.later = later;
    }

    @Override
    public void interceptPacket(Packet packet, Session session, boolean incoming, boolean processed) {
        if (!incoming && processed && packet instanceof Message m && session instanceof LocalClientSession c && !c.isAnonymousUser()) {
            message(c.getAddress().getNode(), m);
        }
    }

    @Override
    public void messageStored(OfflineMessage message) {
        message(message.getTo().getNode(), message);
    }

    @Override
    public void messageBounced(Message message) {
    }

    /** A message on its way to the account. */
    void message(String username, Message m) {
        try {
            String body = m.getBody();
            if (username == null || body == null || body.isEmpty()) {
                return;
            }
            String key = Bounded.hash(Objects.toString(m.getID(), "") + "\0" + m.getFrom() + "\0" + body);
            later.accept(username, () -> push(username, key));
        } catch (RuntimeException e) {
            // caught here: Openfire would log the stanza with it
            Log.error("A message is not looked at: {}", e.getClass().getName());
        }
    }

    private void push(String username, String key) {
        var registrations = store.of(username);
        if (registrations.isEmpty() || !due(username, key)) {
            return;
        }
        for (Registration r : registrations) {
            String domain = Jids.key(r.serviceDomain());
            // one that is not connected, and another App Server under our service's name, which is no use to our own app
            if (server.isAway(domain) || r.apush && domain.equals("push." + server.domain())) {
                Log.debug("Not pushed for {}: {}", username, r);
            } else {
                server.publish(r, summary(), true);
            }
        }
    }

    private synchronized boolean due(String username, String key) {
        long now = server.now();
        if (now >= sweepAt) {
            sweepAt = now + 60_000;
            recent.values().removeIf(all -> all.values().stream().allMatch(at -> now - at >= AGAIN_MS));
        }
        LinkedHashMap<String, Long> all = recent.computeIfAbsent(username, u -> new LinkedHashMap<>());
        all.values().removeIf(at -> now - at >= AGAIN_MS);
        if (all.containsKey(key) || all.values().stream().filter(at -> now - at < 1000).count() >= A_SECOND) {
            return false;
        }
        all.put(key, now);
        if (all.size() > REMEMBERED) {
            all.remove(all.keySet().iterator().next());
        }
        return true;
    }

    /** The pushnotification plugin's summary by its defaults. */
    static Element summary() {
        Element form = DocumentHelper.createElement(QName.get("x", Registration.DATA)).addAttribute("type", "form");
        form.addElement("field").addAttribute("var", "FORM_TYPE").addAttribute("type", "hidden").addElement("value").setText("urn:xmpp:push:summary");
        form.addElement("field").addAttribute("var", "message-count").addAttribute("type", "text-single").addElement("value").setText("1");
        form.addElement("field").addAttribute("var", "last-message-sender").addAttribute("type", "text-single");
        form.addElement("field").addAttribute("var", "last-message-body").addAttribute("type", "text-single").addElement("value").setText("New Message");
        return form;
    }
}
