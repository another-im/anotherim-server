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
import org.jivesoftware.openfire.XMPPServer;
import org.jivesoftware.openfire.event.UserEventDispatcher;
import org.jivesoftware.openfire.event.UserEventListener;
import org.jivesoftware.openfire.interceptor.InterceptorManager;
import org.jivesoftware.openfire.interceptor.PacketInterceptor;
import org.jivesoftware.openfire.interceptor.PacketRejectedException;
import org.jivesoftware.openfire.session.Session;
import org.jivesoftware.openfire.user.User;
import org.jivesoftware.openfire.user.UserManager;
import org.jivesoftware.util.JiveGlobals;
import org.jivesoftware.util.TaskEngine;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.xmpp.packet.IQ;
import org.xmpp.packet.JID;
import org.xmpp.packet.Packet;
import org.xmpp.packet.PacketError;

import java.io.IOException;
import java.nio.file.Path;
import java.sql.SQLException;
import java.time.Duration;
import java.util.Map;
import java.util.Set;
import java.util.TimerTask;

/**
 * The files an account sent (XEP-0363, the HTTP File Upload plugin), bounded: a slot for a file that would go past the
 * account's limit is refused resource-constraint, with a text; no file is ever deleted here. Every slot the plugin gives
 * is written down with whom it was given to (Uploads), the gateways' too, which have no limit.
 *
 * With other programs that keep files of the accounts the limit is one for all (Board).
 *
 * Both are seen on their way through Openfire's router, on every version of the plugin: the request before the plugin has
 * it, its answer before the client has it. A request to delete a file goes to DeleteHandler in that plugin's place.
 */
public class UploadsModule implements Module, PacketInterceptor, UserEventListener {
    private static final Logger Log = LoggerFactory.getLogger(UploadsModule.class);
    private static final String UPLOAD = "urn:xmpp:http:upload"; // and :0
    private static final String DISCO = "http://jabber.org/protocol/disco#info";
    static final String DIRECTORY = "plugin.httpfileupload.fileRepo";

    private static final long ROUND = Duration.ofHours(1).toNanos();

    /** Null: no other program keeps files of the accounts. */
    private final Board board = Board.in(Board.DIRECTORY);
    private final Accounting accounting = new Accounting(owner -> Uploads.counted(directory(), owner), Uploads::given, System::nanoTime,
        board == null ? Accounting.NOWHERE : new Accounting.Elsewhere() {
            @Override
            public Map<String, Long> others(String owner) {
                return board.others(owner);
            }

            @Override
            public void tell(String owner, long bytes) throws SQLException {
                board.publish(owner, bytes, Limits.own(Limits.UPLOADS, new JID(owner).getNode()));
            }
        });
    private long round = System.nanoTime() - ROUND;
    private TimerTask rounds;
    private DeleteHandler delete;
    private Worker worker;
    private TimerTask timer;

    @Override
    public String name() {
        return "uploads";
    }

    private static Path directory() throws IOException {
        String directory = JiveGlobals.getProperty(DIRECTORY);
        if (directory == null) {
            throw new IOException("the HTTP File Upload plugin keeps its files in a temporary directory: " + DIRECTORY + " is not set");
        }
        return Path.of(directory);
    }

    @Override
    public void start() throws Exception {
        if (!Sql.available(Log, "Uploads have no quota.")) {
            return;
        }
        Limits.define();
        Uploads.define();
        worker = new Worker("uploads", 1000);
        timer = new TimerTask() {
            @Override
            public void run() {
                worker.submit(() -> {
                    Limits.forget();
                    Uploads.settle(directory());
                });
            }
        };
        TaskEngine.getInstance().schedule(timer, Duration.ofMinutes(1), Duration.ofHours(1));
        if (board != null) {
            rounds = new TimerTask() {
                @Override
                public void run() {
                    worker.submit(UploadsModule.this::rounds);
                }
            };
            TaskEngine.getInstance().schedule(rounds, Duration.ofSeconds(5), Duration.ofMinutes(1));
        }
        delete = new DeleteHandler((owner, id) -> accounting.delete(owner, id, (o, i) -> Uploads.delete(directory(), o, i)), service(),
            UploadsModule::deletes);
        XMPPServer.getInstance().getIQRouter().addHandler(delete);
        InterceptorManager.getInstance().addInterceptor(this);
        UserEventDispatcher.addListener(this);
    }

    /**
     * Whom another program has anew is told of within a minute, and that a slot has run out; all are at the start and every
     * hour, by the files there are, so that no wrong number lasts.
     */
    private void rounds() {
        boolean all = System.nanoTime() - round >= ROUND;
        Set<String> due = board.people(domain(), !all);
        due.addAll(accounting.open());
        boolean ours; // else nobody is taken for gone: the accounts are kept elsewhere (LDAP), or that cannot be told
        try {
            ours = Quota.ownAccounts();
        } catch (SQLException e) {
            ours = false;
        }
        for (String address : due) {
            try {
                if (!ours || Uploads.exists(new JID(address).getNode())) {
                    accounting.tell(address);
                } else {
                    board.gone(address);
                }
            } catch (SQLException | IOException e) {
                Log.warn("What {} has here is not told to the other programs", address, e);
            }
        }
        if (all) {
            round = System.nanoTime();
            board.round(Uploads.now());
        }
    }

    /** An account is gone, and what is known of its files here. The files stay, as its own (Uploads.disown). */
    public void forget(String username) {
        accounting.forget(username + "@" + domain());
    }

    /** Its limits go with an account; one deleted past Openfire loses them within the hour (forget). */
    @Override
    public void userDeleting(User user, Map<String, Object> params) {
        worker.submit(() -> {
            Limits.reset(Limits.UPLOADS, user.getUsername());
            Limits.reset(Limits.MESSAGES, user.getUsername());
            if (board != null) {
                board.gone(user.getUsername() + "@" + domain());
            }
        });
    }

    @Override
    public void userCreated(User user, Map<String, Object> params) { // it may have had another's name before
        if (board != null) {
            String address = user.getUsername() + "@" + domain();
            worker.submit(() -> {
                board.made(address);
                accounting.tell(address);
            });
        }
    }

    @Override
    public void userModified(User user, Map<String, Object> params) {
    }

    private static boolean deletes() {
        return Settings.on("quota.uploads.delete", false);
    }

    private static String domain() {
        return XMPPServer.getInstance().getServerInfo().getXMPPDomain();
    }

    private static String service() {
        return "httpfileupload." + domain();
    }

    @Override
    public void stop() {
        UserEventDispatcher.removeListener(this);
        InterceptorManager.getInstance().removeInterceptor(this);
        if (delete != null) {
            XMPPServer.getInstance().getIQRouter().removeHandler(delete);
        }
        if (rounds != null) {
            TaskEngine.getInstance().cancelScheduledTask(rounds);
        }
        if (timer != null) {
            TaskEngine.getInstance().cancelScheduledTask(timer);
            worker.stop();
        }
    }

    @Override
    public void interceptPacket(Packet packet, Session session, boolean incoming, boolean processed) throws PacketRejectedException {
        if (!incoming || processed || !(packet instanceof IQ iq) || iq.getFrom() == null || iq.getTo() == null) {
            return;
        }
        String domain = domain();
        String service = service();
        if (iq.getType() == IQ.Type.get && service.equals(iq.getTo().getDomain())) {
            Element request = iq.getChildElement();
            if (request != null && request.getName().equals("request") && request.getNamespaceURI().startsWith(UPLOAD)) {
                asked(iq, request, domain);
            }
        } else if (iq.getType() == IQ.Type.set && service.equals(iq.getTo().toString())) {
            Element request = iq.getChildElement();
            if (request != null && deletes() && DeleteHandler.NAMESPACE.equals(request.getNamespaceURI())) {
                iq.setTo(domain); // to DeleteHandler, which answers for the service: the plugin does not know of it
            }
        } else if (service.equals(iq.getFrom().getDomain()) && (iq.getType() == IQ.Type.result || iq.getType() == IQ.Type.error)) {
            Element slot = iq.getType() == IQ.Type.result ? iq.getChildElement() : null;
            if (slot != null && deletes() && DISCO.equals(slot.getNamespaceURI()) && slot.attribute("node") == null) {
                slot.addElement("feature").addAttribute("var", DeleteHandler.NAMESPACE);
            }
            boolean given = slot != null && slot.getName().equals("slot") && slot.getNamespaceURI().startsWith(UPLOAD);
            if (given || iq.getType() == IQ.Type.error) {
                answered(iq, given ? id(slot) : null);
            }
        }
    }

    private void asked(IQ iq, Element request, String domain) throws PacketRejectedException {
        long size = size(request);
        JID from = iq.getFrom();
        String owner = from.toBareJID();
        if (size < 0) {
            return; // the plugin says what is wrong with it
        }
        long limit = Limits.NONE;
        if (domain.equals(from.getDomain())) {
            if (from.getNode() == null || !UserManager.getInstance().isRegisteredUser(from, false)) {
                return; // a guest, refused by the plugin
            }
            limit = limit(from.getNode());
        }
        if (limit == 0) {
            throw refusal(PacketError.Condition.forbidden, PacketError.Type.auth, "This account cannot send files on this server");
        }
        // a size the plugin refuses itself, in its own words
        long largest = JiveGlobals.getLongProperty("plugin.httpfileupload.maxFileSize", 50 * 1024 * 1024);
        if (largest > 0 && size > largest) {
            return;
        }
        Accounting.Answer answer;
        try {
            answer = accounting.ask(owner, key(from, iq), size, limit);
        } catch (SQLException | IOException e) {
            Log.warn("A slot was let through: what {} has stored could not be counted", owner, e);
            return;
        }
        if (answer == Accounting.Answer.YES) {
            return;
        }
        Log.info("An upload slot of {} bytes for {} refused ({}): {} bytes are its limit", size, owner, answer, limit);
        throw refusal(PacketError.Condition.resource_constraint, PacketError.Type.wait, answer == Accounting.Answer.MANY
            ? "Too many files are announced and not sent yet, try again in some minutes"
            : full(limit, accounting.bytes(owner), board == null ? Map.of() : board.others(owner)));
    }

    /** The parts are named when another program has one. */
    static String full(long limit, long bytes, Map<String, Long> others) {
        StringBuilder parts = new StringBuilder();
        others.forEach((program, n) -> {
            if (n > 0) {
                parts.append(", ").append(program.equals("cloud") ? "Nextcloud" : program).append(' ').append(Limits.human(n));
            }
        });
        return "Your storage for files on this server is full (" + Limits.human(limit)
            + (parts.isEmpty() ? "" : ": chats " + Limits.human(bytes) + parts) + ")";
    }

    private void answered(IQ iq, String id) {
        try {
            accounting.answer(iq.getTo().toBareJID(), key(iq.getTo(), iq), id);
        } catch (SQLException e) {
            Log.warn("Whose the upload {} is could not be written down: it counts for nobody", id, e);
        }
    }

    private static String key(JID who, IQ iq) {
        return who + "\n" + iq.getID();
    }

    private static PacketRejectedException refusal(PacketError.Condition condition, PacketError.Type type, String text) {
        PacketRejectedException refusal = new PacketRejectedException(text);
        refusal.setRejectionError(new PacketError(condition, type, text, "en"));
        return refusal;
    }

    private static long limit(String username) {
        try {
            Long own = Limits.own(Limits.UPLOADS, username);
            if (own != null) {
                return own;
            }
        } catch (SQLException e) {
            Log.warn("The limits of {} cannot be read, the default holds", username, e);
        }
        return Limits.option(Limits.UPLOADS, Settings.text("quota.uploads"));
    }

    /** The size asked for, read as the plugin reads it (an attribute, or an element of the older namespace); -1: none. */
    static long size(Element request) {
        String size = request.attributeValue("size");
        Element element = request.element("size");
        if (element != null && !element.getTextTrim().isEmpty()) {
            size = element.getTextTrim();
        }
        try {
            return size == null ? -1 : Long.parseLong(size.trim());
        } catch (NumberFormatException e) {
            return -1;
        }
    }

    /** The name of a slot's file: the last directory of its URL, as the plugin's own servlet takes it. */
    static String id(Element slot) {
        Element put = slot.element("put");
        if (put == null) {
            return null;
        }
        return id(put.attributeValue("url", put.getTextTrim()));
    }

    static String id(String url) {
        String[] parts = url.split("/");
        String id = parts.length < 2 ? "" : parts[parts.length - 2];
        return id.matches("[A-Za-z0-9_-]+") ? id : null;
    }
}
