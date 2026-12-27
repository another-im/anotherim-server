/*
 * Copyright (c) 2026 Another Foundation MTÜ
 * SPDX-License-Identifier: MPL-2.0
 */
package im.another.openfire.server.register;

import im.another.openfire.server.captcha.Asker;
import im.another.openfire.server.captcha.Challenges;
import im.another.openfire.server.captcha.Form;
import im.another.openfire.server.common.Addresses;
import im.another.openfire.server.common.Hashcash;
import im.another.openfire.server.common.RateLimit;
import im.another.openfire.server.common.Riddle;
import im.another.openfire.server.common.Settings;
import im.another.openfire.server.tombstones.Tombstones;
import org.dom4j.Element;
import org.dom4j.QName;
import org.jivesoftware.openfire.IQHandlerInfo;
import org.jivesoftware.openfire.sasl.MechanismName;
import org.jivesoftware.openfire.handler.IQHandler;
import org.jivesoftware.openfire.session.ClientSession;
import org.jivesoftware.openfire.session.LocalClientSession;
import org.jivesoftware.openfire.user.User;
import org.jivesoftware.openfire.user.UserAlreadyExistsException;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.xmpp.forms.DataForm;
import org.xmpp.forms.FormField;
import org.xmpp.packet.IQ;
import org.xmpp.packet.JID;
import org.xmpp.packet.PacketError;
import org.xmpp.packet.StreamError;

import java.lang.ref.WeakReference;
import java.sql.SQLException;
import java.util.function.Function;
import java.util.function.UnaryOperator;

/**
 * In-band registration (XEP-0077) in place of Openfire's own handler, which IQRouter falls back to when this one is
 * removed. Before a login, for who has a way in (Ways): name and password, or the form with ejabberd's proof of work (captcha_pow: XEP-0158's SHA-256 field), one
 * account per address in plugin.anotherim.register.timeout seconds, but for who uses an administrator's invitation up, an
 * invitation's token (XEP-0445) instead of the proof,
 * the conflict for a deleted account's name, a ping answered once the form is open. After it: one's own password
 * and account; accounts for others only an administrator's.
 *
 * Errors never carry the request back: it held a password.
 */
class RegisterHandler extends IQHandler {
    static final String NAMESPACE = "jabber:iq:register";
    /** Session data of a stream before its login. */
    static final String FORM_OPEN = "anotherim.register.form";
    private static final String CHALLENGE = "anotherim.register.challenge";
    private static final String INVITE = "anotherim.register.invite";
    private static final String TRIES = "anotherim.register.tries";
    /** Session data after it: the connection it logged in on (a WeakReference). */
    static final String CONNECTION = "anotherim.register.connection";

    /** Registrations and tokens one stream may try; the stream ends at the next. */
    static final int MAX_TRIES = 10;
    private static final int MAX_USERNAME = 64;
    private static final int MAX_PASSWORD = 1024;
    private static final String INSTRUCTIONS = "Choose a username and password to register with this server";
    private static final Logger Log = LoggerFactory.getLogger(RegisterHandler.class);

    private final IQHandlerInfo info = new IQHandlerInfo("query", NAMESPACE);
    private final Function<JID, ClientSession> sessions;
    private final Accounts accounts;
    private final Invites invites;
    private final Contacts contacts;
    private final Challenges challenges;
    private final Asker asker;
    private final UnaryOperator<String> page;
    private final RateLimit rate = new RateLimit(20_000);

    /** A request refused with an error. */
    private static final class Refused extends Exception {
        final PacketError.Condition condition;

        Refused(PacketError.Condition condition, String text) {
            super(text, null, false, false);
            this.condition = condition;
        }
    }

    RegisterHandler(Function<JID, ClientSession> sessions, Accounts accounts, Invites invites, Contacts contacts,
            Challenges challenges, Asker asker, UnaryOperator<String> page) {
        super("Registration with proof of work and invitations");
        this.sessions = sessions;
        this.accounts = accounts;
        this.invites = invites;
        this.contacts = contacts;
        this.challenges = challenges;
        this.asker = asker;
        this.page = page;
    }

    static long timeoutMs() {
        return 1000L * Settings.number("register.timeout", 600, "infinity", 0);
    }

    @Override
    public IQHandlerInfo getInfo() {
        return info;
    }

    /** Only this server's own streams may ask, and get their answer on the stream: before a login it has no route. */
    @Override
    public IQ handleIQ(IQ packet) {
        if (packet.isResponse()) {
            return null;
        }
        ClientSession session = sessions.apply(packet.getFrom());
        if (!(session instanceof LocalClientSession local)) {
            return error(packet, PacketError.Condition.not_allowed, "Only this server's own users may ask this");
        }
        IQ reply;
        try {
            reply = local.isAuthenticated() ? loggedIn(packet, local) : beforeLogin(packet, local);
        } catch (Refused e) {
            reply = error(packet, e.condition, e.getMessage());
        } catch (Exception e) {
            Log.error("A registration request failed", e);
            reply = error(packet, PacketError.Condition.internal_server_error, null);
        }
        if (reply != null) {
            if (!local.isAuthenticated()) {
                reply.setTo((JID) null); // it has no address yet
            }
            local.process(reply);
        }
        return null;
    }

    // Before the login

    private IQ beforeLogin(IQ packet, LocalClientSession session) throws Exception {
        if (session.getAuthToken() != null) { // logged in, no resource bound yet
            throw new Refused(PacketError.Condition.not_allowed, null);
        }
        Element query = packet.getChildElement();
        boolean set = packet.getType() == IQ.Type.set;
        switch (query.getName()) {
            case "ping": // XEP-0199, see PreLogin
                if (set || session.getSessionData(FORM_OPEN) == null) {
                    throw new Refused(PacketError.Condition.not_authorized, null);
                }
                return IQ.createResultIQ(packet);
            case "preauth": // XEP-0445, see PreLogin
                if (!set) {
                    throw new Refused(PacketError.Condition.bad_request, null);
                }
                if (!accounts.ways().invite()) {
                    throw new Refused(PacketError.Condition.not_allowed, "Invitations make no accounts on this server");
                }
                if (!countTry(session)) {
                    return null;
                }
                Invites.Invite invite = invites.forAccount(query.attributeValue("token"));
                if (invite == null) {
                    throw new Refused(PacketError.Condition.item_not_found, "The token provided is either invalid or expired.");
                }
                session.setSessionData(INVITE, invite);
                return IQ.createResultIQ(packet);
            default:
                if (!set) {
                    return form(packet, session);
                }
                return countTry(session) ? register(packet, session) : null;
        }
    }

    private static boolean countTry(LocalClientSession session) {
        int tries = session.getSessionData(TRIES) instanceof Integer n ? n + 1 : 1;
        session.setSessionData(TRIES, tries);
        if (tries > MAX_TRIES) {
            session.markNonResumable();
            session.close(new StreamError(StreamError.Condition.policy_violation, "Too many registration attempts"));
            return false;
        }
        return true;
    }

    /** The stream's invitation, if it can still make an account. */
    private Invites.Invite invite(LocalClientSession session) throws SQLException {
        return session.getSessionData(INVITE) instanceof Invites.Invite i ? invites.byHash(i.hash()) : null;
    }

    /**
     * Whether the proof of work is asked of SESSION, with INVITE or null; refused when it has no way in. Who has one way is
     * not asked for another, but the invitations of who was invited himself ask for the proof too where there is one.
     */
    private boolean proofNeeded(LocalClientSession session, Invites.Invite invite) throws SQLException, Refused {
        Ways ways = accounts.ways();
        if (ways.open() || ways.fromLan(session)
                || ways.invite() && invite != null && (!ways.captcha() || invites.standsForProof(invite))) {
            return false;
        }
        if (!ways.captcha()) {
            throw new Refused(PacketError.Condition.not_allowed, ways.refusal());
        }
        return true;
    }

    private IQ form(IQ packet, LocalClientSession session) throws SQLException, Refused {
        Invites.Invite invite = invite(session);
        boolean proof = proofNeeded(session, invite);
        session.setSessionData(FORM_OPEN, Boolean.TRUE);
        IQ reply = IQ.createResultIQ(packet);
        Element query = reply.setChildElement("query", NAMESPACE);
        if (!proof) {
            query.addElement("instructions").setText(INSTRUCTIONS);
            query.addElement("username").setText(invite == null || invite.accountName() == null ? "" : invite.accountName());
            query.addElement("password");
            return reply;
        }
        String address = Addresses.of(session);
        Riddle challenge;
        try {
            challenge = asker.ask(address, accounts.domain().getDomain());
        } catch (Asker.NoPicture e) {
            throw new Refused(e.tooMany ? PacketError.Condition.resource_constraint : PacketError.Condition.internal_server_error, e.getMessage());
        }
        session.setSessionData(CHALLENGE, challenges.registration(address, challenge));
        query.add(challengeForm(challenge, packet.getID(), page.apply(challenge.id())));
        Form.picture(query, challenge);
        query.addElement("instructions").setText("You need a client that supports x:data and CAPTCHA to register");
        return reply;
    }

    /** ejabberd's registration form with its CAPTCHA; URL: the challenge's web page, first, since Dino shows one line alone. */
    static Element challengeForm(Riddle challenge, String stanzaId, String url) {
        DataForm form = new DataForm(DataForm.Type.form);
        Form.instruction(form, challenge, url);
        form.addInstruction(INSTRUCTIONS);
        Form.field(form, "FORM_TYPE", FormField.Type.hidden, null, NAMESPACE);
        Form.field(form, "username", FormField.Type.text_single, "User", null).setRequired(true);
        Form.field(form, "password", FormField.Type.text_private, "Password", null).setRequired(true);
        Form.challenge(form, challenge, stanzaId, url);
        return form.getElement();
    }

    private IQ register(IQ packet, LocalClientSession session) throws Exception {
        Element query = packet.getChildElement();
        if (query.element("remove") != null) {
            throw new Refused(PacketError.Condition.not_authorized, null);
        }
        Invites.Invite invite = invite(session);
        if (proofNeeded(session, invite)) {
            checkProof(query, session);
        }
        String username = username(value(query, "username"));
        String password = password(value(query, "password"));
        if (accounts.guestName(username) || ReservedNames.contains(username)) {
            throw new Refused(PacketError.Condition.forbidden, "Access denied by service policy");
        }
        String address = Addresses.of(session);
        long timeout = accounts.ways().open() ? 0 : timeoutMs();
        // an administrator's invitation spares the wait (nothing is made unless its token is used up); the next without one waits
        boolean exempt = invite != null && invites.byAdmin(invite);
        if (!exempt && !rate.acquire(address, 1, timeout, Hashcash.now())) {
            throw new Refused(PacketError.Condition.resource_constraint, "Users are not allowed to register accounts so quickly");
        }
        boolean made = false;
        try {
            create(username, password, invite);
            made = true;
        } finally {
            if (!made && !exempt) {
                rate.release(address);
            }
        }
        if (exempt) {
            rate.note(address, timeout, Hashcash.now());
        }
        session.removeSessionData(INVITE);
        Log.info("The account {} was registered from {}{}", username, address, invite == null ? "" : " by an invitation");
        if (invite != null && invite.contact()) {
            contacts.befriend(username, invite.inviter());
        }
        return IQ.createResultIQ(packet);
    }

    /** The challenge the form names, given on this stream or another; used up by any answer. */
    private void checkProof(Element query, LocalClientSession session) throws Refused {
        if (query.element(QName.get("x", "jabber:x:data")) == null) {
            throw new Refused(PacketError.Condition.not_allowed, "You need a client that supports x:data and CAPTCHA to register");
        }
        String id = value(query, "challenge");
        String solution = Form.answer(name -> value(query, name));
        if (id == null || solution == null) {
            throw new Refused(PacketError.Condition.bad_request, "Incorrect CAPTCHA submit");
        }
        if (!challenges.registered(session.getSessionData(CHALLENGE), id, solution, Hashcash.now())) {
            throw new Refused(PacketError.Condition.not_allowed, "The CAPTCHA verification has failed");
        }
    }

    private void create(String username, String password, Invites.Invite invite) throws Exception {
        if (accounts.tombstoned(username)) {
            throw new Refused(PacketError.Condition.conflict, Tombstones.TEXT);
        }
        if (accounts.exists(username)) {
            throw new Refused(PacketError.Condition.conflict, "User already exists");
        }
        if (invites.reserved(username, invite == null ? null : invite.hash())) {
            throw new Refused(PacketError.Condition.not_allowed, "Not allowed");
        }
        if (invite != null && !invites.redeem(invite, username)) {
            throw new Refused(PacketError.Condition.not_allowed, "The token provided is either invalid or expired.");
        }
        boolean made = false;
        try {
            accounts.create(username, password);
            made = true;
        } catch (UserAlreadyExistsException e) {
            throw new Refused(PacketError.Condition.conflict, "User already exists");
        } catch (RuntimeException e) {
            // two registrations of a name at once, or a name taken by the triggers' rule meanwhile
            if (e.getCause() instanceof SQLException sql && "23505".equals(sql.getSQLState())) {
                throw new Refused(PacketError.Condition.conflict, "User already exists");
            }
            throw e;
        } finally {
            if (!made && invite != null) {
                invites.unredeem(invite, username);
            }
        }
    }

    // After the login

    private IQ loggedIn(IQ packet, LocalClientSession session) throws Exception {
        Element query = packet.getChildElement();
        if (session.isAnonymousUser() || !"query".equals(query.getName())) {
            throw new Refused(PacketError.Condition.not_allowed, null);
        }
        User user = accounts.get(session.getAddress().getNode());
        if (packet.getType() == IQ.Type.get) {
            IQ reply = IQ.createResultIQ(packet);
            Element answer = reply.setChildElement("query", NAMESPACE);
            answer.addElement("registered");
            answer.addElement("username").setText(user.getUsername());
            answer.addElement("password");
            return reply;
        }
        if (query.element("remove") != null) {
            return remove(packet, query, user);
        }
        String username = username(value(query, "username"));
        String password = password(value(query, "password"));
        if (!username.equals(user.getUsername())) {
            return createByAdmin(packet, user, username, password);
        }
        if (!accounts.mayChangePassword()) {
            throw new Refused(PacketError.Condition.forbidden, "Access denied by service policy");
        }
        if (byToken(session, user.getUsername())) {
            throw new Refused(PacketError.Condition.not_allowed, "Account must be authenticated with current password");
        }
        accounts.setPassword(user, password, session);
        Log.info("The password of {} was changed", user.getUsername());
        return IQ.createResultIQ(packet);
    }

    /** XEP-0077 3.2: a removal is alone in its request (or names the account it is); anything else is no removal. */
    private IQ remove(IQ packet, Element query, User user) throws Refused {
        for (Element child : query.elements()) {
            boolean own = "username".equals(child.getName()) && user.getUsername().equalsIgnoreCase(child.getTextTrim());
            if (!own && !"remove".equals(child.getName())) {
                throw new Refused(PacketError.Condition.bad_request, null);
            }
        }
        accounts.delete(user);
        Log.info("The account {} was removed by its owner", user.getUsername());
        return IQ.createResultIQ(packet);
    }

    private IQ createByAdmin(IQ packet, User admin, String username, String password) throws Exception {
        if (!accounts.isAdmin(admin.getUsername())) {
            throw new Refused(PacketError.Condition.not_allowed, null);
        }
        if (accounts.guestName(username)) {
            throw new Refused(PacketError.Condition.forbidden, "Access denied by service policy");
        }
        create(username, password, null);
        Log.info("The account {} was registered by the administrator {}", username, admin.getUsername());
        return IQ.createResultIQ(packet);
    }

    /**
     * Whether this stream was opened with a FAST token, which is not enough to take the account. A stream resumed
     * (XEP-0198) on another connection keeps the first login's mechanism and does not tell its own: it counts as a
     * token's when the account has tokens at all.
     */
    private boolean byToken(LocalClientSession session, String username) throws SQLException {
        if (session.getSessionData("SaslMechanism") instanceof String mechanism && MechanismName.isFast(mechanism)) {
            return true;
        }
        boolean sameConnection = session.getSessionData(CONNECTION) instanceof WeakReference<?> first
            && first.get() != null && first.get() == session.getConnection();
        return !sameConnection && accounts.hasTokens(username);
    }

    // The request's values

    /** A value of the data form when there is one, of the plain element otherwise. */
    static String value(Element query, String name) {
        Element form = query.element(QName.get("x", "jabber:x:data"));
        if (form == null) {
            return query.elementText(name);
        }
        for (Element field : form.elements("field")) {
            if (name.equals(field.attributeValue("var"))) {
                return field.elementText("value");
            }
        }
        return null;
    }

    private static String username(String username) throws Refused {
        if (username == null || username.isBlank()) {
            throw new Refused(PacketError.Condition.bad_request, null);
        }
        try {
            String node = JID.nodeprep(username.trim());
            if (node != null && !node.isEmpty() && node.length() <= MAX_USERNAME) {
                return node;
            }
        } catch (IllegalArgumentException e) {
            // refused below
        }
        throw new Refused(PacketError.Condition.jid_malformed, "Malformed username");
    }

    private static String password(String password) throws Refused {
        if (password == null) {
            throw new Refused(PacketError.Condition.bad_request, null);
        }
        if (password.isBlank() || password.length() > MAX_PASSWORD) {
            throw new Refused(PacketError.Condition.not_acceptable, "The password contains unacceptable characters");
        }
        return password;
    }

    static IQ error(IQ packet, PacketError.Condition condition, String text) {
        IQ reply = IQ.createResultIQ(packet);
        reply.setError(text == null ? new PacketError(condition)
            : new PacketError(condition, condition.getDefaultType(), text, "en"));
        return reply;
    }
}
