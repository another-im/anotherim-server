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
package im.another.openfire.server.moderation;

import org.junit.jupiter.api.Test;
import org.xmpp.packet.JID;

import java.sql.SQLException;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicInteger;

import static im.another.openfire.server.moderation.Samples.*;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

/** Tried again, bounded, stopped. */
class UndertakerTest {
    private static Moderation.Job of(String room) {
        return new Moderation.Job(new JID(room + "@conference.example.com"), 1, REQUEST, BY, STAMP);
    }

    private static void idle(Undertaker u) throws Exception {
        for (int i = 0; i < 500 && u.waiting() > 0; i++) {
            Thread.sleep(10);
        }
        assertEquals(0, u.waiting());
    }

    @Test
    void itIsTriedUntilItIsDone() throws Exception {
        AtomicInteger tries = new AtomicInteger();
        Undertaker u = new Undertaker(job -> {
            if (tries.incrementAndGet() == 1) {
                throw new SQLException("away");
            }
            return tries.get() == 3;
        }, 0, 1, 1, 1, 1);
        assertTrue(u.submit(JOB));
        idle(u);
        assertEquals(3, tries.get());
        u.stop();
    }

    @Test
    void andGivenUpAfterTheLast() throws Exception {
        AtomicInteger tries = new AtomicInteger();
        Undertaker u = new Undertaker(job -> {
            tries.incrementAndGet();
            throw new IllegalStateException("broken");
        }, 0, 1);
        assertTrue(u.submit(JOB));
        idle(u);
        assertEquals(2, tries.get());
        u.stop();
    }

    @Test
    void oneRoomCannotTakeEveryPlaceAndAllOfThemHaveALimit() throws Exception {
        CountDownLatch go = new CountDownLatch(1);
        Undertaker u = new Undertaker(job -> {
            try {
                return go.await(10, TimeUnit.SECONDS);
            } catch (InterruptedException e) {
                return true;
            }
        }, 0);
        for (int i = 0; i < Undertaker.MOST_OF_ROOM; i++) {
            assertTrue(u.submit(of("a")));
        }
        assertFalse(u.submit(of("a")));
        for (int i = Undertaker.MOST_OF_ROOM; i < Undertaker.MOST; i++) {
            assertTrue(u.submit(of("r" + i)));
        }
        assertFalse(u.submit(of("z")));
        go.countDown();
        idle(u);
        assertTrue(u.submit(of("a")));
        idle(u);
        u.stop();
        assertFalse(u.submit(of("a")));
        assertEquals(0, u.waiting());
    }
}
