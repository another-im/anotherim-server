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
package im.another.openfire.server.push;

import org.dom4j.Element;

import java.util.ArrayList;
import java.util.List;

/**
 * What a stanza the user sent says of them: the chats read or written, the
 * chat they are at, the call answered.
 *
 * @param reads  the chats read or written, each with the id of the message read up to, or null
 * @param busy   a chat typed or reacted in, or null
 * @param call   the id of a call answered or declined, or null
 * @param sent   the room message's id, by which its copy from the room is known, or null
 */
record Activity(List<Read> reads, String busy, String call, String sent) {
    record Read(String chat, String upTo) {
    }

    /** Null for what says nothing. */
    static Activity of(Element msg, String account) {
        String type = msg.attributeValue("type", "normal");
        if (type.equals("error") || type.equals("headline")) {
            return null;
        }
        String call = null;
        for (String name : List.of("proceed", "accept", "reject")) {
            String id = Xml.attr(Xml.child(msg, name, Xml.JMI), "id");
            call = call == null ? Event.shortId(id) : call;
        }
        String chat = Jids.key(msg.attributeValue("to"));
        List<Read> reads = List.of();
        String busy = null;
        String sent = null;
        if (chat != null && !chat.equals(account)) {
            Element displayed = Xml.child(msg, "displayed", Xml.MARKERS);
            if (Event.hasContent(msg)) {
                reads = List.of(new Read(chat, null));
                sent = type.equals("groupchat") ? Event.shortId(Xml.attr(msg, "id")) : null;
            } else if (displayed != null) {
                reads = List.of(new Read(chat, Event.shortId(Xml.attr(displayed, "id"))));
            }
            if (Event.isQuietKind(msg) || List.of("composing", "paused", "active").stream()
                .anyMatch(s -> Xml.has(msg, s, Xml.CHATSTATES))) {
                busy = chat;
            }
        }
        return reads.isEmpty() && busy == null && call == null ? null : new Activity(reads, busy, call, sent);
    }

    /** The XEP-0490 read positions an IQ publishes, or null. */
    static Activity ofIq(Element iq) {
        Element publish = Xml.child(Xml.child(iq, "pubsub", Xml.PUBSUB), "publish", Xml.PUBSUB);
        if (publish == null || !Xml.MDS.equals(publish.attributeValue("node"))) {
            return null;
        }
        List<Read> reads = new ArrayList<>();
        for (Element item : publish.elements("item")) {
            String chat = Jids.bareKey(item.attributeValue("id"));
            if (chat != null && reads.size() < Event.MENTIONS_MAX) {
                reads.add(new Read(chat, Event.shortId(Xml.attr(
                    Xml.child(Xml.child(item, "displayed", Xml.MDS), "stanza-id", Xml.STANZA_ID), "id"))));
            }
        }
        return reads.isEmpty() ? null : new Activity(reads, null, null, null);
    }
}
