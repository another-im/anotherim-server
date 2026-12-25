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
import org.jivesoftware.openfire.interceptor.PacketRejectedException;
import org.jivesoftware.openfire.session.LocalClientSession;
import org.jivesoftware.openfire.session.Session;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.xmpp.packet.IQ;
import org.xmpp.packet.JID;
import org.xmpp.packet.Message;
import org.xmpp.packet.Packet;
import org.xmpp.packet.PacketError;

import java.util.HashMap;
import java.util.LinkedHashMap;
import java.util.Map;
import java.util.Objects;
import java.util.function.BiConsumer;
import java.util.function.Consumer;

/**
 * Push for a deployment without our push service (plugin.anotherim.push.plain): what the pushnotification plugin does by its
 * defaults, for the registrations our module keeps. Every message with a text, or encrypted, that goes to a device of the account
 * or into the offline store is pushed to each of its App Servers, saying "New Message" and no more: once in five minutes, and not more than
 * six in a second. (An encrypted one without a text is not pushed by that plugin; the stock modules of ejabberd and Prosody do.)
 * Nothing is decided, sealed or counted, and no registration is lost by it. With the fence
 * (plugin.anotherim.push.fence) what another server sends to push.<domain> is refused: the App Server that has the name in place of
 * ours may have no list of its own of who it works for.
 */
final class StockPush implements PacketInterceptor, OfflineMessageListener {
    private static final Logger Log = LoggerFactory.getLogger(StockPush.class);
    private static final long AGAIN_MS = 5 * 60_000;
    private static final int A_SECOND = 6;
    private static final int REMEMBERED = 1000;

    private final Server server;
    private final Store store;
    private final BiConsumer<String, Runnable> later;
    private final Consumer<IQ> refuse;
    private final boolean fence;
    /** By account, the messages pushed for and when, the oldest first. */
    private final Map<String, LinkedHashMap<String, Long>> recent = new HashMap<>();
    private long sweepAt;

    /**
     * @param later runs a task of an account in its order, on a thread that may ask the database
     * @param refuse sends an answer to another server
     * @param fence whether push.<domain> is closed to other servers
     */
    StockPush(Server server, Store store, BiConsumer<String, Runnable> later, Consumer<IQ> refuse, boolean fence) {
        this.server = server;
        this.store = store;
        this.later = later;
        this.refuse = refuse;
        this.fence = fence;
    }

    @Override
    public void interceptPacket(Packet packet, Session session, boolean incoming, boolean processed) throws PacketRejectedException {
        if (fence && incoming && !processed && isForeign(packet.getFrom(), packet.getTo(), server.domain())) {
            if (packet instanceof IQ iq && iq.isRequest()) {
                IQ answer = IQ.createResultIQ(iq);
                answer.setError(PacketError.Condition.service_unavailable);
                refuse.accept(answer);
            }
            throw new PacketRejectedException("push." + server.domain() + " works for this server alone");
        }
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
            Element encrypted = encrypted(m);
            if (username == null || (body == null || body.isEmpty()) && encrypted == null) {
                return;
            }
            String key = Bounded.hash(Objects.toString(m.getID(), "") + "\0" + m.getFrom() + "\0" + (encrypted == null ? body : encrypted.asXML()));
            later.accept(username, () -> push(username, key));
        } catch (RuntimeException e) {
            // caught here: Openfire would log the stanza with it
            Log.error("A message is not looked at: {}", e.getClass().getName());
        }
    }

    /** Whether another server sends something to our push service's name. */
    static boolean isForeign(JID from, JID to, String ours) {
        if (from == null || to == null || !("push." + ours).equals(Jids.key(to.getDomain()))) {
            return false;
        }
        String sender = Jids.key(from.getDomain());
        return !sender.equals(ours) && !sender.endsWith("." + ours);
    }

    /** What is encrypted in a message: by OMEMO, OpenPGP (XEP-0373, XEP-0027) or anything else that calls it so; null for nothing. */
    private static Element encrypted(Message m) {
        if (m.getType() == Message.Type.error || m.getType() == Message.Type.headline) {
            return null;
        }
        return m.getElement().elements().stream()
            .filter(e -> e.getName().equals("encrypted") || e.getName().equals("openpgp") && e.getNamespaceURI().equals("urn:xmpp:openpgp:0")
                || e.getName().equals("x") && e.getNamespaceURI().equals("jabber:x:encrypted"))
            .findFirst().orElse(null);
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
