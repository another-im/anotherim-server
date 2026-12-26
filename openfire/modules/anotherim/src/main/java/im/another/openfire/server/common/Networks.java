/*
 * Copyright (c) 2026 Another Foundation MTÜ
 * SPDX-License-Identifier: MPL-2.0
 */
package im.another.openfire.server.common;

import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

import java.net.InetAddress;
import java.net.UnknownHostException;
import java.util.ArrayList;
import java.util.List;
import java.util.regex.Pattern;

/** A list of networks, ADDRESS/BITS or a single address each. An IPv4 address written as an IPv6 one is that address. */
public final class Networks {
    private static final Logger Log = LoggerFactory.getLogger(Networks.class);
    private static final Pattern LITERAL = Pattern.compile("[0-9.]+|[0-9A-Fa-f:.]*:[0-9A-Fa-f:.]*");

    private record Network(byte[] address, int bits) {
        boolean has(byte[] other) {
            if (other.length != address.length) {
                return false;
            }
            for (int i = 0; i < bits; i++) {
                int bit = 0x80 >> i % 8;
                if ((address[i / 8] & bit) != (other[i / 8] & bit)) {
                    return false;
                }
            }
            return true;
        }
    }

    private final List<Network> networks = new ArrayList<>();

    /** WORDS divided by spaces; what is no network is left out, and said in the log. */
    public Networks(String words) {
        for (String word : words.trim().split("\\s+")) {
            if (word.isEmpty()) {
                continue;
            }
            int slash = word.indexOf('/');
            byte[] address = bytes(slash < 0 ? word : word.substring(0, slash));
            int bits = -1;
            try {
                bits = address == null ? -1 : slash < 0 ? address.length * 8 : Integer.parseInt(word.substring(slash + 1));
            } catch (NumberFormatException e) {
                // said below
            }
            if (bits < 0 || bits > address.length * 8) {
                Log.error("{} is no network", word);
            } else {
                networks.add(new Network(address, bits));
            }
        }
    }

    /** Whether ADDRESS, a literal, is in one of them; false for what is no address. */
    public boolean has(String address) {
        int scope = address == null ? -1 : address.indexOf('%');
        byte[] bytes = bytes(scope < 0 ? address : address.substring(0, scope));
        return bytes != null && networks.stream().anyMatch(n -> n.has(bytes));
    }

    /** Never a DNS lookup: literals alone. */
    private static byte[] bytes(String literal) {
        if (literal == null || !LITERAL.matcher(literal).matches()) {
            return null;
        }
        try {
            return InetAddress.getByName(literal).getAddress();
        } catch (UnknownHostException e) {
            return null;
        }
    }
}
