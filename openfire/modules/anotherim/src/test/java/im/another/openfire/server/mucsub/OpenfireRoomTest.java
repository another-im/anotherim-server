/*
 * Copyright (c) 2026 Another Foundation MTÜ
 * SPDX-License-Identifier: MPL-2.0
 */
package im.another.openfire.server.mucsub;

import im.another.openfire.server.Props;
import org.dom4j.QName;
import org.jivesoftware.openfire.muc.Affiliation;
import org.jivesoftware.openfire.muc.MUCOccupant;
import org.jivesoftware.openfire.muc.MUCRoom;
import org.jivesoftware.openfire.muc.Role;
import org.jivesoftware.openfire.user.UserNotFoundException;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.mockito.ArgumentCaptor;
import org.xmpp.packet.JID;
import org.xmpp.packet.Message;
import org.xmpp.packet.Presence;

import java.util.List;

import static org.junit.jupiter.api.Assertions.*;
import static org.mockito.ArgumentMatchers.any;
import static org.mockito.Mockito.*;

class OpenfireRoomTest {
    private static final JID HALL = new JID("hall@conference.example.com");
    private static final JID PHONE = new JID("ann@example.com/phone");

    private Props props;
    private final MUCRoom room = mock(MUCRoom.class);

    @BeforeEach
    void start() throws Exception {
        props = new Props();
        when(room.getJID()).thenReturn(HALL);
        when(room.generateOccupantId(any())).thenReturn("ann's");
        when(room.getAffiliation(any())).thenReturn(Affiliation.none);
        when(room.getRole(any())).thenReturn(Role.participant);
        when(room.getOccupantsByBareJID(any())).thenThrow(new UserNotFoundException());
    }

    @AfterEach
    void stop() {
        props.close();
    }

    private MUCOccupant said(Message message) throws Exception {
        clearInvocations(room);
        new OpenfireRoom(room, (r, u) -> false).say(message, "ann", PHONE);
        ArgumentCaptor<MUCOccupant> sender = ArgumentCaptor.forClass(MUCOccupant.class);
        verify(room).sendPublicMessage(same(message), sender.capture());
        return sender.getValue();
    }

    @Test
    void aLineFromOutsideIsSaidAsAnOccupants() throws Exception {
        Message message = new Message();
        message.setBody("hi");
        message.getElement().addElement("occupant-id", "urn:xmpp:occupant-id:0").addAttribute("id", "somebody else's");
        MUCOccupant sender = said(message);
        assertEquals("hall@conference.example.com/ann", sender.getOccupantJID().toString());
        assertEquals(PHONE, sender.getUserAddress()); // the room writes it into the line where all see who is who
        assertEquals(Role.participant, sender.getRole());
        var ids = message.getElement().elements(QName.get("occupant-id", "urn:xmpp:occupant-id:0"));
        assertEquals(List.of("ann's"), ids.stream().map(e -> e.attributeValue("id")).toList());
        assertEquals(HALL.toString(), message.getElement().element(QName.get("stanza-id", "urn:xmpp:sid:0")).attributeValue("by"));
    }

    @Test
    void whoseVoiceWasTakenThereHasNoneHere() throws Exception {
        MUCOccupant desk = new MUCOccupant(room, "ann", Role.participant, Affiliation.none, new JID("ann@example.com/desk"), new Presence());
        MUCOccupant muted = new MUCOccupant(room, "ann2", Role.visitor, Affiliation.none, new JID("ann@example.com/tablet"), new Presence());
        doReturn(List.of(desk, muted)).when(room).getOccupantsByBareJID(PHONE.asBareJID());
        assertEquals(Role.visitor, said(new Message()).getRole());
    }

    @Test
    void aRoomOfRegisteredNicksHoldsToThem() {
        OpenfireRoom r = new OpenfireRoom(room, (a, b) -> false);
        when(room.getReservedNickname(PHONE)).thenReturn("ann");
        assertFalse(r.isBarred("other", PHONE));
        when(room.isLoginRestrictedToNickname()).thenReturn(true);
        assertTrue(r.isBarred("other", PHONE));
        assertFalse(r.isBarred("Ann", PHONE));
        when(room.getReservedNickname(PHONE)).thenReturn(null);
        assertFalse(r.isBarred("other", PHONE));
    }
}
