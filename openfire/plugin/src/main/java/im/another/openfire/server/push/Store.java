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

import java.util.List;

/** The registrations. An account's are changed from one thread only, its lane's. */
interface Store {
    List<Registration> of(String username);

    /** Adds it, or puts it in place of the one with the same id; false when it could not be kept. */
    boolean put(Registration registration);

    void delete(Registration registration);
}
