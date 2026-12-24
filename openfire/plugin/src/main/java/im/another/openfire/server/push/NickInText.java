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
import java.util.function.Supplier;

/**
 * The legacy mention (apushNickMentions): the user's nick as a whole word
 * anywhere in a room's text, caseless, never in a link or in code. Written
 * by hand: a sender's text would make a backtracking pattern take its time.
 */
final class NickInText {
    private NickInText() {
    }

    /**
     * @param occupants the nicks present in the room, null for a room not known here. A longer one
     *                  written whole where ours is found is theirs; without them ours ends at no "."
     *                  or "-" that a letter or digit follows.
     */
    static boolean found(String text, String nick, Supplier<List<String>> occupants) {
        if (text.isEmpty() || nick.isEmpty()) {
            return false;
        }
        String plain = withoutLinks(withoutCode(text));
        int at = next(plain, nick, 0);
        if (at < 0) {
            return false;
        }
        List<String> present = occupants.get();
        if (present == null) {
            for (; at >= 0; at = next(plain, nick, at + 1)) {
                int end = at + nick.length();
                boolean joined = end + 1 < plain.length() && (plain.charAt(end) == '.' || plain.charAt(end) == '-')
                    && Character.isLetterOrDigit(plain.codePointAt(end + 1));
                if (!joined) {
                    return true;
                }
            }
            return false;
        }
        List<String> longer = present.stream().filter(o -> o.length() > nick.length() && next(o, nick, 0) >= 0).toList();
        for (; at >= 0; at = next(plain, nick, at + 1)) {
            int spot = at;
            if (longer.stream().noneMatch(o -> covers(plain, o, spot))) {
                return true;
            }
        }
        return false;
    }

    /** Whether the word stands in the text over the spot. */
    private static boolean covers(String text, String word, int spot) {
        int at = next(text, word, Math.max(0, spot - word.length() + 1));
        return at >= 0 && at <= spot;
    }

    /** Where the word next stands whole, or -1. */
    private static int next(String text, String word, int from) {
        for (int i = from; i + word.length() <= text.length(); i++) {
            if (text.regionMatches(true, i, word, 0, word.length())
                && (i == 0 || !isWord(text.codePointBefore(i)))
                && (i + word.length() == text.length() || !isWord(text.codePointAt(i + word.length())))) {
                return i;
            }
        }
        return -1;
    }

    private static boolean isWord(int c) {
        return c == '_' || Character.isLetterOrDigit(c);
    }

    /** Less ``` blocks (an open one ends with the text) and `code` spans. */
    private static String withoutCode(String text) {
        StringBuilder out = new StringBuilder(text.length());
        boolean fenced = false;
        for (String line : text.split("\n", -1)) {
            if (line.startsWith("```")) {
                if (!fenced) {
                    fenced = true;
                } else if (line.substring(3).isBlank()) {
                    fenced = false;
                }
            } else if (!fenced) {
                withoutSpans(line, out);
            }
            out.append('\n');
        }
        return out.toString();
    }

    private static void withoutSpans(String line, StringBuilder out) {
        int i = 0;
        while (i < line.length()) {
            if (line.charAt(i) != '`') {
                out.append(line.charAt(i++));
                continue;
            }
            int content = i + run(line, i);
            int close = content;
            while (close < line.length() && (line.charAt(close) != '`' || run(line, close) != content - i)) {
                close += Math.max(1, run(line, close));
            }
            if (close < line.length()) {
                out.append(' ');
                i = close + (content - i);
            } else {
                out.append(line, i, content);
                i = content;
            }
        }
    }

    private static int run(String line, int at) {
        int end = at;
        while (end < line.length() && line.charAt(end) == '`') {
            end++;
        }
        return end - at;
    }

    private static String withoutLinks(String text) {
        StringBuilder out = new StringBuilder(text.length());
        int i = 0;
        while (i < text.length()) {
            int end = i;
            while (end < text.length() && !Character.isWhitespace(text.charAt(end))) {
                end++;
            }
            out.append(text, i, i + link(text.substring(i, end)));
            if (end < text.length()) {
                out.append(text.charAt(end));
            }
            i = end + 1;
        }
        return out.toString();
    }

    /** Where a link starts in a word, its length for none. */
    private static int link(String word) {
        String w = word.toLowerCase(java.util.Locale.ROOT);
        int start = word.length();
        int scheme = w.indexOf("://");
        if (scheme > 0) {
            int s = scheme;
            while (s > 0 && isScheme(w.charAt(s - 1))) {
                s--;
            }
            while (s < scheme && !(w.charAt(s) >= 'a' && w.charAt(s) <= 'z')) {
                s++;
            }
            if (s < scheme) {
                start = s;
            }
        }
        for (String p : List.of("www.", "xmpp:", "mailto:")) {
            int at = w.indexOf(p);
            if (at >= 0 && at + p.length() < w.length()) {
                start = Math.min(start, at);
            }
        }
        return Math.min(start, word.length());
    }

    private static boolean isScheme(char c) {
        return c >= 'a' && c <= 'z' || c >= '0' && c <= '9' || c == '+' || c == '.' || c == '-';
    }
}
