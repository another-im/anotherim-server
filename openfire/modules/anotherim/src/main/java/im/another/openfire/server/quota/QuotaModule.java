/*
 * Copyright (c) 2026 Another Foundation MTÜ
 * SPDX-License-Identifier: MPL-2.0
 */
package im.another.openfire.server.quota;

import im.another.openfire.server.Module;
import im.another.openfire.server.common.Settings;
import im.another.openfire.server.common.Sql;
import im.another.openfire.server.common.Worker;
import org.dom4j.Element;
import org.dom4j.Namespace;
import org.dom4j.QName;
import org.jivesoftware.openfire.XMPPServer;
import org.jivesoftware.openfire.interceptor.InterceptorManager;
import org.jivesoftware.openfire.interceptor.PacketInterceptor;
import org.jivesoftware.openfire.interceptor.PacketRejectedException;
import org.jivesoftware.openfire.pubsub.CachingPubsubPersistenceProvider;
import org.jivesoftware.openfire.session.ClientSession;
import org.jivesoftware.openfire.session.Session;
import org.jivesoftware.openfire.user.DefaultUserProvider;
import org.jivesoftware.openfire.user.UserManager;
import org.jivesoftware.util.TaskEngine;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.xmpp.packet.IQ;
import org.xmpp.packet.JID;
import org.xmpp.packet.Message;
import org.xmpp.packet.Packet;
import org.xmpp.packet.PacketError;

import java.nio.charset.StandardCharsets;
import java.sql.SQLException;
import java.time.Duration;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.TimerTask;
import java.util.UUID;

/**
 * One storage quota an account, as mod_account_quota has it on ejabberd: every quota.interval seconds an account past
 * quota.limit loses its oldest archived messages, nothing else is ever deleted; at 80 and 95 per cent its person is told
 * (Told). A publish to a personal node that
 * would take what cannot be trimmed past the limit is refused resource-constraint. An account's own limit (Limits) comes
 * before quota.limit. Uploads have a quota of their own (UploadsModule).
 */
public class QuotaModule implements Module, PacketInterceptor {
    private static final Logger Log = LoggerFactory.getLogger(QuotaModule.class);
    static final String TEXT = "The account's storage is full";
    private static final String PUBSUB = "http://jabber.org/protocol/pubsub";
    private static final int REMEMBERED = 10_000;

    private static final Long UNKNOWN = Long.MAX_VALUE / 2;

    /** What an account keeps, never less than the truth: measured once, publishes added; UNKNOWN: to be measured. */
    private final Map<String, Long> kept = new LinkedHashMap<>(16, 0.75f, true) {
        @Override
        protected boolean removeEldestEntry(Map.Entry<String, Long> eldest) {
            return size() > REMEMBERED;
        }
    };
    private Worker worker;
    private TimerTask timer;
    private long last = System.nanoTime();

    @Override
    public String name() {
        return "quota";
    }

    /** A quota nobody has set is none: it deletes history. */
    static long limit() {
        return Limits.option(Limits.MESSAGES, Settings.text("quota.limit"));
    }

    /** The accounts' own limits as of some seconds ago, for the publishes; the cleanup asks the database. */
    private volatile Map<String, Map<String, Long>> own = Map.of();

    private long limit(String username) {
        Long limit = own.getOrDefault(username, Map.of()).get(Limits.MESSAGES);
        return limit != null ? limit : limit();
    }

    @Override
    public void start() throws Exception {
        if (!Sql.available(Log, "Accounts have no storage quota.")) {
            return;
        }
        Quota.define();
        own = Limits.all();
        if (limit() == Limits.NONE) {
            Log.info("Accounts have no storage quota but one of their own: plugin.anotherim.quota.limit is not set, or 0");
        }
        worker = new Worker("quota", 2);
        timer = new TimerTask() {
            @Override
            public void run() {
                worker.submit(() -> own = Limits.all());
                int interval = Settings.number("quota.interval", 3600);
                if (interval > 0 && System.nanoTime() - last >= Duration.ofSeconds(interval).toNanos()
                        && worker.submit(QuotaModule.this::cleanup)) {
                    last = System.nanoTime();
                }
            }
        };
        TaskEngine.getInstance().schedule(timer, Duration.ofSeconds(5), Duration.ofSeconds(5));
        InterceptorManager.getInstance().addInterceptor(this);
    }

    @Override
    public void stop() {
        InterceptorManager.getInstance().removeInterceptor(this);
        if (timer != null) {
            TaskEngine.getInstance().cancelScheduledTask(timer);
            worker.stop();
        }
    }

    private void cleanup() throws SQLException {
        if (!(UserManager.getUserProvider() instanceof DefaultUserProvider)) {
            return; // the accounts are not in ofUser: everybody would count as gone
        }
        String domain = domain();
        boolean ours = Quota.ownAccounts();
        for (Quota.Use a : Quota.near(domain, limit())) {
            String username = a.username();
            String news = ours ? Told.news(a, domain) : null;
            if (news != null) {
                tell(username, domain, news);
            }
            if (a.bytes() <= a.limit()) {
                continue;
            }
            Long own = Limits.own(Limits.MESSAGES, username);
            Quota.Trimmed t = Quota.trim(username, domain, own != null ? own : limit());
            if (t.messages() > 0) {
                Log.info("{} is past its quota: its {} oldest archived messages went ({} bytes)", username, t.messages(), t.bytes());
            }
        }
        Quota.forget(domain);
        Told.forget();
    }

    /** An ordinary message of the server's own address; it waits for whoever is offline. */
    private static void tell(String username, String domain, String text) {
        Message message = new Message();
        message.setType(Message.Type.chat);
        message.setID(UUID.randomUUID().toString());
        message.setFrom(new JID(null, domain, null, true));
        message.setTo(new JID(username, domain, null, true));
        message.getElement().addAttribute(QName.get("lang", Namespace.XML_NAMESPACE), "en");
        message.setBody(text);
        XMPPServer.getInstance().getPacketRouter().route(message);
    }

    private static String domain() {
        return XMPPServer.getInstance().getServerInfo().getXMPPDomain();
    }

    /** A publish of a session to its own account's node; what else a stanza may be passes. */
    @Override
    public void interceptPacket(Packet packet, Session session, boolean incoming, boolean processed) throws PacketRejectedException {
        if (!incoming || processed || !(packet instanceof IQ iq) || iq.getType() != IQ.Type.set
                || !(session instanceof ClientSession client) || !client.isAuthenticated() || client.isAnonymousUser()) {
            return;
        }
        Element pubsub = iq.getChildElement();
        JID self = client.getAddress().asBareJID();
        if (pubsub == null || !pubsub.getNamespaceURI().startsWith(PUBSUB) || iq.getTo() != null && !self.equals(iq.getTo())) {
            return;
        }
        Element publish = PUBSUB.equals(pubsub.getNamespaceURI()) ? pubsub.element("publish") : null;
        if (publish == null) { // a retract, a purge, a node deleted: measured again at the next publish
            synchronized (kept) {
                kept.computeIfPresent(self.getNode(), (username, bytes) -> UNKNOWN);
            }
            return;
        }
        boolean fits;
        try {
            fits = fits(self, publish);
        } catch (SQLException e) {
            Log.warn("A publish was let through: what the account keeps could not be measured", e);
            return;
        }
        if (!fits) {
            PacketRejectedException refusal = new PacketRejectedException(TEXT);
            refusal.setRejectionError(new PacketError(PacketError.Condition.resource_constraint, PacketError.Type.wait, TEXT, "en"));
            throw refusal;
        }
    }

    private boolean fits(JID self, Element publish) throws SQLException {
        long limit = limit(self.getNode());
        if (limit == Limits.NONE) {
            synchronized (kept) {
                kept.remove(self.getNode()); // not followed: measured when a limit comes
            }
            return true;
        }
        long size = 0;
        List<String> ids = new ArrayList<>();
        for (Element item : publish.elements("item")) {
            ids.add(item.attributeValue("id", ""));
            for (Element payload : item.elements()) {
                size += payload.asXML().getBytes(StandardCharsets.UTF_8).length;
            }
        }
        String username = self.getNode();
        Long known;
        synchronized (kept) {
            known = kept.get(username);
            if (known != null && known + size <= limit) {
                kept.put(username, known + size);
                return true;
            }
        }
        long now = known != null ? limit : Quota.kept(username, self.toString());
        if (now + size > limit / 4 * 3) {
            // Openfire writes what is published some seconds later: near the limit, or after a publish of late, not without that
            if (XMPPServer.getInstance().getPubSubModule().getPersistenceProvider() instanceof CachingPubsubPersistenceProvider pending) {
                pending.flushPendingChanges(false);
            }
            now = Quota.kept(username, self.toString());
        }
        long replaced = now + size <= limit ? 0 : Quota.replaced(self.toString(), publish.attributeValue("node", ""), ids);
        boolean fits = now - replaced + size <= limit || size <= replaced;
        synchronized (kept) {
            kept.put(username, fits ? now - replaced + size : now);
        }
        return fits;
    }
}
