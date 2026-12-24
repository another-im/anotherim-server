/*
 * Copyright (C) 2026 Paavel A.
 * SPDX-License-Identifier: MIT
 */
package im.another.openfire.privilege;

import org.xmpp.packet.Packet;

/** One authenticated connection of an external component. */
interface Component {

    /** The domain it authenticated for. */
    String domain();

    /** Sends to this connection, and to no other of the same domain. */
    void send(Packet packet);
}
