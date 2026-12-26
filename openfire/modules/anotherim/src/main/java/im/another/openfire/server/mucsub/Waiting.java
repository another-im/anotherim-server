/*
 * Copyright (c) 2026 Another Foundation MTÜ
 * SPDX-License-Identifier: MPL-2.0
 */
package im.another.openfire.server.mucsub;

import org.dom4j.Element;
import org.dom4j.Node;

import java.util.concurrent.atomic.AtomicLong;

/** The lines that wait for a thread, bounded by what they take in memory: 4000 empty elements are 16 KB to send, and a hundred times that as objects. */
final class Waiting {
    private final long most;
    private final AtomicLong bytes = new AtomicLong();

    Waiting(long most) {
        this.most = most;
    }

    /** What LINE and the addresses of the OCCUPANTS that wait with it take in memory, some bytes too many. */
    static long weight(Element line, int occupants) {
        return 2L * line.asXML().length() + tree(line) + 100L * occupants;
    }

    private static long tree(Element element) {
        long sum = 300 + 100L * element.attributeCount();
        for (int i = 0; i < element.nodeCount(); i++) {
            Node node = element.node(i);
            sum += node instanceof Element child ? tree(child) : 100;
        }
        return sum;
    }

    /** Whether a line of WEIGHT may wait too; any may where none waits. */
    boolean enter(long weight) {
        long before = bytes.getAndAdd(weight);
        if (before > 0 && before + weight > most) {
            bytes.addAndGet(-weight);
            return false;
        }
        return true;
    }

    void leave(long weight) {
        bytes.addAndGet(-weight);
    }
}
