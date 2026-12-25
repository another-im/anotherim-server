/*
 * Copyright (C) 2026 Paavel A.
 * SPDX-License-Identifier: MIT
 */
package im.another.openfire.server.register;

import im.another.openfire.server.Props;
import im.another.openfire.server.captcha.Challenges;
import im.another.openfire.server.common.HashcashTest;
import im.another.openfire.server.tombstones.Tombstones;
import org.dom4j.DocumentHelper;
import org.dom4j.Element;
import org.dom4j.QName;
import org.jivesoftware.openfire.Connection;
import org.jivesoftware.openfire.auth.AuthToken;
import org.jivesoftware.openfire.interceptor.PacketRejectedException;
import org.jivesoftware.openfire.session.LocalClientSession;
import org.jivesoftware.openfire.user.User;
import org.jivesoftware.openfire.user.UserAlreadyExistsException;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.mockito.ArgumentCaptor;
import org.xmpp.packet.IQ;
import org.xmpp.packet.JID;
import org.xmpp.packet.Packet;
import org.xmpp.packet.PacketError;
import org.xmpp.packet.StreamError;

import java.lang.ref.WeakReference;
import java.sql.SQLException;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Map;

import static org.junit.jupiter.api.Assertions.*;
import static org.mockito.ArgumentMatchers.*;
import static org.mockito.Mockito.*;

class RegisterHandlerTest {
    private final Accounts accounts = mock(Accounts.class);
    private final Invites invites = mock(Invites.class);
    private final Contacts contacts = mock(Contacts.class);
    private final Map<JID, LocalClientSession> sessions = new HashMap<>();
    private String page;
    private final RegisterHandler handler = new RegisterHandler(sessions::get, accounts, invites, contacts, new Challenges(),
        id -> page == null ? null : page + id);
    private Props props;

    @BeforeEach
    void setUp() {
        props = new Props().set("plugin.anotherim.register.pow", 2);
        when(accounts.mayRegister()).thenReturn(true);
        when(accounts.mayChangePassword()).thenReturn(true);
        when(accounts.domain()).thenReturn(new JID("example.com"));
    }

    @AfterEach
    void tearDown() {
        props.close();
    }

    private LocalClientSession stream(String address) throws Exception {
        LocalClientSession session = mock(LocalClientSession.class);
        Map<String, Object> data = new HashMap<>();
        when(session.setSessionData(anyString(), any())).thenAnswer(c -> data.put(c.getArgument(0), c.getArgument(1)));
        when(session.getSessionData(anyString())).thenAnswer(c -> data.get(c.<String>getArgument(0)));
        when(session.removeSessionData(anyString())).thenAnswer(c -> data.remove(c.<String>getArgument(0)));
        when(session.getHostAddress()).thenReturn(address);
        JID jid = new JID("example.com/" + sessions.size());
        when(session.getAddress()).thenReturn(jid);
        sessions.put(jid, session);
        return session;
    }

    private LocalClientSession login(String username, String mechanism) throws Exception {
        LocalClientSession session = stream("192.0.2.1");
        JID jid = new JID(username + "@example.com/r" + sessions.size());
        when(session.getAddress()).thenReturn(jid);
        when(session.isAuthenticated()).thenReturn(true);
        Connection connection = mock(Connection.class);
        when(session.getConnection()).thenReturn(connection);
        session.setSessionData("SaslMechanism", mechanism);
        session.setSessionData(RegisterHandler.CONNECTION, new WeakReference<>(connection));
        User user = mock(User.class);
        when(user.getUsername()).thenReturn(username);
        when(accounts.get(username)).thenReturn(user);
        sessions.put(jid, session);
        return session;
    }

    /** The stream's answer to CHILD, through the interceptor as IQRouter calls it. */
    private IQ ask(LocalClientSession session, String type, String child) throws Exception {
        IQ iq = new IQ(DocumentHelper.parseText("<iq id='a1' type='" + type + "'>" + child + "</iq>").getRootElement());
        iq.setFrom(session.getAddress());
        new PreLogin().interceptPacket(iq, session, true, false);
        assertEquals(RegisterHandler.NAMESPACE, iq.getChildElement().getNamespaceURI(), "IQRouter refuses others before a login");
        List<Packet> answers = new ArrayList<>();
        doAnswer(c -> answers.add(c.getArgument(0))).when(session).process(any(Packet.class));
        assertNull(handler.handleIQ(iq));
        return answers.isEmpty() ? null : (IQ) answers.get(0);
    }

    private static String plain(String username, String password) {
        return "<query xmlns='jabber:iq:register'><username>" + username + "</username><password>" + password + "</password></query>";
    }

    private static final String GET = "<query xmlns='jabber:iq:register'/>";

    private static Element form(IQ reply) {
        return reply.getChildElement().element(QName.get("x", "jabber:x:data"));
    }

    private static Element field(Element form, String var) {
        return form.elements("field").stream().filter(f -> var.equals(f.attributeValue("var"))).findFirst().orElseThrow();
    }

    /** The form asked, solved and sent as tests/xmpp-client.py's register does. */
    private IQ register(LocalClientSession session, String username) throws Exception {
        return submit(session, form(ask(session, "get", GET)), username, null);
    }

    private IQ submit(LocalClientSession session, Element form, String username, String solution) throws Exception {
        String prefix = field(form, "from").elementText("value");
        String label = field(form, "SHA-256").attributeValue("label");
        StringBuilder out = new StringBuilder("<query xmlns='jabber:iq:register'><x xmlns='jabber:x:data' type='submit'>");
        for (Element f : form.elements("field")) {
            String value = switch (f.attributeValue("var")) {
                case "username" -> username;
                case "password" -> "secret";
                case "SHA-256" -> solution != null ? solution : prefix + HashcashTest.solve(prefix, label);
                default -> f.elementText("value");
            };
            out.append("<field var='").append(f.attributeValue("var")).append("'><value>").append(value).append("</value></field>");
        }
        return ask(session, "set", out.append("</x></query>").toString());
    }

    private static void refused(IQ reply, PacketError.Condition condition, String text) {
        assertNotNull(reply);
        assertEquals(IQ.Type.error, reply.getType(), reply.toXML());
        assertEquals(condition, reply.getError().getCondition());
        if (text != null) {
            assertEquals(text, reply.getError().getText());
        }
        assertFalse(reply.toXML().contains("secret"), "no password goes back");
    }

    private static void done(IQ reply) {
        assertEquals(IQ.Type.result, reply.getType(), reply.toXML());
    }

    @Test
    void theFormIsEjabberds() throws Exception {
        IQ reply = ask(stream("192.0.2.1"), "get", GET);
        done(reply);
        assertNull(reply.getTo());
        assertNull(reply.getChildElement().element("username"), "a client that sees it sends no proof");
        Element form = form(reply);
        assertEquals(List.of("FORM_TYPE", "username", "password", "from", "challenge", "sid", "SHA-256"),
            form.elements("field").stream().map(f -> f.attributeValue("var")).toList());
        assertEquals("jabber:iq:register", field(form, "FORM_TYPE").elementText("value"));
        assertEquals("example.com", field(form, "from").elementText("value"));
        assertEquals("a1", field(form, "sid").elementText("value"));
        assertTrue(field(form, "SHA-256").attributeValue("label").matches("[0-9a-f]{2}"));
        assertEquals("text-single", field(form, "SHA-256").attributeValue("type"));
        assertNotNull(field(form, "SHA-256").element("required"));
        assertEquals("hidden", field(form, "challenge").attributeValue("type"));
    }

    @Test
    void annRegistersInBandBehindTheProofOfWork() throws Exception {
        done(register(stream("192.0.2.1"), "Ann"));
        verify(accounts).create("ann", "secret");
    }

    @Test
    void withoutTheProofOrWithAWrongUsedOrForeignOneRefused() throws Exception {
        LocalClientSession session = stream("192.0.2.1");
        ask(session, "get", GET);
        refused(ask(session, "set", plain("ann", "secret")), PacketError.Condition.not_allowed, null);
        Element form = form(ask(session, "get", GET));
        refused(submit(session, form, "ann", "example.com"
            + HashcashTest.wrong("example.com", field(form, "SHA-256").attributeValue("label"))), PacketError.Condition.not_allowed, "The CAPTCHA verification has failed");
        refused(submit(session, form, "ann", null), PacketError.Condition.not_allowed, "The CAPTCHA verification has failed");
        ask(session, "get", GET);
        refused(submit(session, form, "ann", null), PacketError.Condition.not_allowed, null); // the earlier form's
        refused(submit(stream("192.0.2.2"), form, "ann", null), PacketError.Condition.not_allowed, null);
        refused(ask(session, "set", "<query xmlns='jabber:iq:register'><x xmlns='jabber:x:data' type='submit'/></query>"),
            PacketError.Condition.bad_request, "Incorrect CAPTCHA submit");
        verify(accounts, never()).create(any(), any());
    }

    @Test
    void oneAccountPerAddressInTheTimeoutARefusedOneCountsNot() throws Exception {
        doThrow(new UserAlreadyExistsException()).when(accounts).create(eq("taken"), any());
        refused(register(stream("192.0.2.1"), "taken"), PacketError.Condition.conflict, "User already exists");
        done(register(stream("192.0.2.1"), "ann"));
        refused(register(stream("192.0.2.1"), "bob"), PacketError.Condition.resource_constraint,
            "Users are not allowed to register accounts so quickly");
        done(register(stream("192.0.2.2"), "bob"));
        props.set("plugin.anotherim.register.timeout", "infinity");
        done(register(stream("192.0.2.1"), "carol"));
    }

    @Test
    void aReservedNameIsNobodys() throws Exception {
        String policy = "Access denied by service policy";
        refused(register(stream("192.0.2.1"), "postmaster"), PacketError.Condition.forbidden, policy);
        refused(register(stream("192.0.2.1"), "Admin"), PacketError.Condition.forbidden, policy);
        refused(register(stream("192.0.2.1"), "tech.support"), PacketError.Condition.forbidden, policy);
        done(register(stream("192.0.2.1"), "admin2"));
        verify(accounts, never()).create(eq("postmaster"), any());
        // the operator's own list replaces the default one
        props.set("plugin.anotherim.register.reserved", " front.desk  root ");
        refused(register(stream("192.0.2.2"), "Front.Desk"), PacketError.Condition.forbidden, policy);
        done(register(stream("192.0.2.2"), "postmaster"));
    }

    @Test
    void aDeletedNameIsAConflictThatSaysWhyAndADatabaseThatCannotSayRefuses() throws Exception {
        when(accounts.tombstoned("ann")).thenReturn(true);
        refused(register(stream("192.0.2.1"), "ann"), PacketError.Condition.conflict, Tombstones.TEXT);
        when(accounts.tombstoned("bob")).thenThrow(new SQLException("a test's"));
        refused(register(stream("192.0.2.1"), "bob"), PacketError.Condition.internal_server_error, null);
        // the triggers' refusal, met first by another registration
        doThrow(new RuntimeException(new SQLException("a test's", "23505"))).when(accounts).create(eq("eve"), any());
        refused(register(stream("192.0.2.1"), "eve"), PacketError.Condition.conflict, null);
        verify(accounts, never()).create(eq("ann"), any());
        verify(accounts, never()).create(eq("bob"), any());
    }

    @Test
    void noAccountOfAGuestsNameNorAMalformedOne() throws Exception {
        String guest = "0b6f8a2e-6d0c-4f1e-9a55-2f6f2f0c7a11";
        assertTrue(Tombstones.guestShaped(guest));
        assertFalse(Tombstones.guestShaped("guest-carol"));
        assertFalse(Tombstones.guestShaped("123456789012345"));
        when(accounts.guestName(guest)).thenReturn(true);
        refused(register(stream("192.0.2.1"), guest), PacketError.Condition.forbidden, null);
        refused(register(stream("192.0.2.1"), "a b"), PacketError.Condition.jid_malformed, null);
        refused(register(stream("192.0.2.1"), "a@b"), PacketError.Condition.jid_malformed, null);
        refused(register(stream("192.0.2.1"), "x".repeat(65)), PacketError.Condition.jid_malformed, null);
        verify(accounts, never()).create(any(), any());
    }

    /** Issue #6: Gajim pings while its user solves the proof. */
    @Test
    void aPingIsAnsweredOnceTheFormIsOpen() throws Exception {
        LocalClientSession session = stream("192.0.2.1");
        String ping = "<ping xmlns='urn:xmpp:ping'/>";
        IQ early = new IQ(DocumentHelper.parseText("<iq id='p' type='get'>" + ping + "</iq>").getRootElement());
        new PreLogin().interceptPacket(early, session, true, false);
        assertEquals("urn:xmpp:ping", early.getChildElement().getNamespaceURI(), "left to IQRouter, which refuses it");
        ask(session, "get", GET);
        IQ pong = ask(session, "get", ping);
        done(pong);
        assertEquals("a1", pong.getID());
    }

    @Test
    void aStreamsTriesEnd() throws Exception {
        LocalClientSession session = stream("192.0.2.1");
        for (int i = 0; i < RegisterHandler.MAX_TRIES; i++) {
            assertNotNull(ask(session, "set", plain("ann", "secret")));
        }
        assertNull(ask(session, "set", plain("ann", "secret")));
        verify(session).close(any(StreamError.class));
    }

    @Test
    void aRequestForMoreThanItsAnswerIsRefused() {
        assertThrows(PacketRejectedException.class, () -> ask(stream("192.0.2.1"), "get",
            "<query xmlns='jabber:iq:register'><addresses xmlns='http://jabber.org/protocol/address'/></query>"));
    }

    private static final Invites.Invite INVITE =
        new Invites.Invite("h", Invites.Kind.CONTACT, "ann", null, Long.MAX_VALUE, null);

    private void invited(Invites.Invite invite, boolean stands) throws Exception {
        when(invites.forAccount("TOKEN")).thenReturn(invite);
        when(invites.byHash("h")).thenReturn(invite);
        when(invites.standsForProof(invite)).thenReturn(stands);
    }

    private static final String PREAUTH = "<preauth xmlns='urn:xmpp:pars:0' token='TOKEN'/>";

    @Test
    void anInvitationsTokenStandsForTheProof() throws Exception {
        invited(INVITE, true);
        when(invites.redeem(INVITE, "carol")).thenReturn(true);
        LocalClientSession session = stream("192.0.2.1");
        done(ask(session, "set", PREAUTH));
        Element query = ask(session, "get", GET).getChildElement();
        assertNotNull(query.element("username"));
        assertNotNull(query.element("password"));
        assertNull(query.element(QName.get("x", "jabber:x:data")));
        done(ask(session, "set", plain("carol", "secret")));
        verify(accounts).create("carol", "secret");
        verify(contacts).befriend("carol", "ann");
        // used: the stream is like any other now
        refused(ask(session, "set", plain("dave", "secret")), PacketError.Condition.not_allowed, null);
    }

    @Test
    void anInvalidTokenIsItemNotFound() throws Exception {
        refused(ask(stream("192.0.2.1"), "set", PREAUTH), PacketError.Condition.item_not_found,
            "The token provided is either invalid or expired.");
    }

    /** One solved proof brings no tree of accounts without one. */
    @Test
    void anInvitedInvitersTokenAsksTheProof() throws Exception {
        invited(INVITE, false);
        when(invites.redeem(INVITE, "carol")).thenReturn(true);
        LocalClientSession session = stream("192.0.2.1");
        done(ask(session, "set", PREAUTH));
        refused(ask(session, "set", plain("carol", "secret")), PacketError.Condition.not_allowed, null);
        done(register(session, "carol"));
        verify(invites).redeem(INVITE, "carol");
    }

    @Test
    void aTokenUsedMeanwhileMakesNothingAndAFailedAccountGivesItBack() throws Exception {
        invited(INVITE, true);
        LocalClientSession session = stream("192.0.2.1");
        done(ask(session, "set", PREAUTH));
        refused(ask(session, "set", plain("carol", "secret")), PacketError.Condition.not_allowed, null);
        verify(accounts, never()).create(any(), any());
        when(invites.redeem(INVITE, "taken")).thenReturn(true);
        doThrow(new UserAlreadyExistsException()).when(accounts).create(eq("taken"), any());
        refused(ask(session, "set", plain("taken", "secret")), PacketError.Condition.conflict, null);
        verify(invites).unredeem(INVITE, "taken");
    }

    @Test
    void anotherInvitationsNameIsKept() throws Exception {
        when(invites.reserved("carol", null)).thenReturn(true);
        refused(register(stream("192.0.2.1"), "carol"), PacketError.Condition.not_allowed, null);
    }

    @Test
    void aPasswordSessionChangesItsPasswordATokensMayNot() throws Exception {
        done(ask(login("ann", "SCRAM-SHA-256"), "set", plain("ann", "secret")));
        verify(accounts).setPassword(any(), eq("secret"));
        refused(ask(login("ann", "HT-SHA-256-NONE"), "set", plain("ann", "secret")), PacketError.Condition.not_allowed, null);
        verify(accounts, times(1)).setPassword(any(), any());
    }

    /** A resumed stream may have been opened with a token, and shows the first login's mechanism. */
    @Test
    void aResumedStreamOfAnAccountWithTokensMayNotEither() throws Exception {
        LocalClientSession session = login("ann", "SCRAM-SHA-256");
        Connection resumed = mock(Connection.class);
        when(session.getConnection()).thenReturn(resumed);
        done(ask(session, "set", plain("ann", "secret")));
        when(accounts.hasTokens("ann")).thenReturn(true);
        refused(ask(session, "set", plain("ann", "secret")), PacketError.Condition.not_allowed, null);
    }

    @Test
    void anAccountMakesNoOtherAnAdministratorDoes() throws Exception {
        refused(ask(login("ann", "SCRAM-SHA-256"), "set", plain("bob", "secret")), PacketError.Condition.not_allowed, null);
        verify(accounts, never()).create(any(), any());
        when(accounts.isAdmin("admin")).thenReturn(true);
        done(ask(login("admin", "SCRAM-SHA-256"), "set", plain("bob", "secret")));
        verify(accounts).create("bob", "secret");
    }

    @Test
    void aGuestMayNothing() throws Exception {
        LocalClientSession guest = login("0b6f8a2e-6d0c-4f1e-9a55-2f6f2f0c7a11", "ANONYMOUS");
        when(guest.isAnonymousUser()).thenReturn(true);
        refused(ask(guest, "set", plain("0b6f8a2e-6d0c-4f1e-9a55-2f6f2f0c7a11", "secret")), PacketError.Condition.not_allowed, null);
        // logged in, not bound yet
        LocalClientSession early = stream("192.0.2.1");
        when(early.getAuthToken()).thenReturn(AuthToken.generateAnonymousToken());
        refused(ask(early, "get", GET), PacketError.Condition.not_allowed, null);
    }

    @Test
    void aRemovalIsAloneInItsRequest() throws Exception {
        refused(ask(login("ann", "SCRAM-SHA-256"), "set",
            "<query xmlns='jabber:iq:register'><remove/><password>secret</password></query>"), PacketError.Condition.bad_request, null);
        refused(ask(login("ann", "SCRAM-SHA-256"), "set",
            "<query xmlns='jabber:iq:register'><remove/><username>bob</username></query>"), PacketError.Condition.bad_request, null);
        verify(accounts, never()).delete(any());
        done(ask(login("ann", "SCRAM-SHA-256"), "set", "<query xmlns='jabber:iq:register'><remove/></query>"));
        ArgumentCaptor<User> user = ArgumentCaptor.forClass(User.class);
        verify(accounts).delete(user.capture());
        assertEquals("ann", user.getValue().getUsername());
        refused(ask(stream("192.0.2.1"), "set", "<query xmlns='jabber:iq:register'><remove/></query>"),
            PacketError.Condition.not_authorized, null);
    }

    @Test
    void anotherServersUserIsRefused() {
        IQ iq = new IQ(IQ.Type.get);
        iq.setFrom("eve@example.org/x");
        iq.setChildElement("query", "jabber:iq:register");
        assertEquals(PacketError.Condition.not_allowed, handler.handleIQ(iq).getError().getCondition());
    }

    @Test
    void theInvitationsRule() {
        long now = 1000;
        Invites.Invite live = new Invites.Invite("h", Invites.Kind.ACCOUNT, "ann", null, 1001, null);
        assertTrue(Invites.mayRegister(live, now, false, true, 9, 10));
        assertFalse(Invites.mayRegister(live, now, false, true, 10, 10));
        assertFalse(Invites.mayRegister(live, now, false, false, 0, 10));
        assertTrue(Invites.mayRegister(live, now, true, true, 99, 10));
        assertFalse(Invites.mayRegister(live, 1001, true, true, 0, 10), "expired");
        assertFalse(Invites.mayRegister(new Invites.Invite("h", Invites.Kind.ACCOUNT, "ann", null, 1001, "bob"), now, true, true, 0, 10));
        assertFalse(live.contact());
        assertTrue(INVITE.contact());
        assertFalse(new Invites.Invite("h", Invites.Kind.ACCOUNT_AND_CONTACT, null, null, 1, null).contact(), "the server's");
    }

    @Test
    void theInvitationsUris() {
        assertEquals("xmpp:ann@example.com?roster;preauth=T;ibr=y",
            Invites.uri(Invites.Kind.CONTACT, "T", "example.com", "ann", null, true));
        assertEquals("xmpp:ann@example.com?roster;preauth=T",
            Invites.uri(Invites.Kind.CONTACT, "T", "example.com", "ann", null, false));
        assertEquals("xmpp:example.com?register;preauth=T",
            Invites.uri(Invites.Kind.ACCOUNT, "T", "example.com", "ann", null, true));
        assertEquals("xmpp:a%3Fb@example.com?register;preauth=T",
            Invites.uri(Invites.Kind.ACCOUNT_AND_CONTACT, "T", "example.com", "ann", "a?b", true));
        assertEquals(64, Invites.hash("T").length());
    }

    @Test
    void theFormNamesTheWebPageFirst() throws Exception {
        LocalClientSession session = stream("192.0.2.1");
        assertEquals(1, form(ask(session, "get", GET)).elements("instructions").size());
        page = "https://example.com:5443/captcha/";
        Element form = form(ask(session, "get", GET));
        assertEquals("If your client cannot solve the proof of work, open " + page + field(form, "challenge").elementText("value")
            + " and enter the answer it shows.", form.elementText("instructions"));
        assertEquals("Choose a username and password to register with this server", form.elements("instructions").get(1).getText());
    }
}
