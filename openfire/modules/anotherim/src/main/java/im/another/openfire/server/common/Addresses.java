/*
 * Copyright (c) 2026 Another Foundation MTÜ
 * SPDX-License-Identifier: MPL-2.0
 */
package im.another.openfire.server.common;

import org.jivesoftware.openfire.session.Session;

import java.net.Inet6Address;
import java.net.InetAddress;
import java.net.UnknownHostException;
import java.util.Arrays;
import java.util.HexFormat;

/** The address a rate counts by: an IPv4 address, or an IPv6 address's /64, which one host has all of. */
public final class Addresses {
    private Addresses() {
    }

    public static String of(Session session) {
        try {
            return key(session.getHostAddress());
        } catch (UnknownHostException | RuntimeException e) {
            return "?"; // all such streams count as one
        }
    }

    /** An IPv4-mapped IPv6 address counts as the IPv4 one. Never a DNS lookup: only literals with a ':' are parsed. */
    public static String key(String address) {
        if (address == null || address.isEmpty()) {
            return "?";
        }
        if (address.indexOf(':') < 0) {
            return address;
        }
        int scope = address.indexOf('%');
        try {
            InetAddress ip = InetAddress.getByName(scope < 0 ? address : address.substring(0, scope));
            return ip instanceof Inet6Address
                ? HexFormat.of().formatHex(Arrays.copyOf(ip.getAddress(), 8)) + "/64"
                : ip.getHostAddress();
        } catch (UnknownHostException e) {
            return address;
        }
    }
}
