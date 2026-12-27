/*
 * Copyright (c) 2026 Another Foundation MTÜ
 * SPDX-License-Identifier: MPL-2.0
 */
package im.another.openfire.server.register;

import im.another.openfire.server.Props;
import im.another.openfire.server.captcha.Asker;
import im.another.openfire.server.captcha.Challenges;
import im.another.openfire.server.captcha.PictureTest;
import im.another.openfire.server.common.Hashcash;
import im.another.openfire.server.common.HashcashTest;
import im.another.openfire.server.tombstones.Tombstones;
import org.dom4j.DocumentHelper;
import org.dom4j.Element;
import org.dom4j.QName;
import org.jivesoftware.openfire.Connection;
import org.jivesoftware.openfire.auth.AuthToken;
import org.jivesoftware.openfire.interceptor.PacketRejectedException;
import org.jivesoftware.openfire.nio.NettyConnection;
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
    private final RegisterHandler handler = new RegisterHandler(sessions::get, accounts, invites, contacts, new Challenges(), new Asker(Hashcash::now),
        id -> page == null ? null : page + id);
    private Props props;

    @BeforeEach
    void setUp() {
        props = new Props().set("plugin.anotherim.register.pow", 2);
        when(accounts.ways()).thenAnswer(c -> Ways.now(true));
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
    void withoutTheProofOrWithAWrongOrUsedOneRefused() throws Exception {
        LocalClientSession session = stream("192.0.2.1");
        ask(session, "get", GET);
        refused(ask(session, "set", plain("ann", "secret")), PacketError.Condition.not_allowed, null);
        Element form = form(ask(session, "get", GET));
        refused(submit(session, form, "ann", "example.com"
            + HashcashTest.wrong("example.com", field(form, "SHA-256").attributeValue("label"))), PacketError.Condition.not_allowed, "The CAPTCHA verification has failed");
        refused(submit(session, form, "ann", null), PacketError.Condition.not_allowed, "The CAPTCHA verification has failed");
        ask(session, "get", GET);
        refused(submit(session, form, "ann", null), PacketError.Condition.not_allowed, null); // the earlier form's, used
        refused(submit(stream("192.0.2.2"), form, "ann", null), PacketError.Condition.not_allowed, null);
        refused(ask(session, "set", "<query xmlns='jabber:iq:register'><x xmlns='jabber:x:data' type='submit'/></query>"),
            PacketError.Condition.bad_request, "Incorrect CAPTCHA submit");
        verify(accounts, never()).create(any(), any());
    }

    /** Dino asks for the form on one stream, closes it, and sends it on the next; its address may be another by then. */
    @Test
    void theFormOfAnotherStreamIsGoodOnce() throws Exception {
        LocalClientSession first = stream("192.0.2.1");
        Element form = form(ask(first, "get", GET));
        done(submit(stream("192.0.2.2"), form, "ann", null));
        refused(submit(stream("192.0.2.3"), form, "bob", null), PacketError.Condition.not_allowed, "The CAPTCHA verification has failed");
        refused(submit(first, form, "bob", null), PacketError.Condition.not_allowed, "The CAPTCHA verification has failed");
        verify(accounts, never()).create(eq("bob"), any());
    }

    @Test
    void aWrongAnswerFromAnotherStreamUsesItUpToo() throws Exception {
        LocalClientSession first = stream("192.0.2.1");
        Element form = form(ask(first, "get", GET));
        refused(submit(stream("192.0.2.2"), form, "ann", "nonsense"), PacketError.Condition.not_allowed, null);
        refused(submit(first, form, "ann", null), PacketError.Condition.not_allowed, null);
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

    private static String typed(Element form, String username, String text) {
        return "<query xmlns='jabber:iq:register'><x xmlns='jabber:x:data' type='submit'>"
            + "<field var='username'><value>" + username + "</value></field><field var='password'><value>secret</value></field>"
            + "<field var='challenge'><value>" + pictureField(form, "challenge").elementText("value") + "</value></field>"
            + "<field var='ocr'><value>" + text + "</value></field></x></query>";
    }

    private static Element pictureField(Element form, String var) {
        return form.elements("field").stream().filter(f -> var.equals(f.attributeValue("var"))).findFirst().orElseThrow();
    }

    @Test
    void aPictureInPlaceOfTheProof() throws Exception {
        page = "https://example.com:5443/captcha/";
        props.set("plugin.anotherim.captcha.image", true).set("plugin.anotherim.captcha.image.program", PictureTest.program(PictureTest.DRAWS))
            .set("plugin.anotherim.captcha.image.rate", 3).set("plugin.anotherim.register.timeout", 0);
        LocalClientSession session = stream("192.0.2.1");
        Element query = ask(session, "get", GET).getChildElement();
        Element form = query.element(QName.get("x", "jabber:x:data"));
        String id = pictureField(form, "challenge").elementText("value");
        assertEquals(page + id + "/image", pictureField(form, "captcha-fallback-url").elementText("value"));
        Element data = query.element(QName.get("data", "urn:xmpp:bob"));
        assertEquals("cid:" + data.attributeValue("cid"),
            pictureField(form, "ocr").element(QName.get("media", "urn:xmpp:media-element")).elementText("uri"));
        assertFalse(query.asXML().contains("ACEF37"));
        // Dino answers on another stream; once
        done(ask(stream("192.0.2.1"), "set", typed(form, "ann", " acef37")));
        verify(accounts).create("ann", "secret");
        refused(ask(session, "set", typed(form, "bob", "ACEF37")), PacketError.Condition.not_allowed, "The CAPTCHA verification has failed");
        Element second = ask(session, "get", GET).getChildElement().element(QName.get("x", "jabber:x:data"));
        refused(ask(session, "set", typed(second, "bob", "ACEF39")), PacketError.Condition.not_allowed, "The CAPTCHA verification has failed");
        refused(ask(session, "set", typed(second, "bob", "ACEF37")), PacketError.Condition.not_allowed, "The CAPTCHA verification has failed");
        ask(session, "get", GET);
        refused(ask(session, "get", GET), PacketError.Condition.resource_constraint, "Too many CAPTCHA requests");
        assertNotNull(ask(stream("192.0.2.2"), "get", GET).getChildElement().element(QName.get("x", "jabber:x:data")));
        props.set("plugin.anotherim.captcha.image.program", "/nowhere/captcha-image");
        refused(ask(stream("192.0.2.3"), "get", GET), PacketError.Condition.internal_server_error, "Unable to generate a CAPTCHA");
    }

    /** An account by invitation from ADDRESS; the token is good for USERNAME. */
    private IQ byInvitation(String address, String username) throws Exception {
        when(invites.redeem(INVITE, username)).thenReturn(true);
        LocalClientSession session = stream(address);
        done(ask(session, "set", PREAUTH));
        return ask(session, "set", plain(username, "secret"));
    }

    @Test
    void whoUsesAnAdministratorsInvitationUpDoesNotWaitTheNextWithoutOneDoes() throws Exception {
        invited(INVITE, true);
        when(invites.byAdmin(INVITE)).thenReturn(true);
        String wait = "Users are not allowed to register accounts so quickly";
        done(byInvitation("192.0.2.1", "carol"));
        done(byInvitation("192.0.2.1", "dave"));
        refused(register(stream("192.0.2.1"), "eve"), PacketError.Condition.resource_constraint, wait);
        // after one without an invitation too
        done(register(stream("192.0.2.2"), "eve"));
        done(byInvitation("192.0.2.2", "fay"));
        // one who fails frees nobody else
        doThrow(new UserAlreadyExistsException()).when(accounts).create(eq("taken"), any());
        refused(byInvitation("192.0.2.2", "taken"), PacketError.Condition.conflict, null);
        refused(register(stream("192.0.2.2"), "gus"), PacketError.Condition.resource_constraint, wait);
    }

    @Test
    void anAccountsInvitationWaitsLikeNone() throws Exception {
        invited(INVITE, true);
        done(byInvitation("192.0.2.1", "carol"));
        refused(byInvitation("192.0.2.1", "dave"), PacketError.Condition.resource_constraint, null);
        verify(invites, never()).redeem(INVITE, "dave");
        // the same invitation, its inviter an administrator by now; and one no more
        when(invites.byAdmin(INVITE)).thenReturn(true);
        done(byInvitation("192.0.2.1", "dave"));
        when(invites.byAdmin(INVITE)).thenReturn(false);
        refused(byInvitation("192.0.2.1", "eve"), PacketError.Condition.resource_constraint, null);
    }

    @Test
    void aTokenUsedMeanwhileSparesNobodyTheWait() throws Exception {
        invited(INVITE, true);
        when(invites.byAdmin(INVITE)).thenReturn(true);
        done(register(stream("192.0.2.1"), "ann"));
        LocalClientSession session = stream("192.0.2.1");
        done(ask(session, "set", PREAUTH));
        when(invites.byHash("h")).thenReturn(null);
        refused(register(session, "bob"), PacketError.Condition.resource_constraint, null);
        verify(accounts, never()).create(eq("bob"), any());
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
        verify(accounts).setPassword(any(), eq("secret"), argThat(by -> "ann".equals(by.getAddress().getNode())));
        refused(ask(login("ann", "HT-SHA-256-NONE"), "set", plain("ann", "secret")), PacketError.Condition.not_allowed, null);
        verify(accounts, times(1)).setPassword(any(), any(), any());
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

    // REGISTRATION and its ways

    private static final String INVITED = "Registration on this server is by invitation only";
    private static final String CLOSED = "Registration is closed on this server";
    private static final String OR_LAN = "Registration on this server is by invitation, or from its own network";

    private void by(String words) {
        props.set("plugin.anotherim.register.by", words);
    }

    private LocalClientSession lan(String address) throws Exception {
        LocalClientSession session = stream(address);
        when(session.getConnection()).thenReturn(mock(NettyConnection.class));
        return session;
    }

    /** `plain`, `proof`, or what the refusal says. */
    private String asked(LocalClientSession session) throws Exception {
        IQ reply = ask(session, "get", GET);
        if (reply.getType() == IQ.Type.error) {
            assertEquals(PacketError.Condition.not_allowed, reply.getError().getCondition());
            return reply.getError().getText();
        }
        return form(reply) == null ? "plain" : "proof";
    }

    @Test
    void byInvitationOnlyNobodyElseGetsAForm() throws Exception {
        by("invite");
        LocalClientSession session = stream("192.0.2.1");
        assertEquals(INVITED, asked(session));
        refused(ask(session, "set", plain("ann", "secret")), PacketError.Condition.not_allowed, INVITED);
        invited(INVITE, false); // of an invited inviter: there is no proof to ask
        when(invites.redeem(INVITE, "ann")).thenReturn(true);
        done(ask(session, "set", PREAUTH));
        assertEquals("plain", asked(session));
        done(ask(session, "set", plain("ann", "secret")));
        verify(accounts).create("ann", "secret");
    }

    @Test
    void byTheProofAloneAnInvitationSparesNothing() throws Exception {
        by("captcha");
        LocalClientSession session = stream("192.0.2.1");
        invited(INVITE, true);
        refused(ask(session, "set", PREAUTH), PacketError.Condition.not_allowed, "Invitations make no accounts on this server");
        assertEquals("proof", asked(session));
        props.set("plugin.anotherim.register.pow", 0);
        assertEquals("Registration is closed on this server", asked(session), "no proof is no way in");
    }

    @Test
    void closedIsClosed() throws Exception {
        by("closed");
        LocalClientSession session = stream("192.0.2.1");
        assertEquals(CLOSED, asked(session));
        refused(ask(session, "set", plain("ann", "secret")), PacketError.Condition.not_allowed, CLOSED);
        refused(ask(session, "set", PREAUTH), PacketError.Condition.not_allowed, null);
        verify(accounts, never()).create(any(), any());
        assertTrue(Ways.now(true).closed());
        by("");
        assertTrue(Ways.now(false).closed(), "without the property Openfire's own switch says it");
        assertEquals(new Ways(false, true, true, false), Ways.now(true));
    }

    @Test
    void openAsksNothingAndCountsNothing() throws Exception {
        by("open");
        for (String name : List.of("ann", "bob", "carol")) {
            LocalClientSession session = stream("192.0.2.1");
            assertEquals("plain", asked(session));
            done(ask(session, "set", plain(name, "secret")));
        }
    }

    @Test
    void theLanAndTheAddressesThatOnlyLookLikeIt() throws Exception {
        by("invite lan");
        props.set("plugin.anotherim.register.lan", "192.168.0.0/16 10.0.0.0/8 fd00::/8")
            .set("plugin.anotherim.register.not-lan", "192.168.1.1 192.168.1.5 fd00:1::1")
            .set("plugin.anotherim.register.own-networks", "10.89.0.0/24 fd00:0089:0000:0000:0000:0000:0000:0000/64");
        for (String in : List.of("192.168.1.20", "::ffff:192.168.1.21", "10.1.2.3", "fd00:7::9", "fd00:7:0:0:0:0:0:9%eth0")) {
            assertEquals("plain", asked(lan(in)), in);
        }
        for (String out : List.of("203.0.113.5", "2001:db8::5", "10.89.0.1", "::ffff:10.89.0.7", "fd00:89::1", "127.0.0.1", "::1", "169.254.3.4",
                "fe80::1", "192.168.1.1", "192.168.1.5", "fd00:1::1", "localhost", "")) {
            assertEquals(OR_LAN, asked(lan(out)), out);
        }
        assertEquals(OR_LAN, asked(stream("192.168.1.20")), "not over the WebSocket, nor anything that is no plain connection");
        LocalClientSession ann = lan("192.168.1.30");
        done(ask(ann, "set", plain("ann", "secret")));
        refused(ask(lan("192.168.1.30"), "set", plain("bob", "secret")), PacketError.Condition.resource_constraint, null);
        by("captcha lan");
        assertEquals("plain", asked(lan("192.168.1.20")), "the LAN spares the proof");
        assertEquals("proof", asked(lan("203.0.113.5")));
        by("invite lan");
        for (String own : List.of("", "0.0.0.0/0 ::/0")) {
            props.set("plugin.anotherim.register.own-networks", own);
            assertEquals(OR_LAN, asked(lan("192.168.1.20")), "the container's networks not known: nobody counts");
        }
    }

    @Test
    void whatIsAnnounced() {
        List<String> xep0077 = List.of("http://jabber.org/features/iq-register"), both = List.of(xep0077.get(0), "urn:xmpp:ibr-token:0");
        assertEquals(both, announced(new Ways(false, true, false, false), false), "Conversations wants the first with an invitation too");
        assertEquals(xep0077, announced(new Ways(false, false, true, false), false));
        assertEquals(xep0077, announced(new Ways(false, false, false, true), false));
        assertEquals(both, announced(new Ways(true, true, false, false), false));
        assertEquals(List.of(), announced(new Ways(false, false, false, false), false));
        assertEquals(both.subList(1, 2), announced(new Ways(false, true, true, false), true), "Openfire has the first itself");
    }

    private static List<String> announced(Ways ways, boolean inband) {
        return RegisterModule.announced(ways, inband).stream().map(Element::getNamespaceURI).toList();
    }
}
