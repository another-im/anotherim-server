/*
 * Copyright (C) 2026 Paavel A.
 *
 * Licensed under the GNU General Public License, version 3 (the "License");
 * you may not use this file except in compliance with the License.
 * You may obtain a copy of the License at
 *
 *     https://www.gnu.org/licenses/gpl-3.0.txt
 *
 * Unless required by applicable law or agreed to in writing, software
 * distributed under the License is distributed on an "AS IS" BASIS,
 * WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
 * See the License for the specific language governing permissions and
 * limitations under the License.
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
