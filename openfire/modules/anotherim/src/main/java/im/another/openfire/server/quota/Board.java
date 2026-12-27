/*
 * Copyright (c) 2026 Another Foundation MTÜ
 * SPDX-License-Identifier: MPL-2.0
 */
package im.another.openfire.server.quota;

import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.xmpp.packet.JID;

import java.io.IOException;
import java.io.UncheckedIOException;
import java.nio.ByteBuffer;
import java.nio.charset.CharacterCodingException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.LinkOption;
import java.nio.file.NoSuchFileException;
import java.nio.file.NotLinkException;
import java.nio.file.Path;
import java.nio.file.StandardCopyOption;
import java.util.HashSet;
import java.util.HexFormat;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.TreeMap;
import java.util.regex.Pattern;
import java.util.stream.Stream;

/**
 * One limit on a person's files over several programs, as the ejabberd of anotherim-server has it
 * (ejabberd/modules/mod_account_quota/src/mod_account_quota_board.erl says why so): each program publishes how many bytes
 * it has of a person, and each refuses by the same sum, room = limit - what the others published - what it has itself.
 *
 *   limit/NAME         the person's own limit in bytes, or `none`; no file: the deployment's
 *   used/chat/NAME     ours
 *   used/OTHER/NAME    another program's (cloud: Nextcloud)
 *
 * NAME is the address, its bytes in small hex digits. An entry is a symbolic link whose target is the number, at most 16
 * digits. Nobody follows it: reading where a link leads opens nothing, so that whoever has another program in hand cannot
 * make this one wait at a pipe. Anything else is not known, and counts nothing.
 */
final class Board {
    private static final Logger Log = LoggerFactory.getLogger(Board.class);
    /** Where it is mounted (components/nextcloud/openfire.yaml). */
    static final Path DIRECTORY = Path.of("/board");
    private static final String CHAT = "chat";
    /** Names a directory may have, and how long one may be. */
    static int most = 50_000;
    private static final int LONGEST = 240;
    private static final long LARGEST = 1L << 53;
    private static final long DAY = 86400;
    private static final Pattern PROGRAM = Pattern.compile("[a-z]+");
    private static final Pattern NUMBER = Pattern.compile("[0-9]{1,16}");

    private final Path directory;
    private final Path chat;
    private final Path limits;
    private final Set<String> silent = new HashSet<>();
    private boolean whole = true;

    private Board(Path directory) {
        this.directory = directory;
        chat = directory.resolve("used").resolve(CHAT);
        limits = directory.resolve("limit");
    }

    /** The board in DIRECTORY; null when there is none, and so no other program. */
    static Board in(Path directory) {
        Board board = new Board(directory);
        return Files.isDirectory(board.chat) ? board : null;
    }

    static String name(String address) {
        return HexFormat.of().formatHex(address.getBytes(StandardCharsets.UTF_8));
    }

    /** The address a name says, if it is one of DOMAIN, letter for letter as this server spells it; else null. */
    static String address(String name, String domain) {
        if (!name.matches("([0-9a-f]{2})+")) {
            return null;
        }
        try {
            String address = StandardCharsets.UTF_8.newDecoder().decode(ByteBuffer.wrap(HexFormat.of().parseHex(name))).toString();
            JID jid = new JID(address);
            return jid.getNode() != null && jid.getResource() == null && jid.getDomain().equals(domain) && jid.toString().equals(address)
                ? address : null;
        } catch (CharacterCodingException | IllegalArgumentException e) {
            return null;
        }
    }

    /** Where a link leads, which is not looked at. */
    private static String content(Path file) throws IOException {
        try {
            return Files.readSymbolicLink(file).toString();
        } catch (NotLinkException e) {
            throw new IOException("not a number: " + file, e);
        }
    }

    /** A program's number; null: no file, 0: one that is not known. */
    static Long number(Path file) {
        try {
            String text = content(file);
            long n = NUMBER.matcher(text).matches() ? Long.parseLong(text) : 0;
            return n <= LARGEST ? n : 0;
        } catch (NoSuchFileException e) {
            return null;
        } catch (IOException e) {
            return 0L;
        }
    }

    /** All of a directory's names; an exception for an error, or for far too many. */
    private static List<String> names(Path directory) throws IOException {
        try (Stream<Path> files = Files.list(directory)) {
            List<String> names = files.limit(most + 1L).map(f -> f.getFileName().toString()).sorted().toList();
            if (names.size() > most) {
                throw new IOException("more than " + most + " names in " + directory);
            }
            return names;
        } catch (UncheckedIOException e) {
            throw e.getCause();
        }
    }

    private List<String> programs() throws IOException {
        return names(directory.resolve("used")).stream().filter(p -> !p.equals(CHAT) && PROGRAM.matcher(p).matches()).toList();
    }

    /** What the other programs have of ADDRESS, by program; empty: it is not on the board. */
    Map<String, Long> others(String address) {
        Map<String, Long> others = new TreeMap<>();
        String name = name(address);
        if (name.length() > LONGEST) {
            return others;
        }
        List<String> programs;
        try {
            programs = programs();
        } catch (IOException e) {
            return others;
        }
        for (String program : programs) {
            Long n = number(directory.resolve("used").resolve(program).resolve(name));
            if (n != null) {
                others.put(program, n);
            }
        }
        return others;
    }

    /**
     * The account ADDRESS is made. When no other program has the name, what stands here is of an account that had it before,
     * and would look like this one's as soon as another program has the name again. No program at all is a fault: nothing goes.
     */
    void made(String address) {
        String name = name(address);
        try {
            if (name.length() <= LONGEST && !programs().isEmpty() && others(address).isEmpty()) {
                delete(chat.resolve(name));
                delete(limits.resolve(name));
            }
        } catch (IOException e) {
            Log.warn("The programs that keep people's files cannot be looked at", e);
        }
    }

    /** ADDRESS has BYTES here, and OWN is its own limit, null when it has none. Nothing for one not on the board. */
    void publish(String address, long bytes, Long own) {
        if (others(address).isEmpty()) {
            return;
        }
        String name = name(address);
        write(chat, name, Long.toString(bytes));
        if (own == null) {
            delete(limits.resolve(name));
        } else {
            write(limits, name, own == Limits.NONE ? "none" : Long.toString(own));
        }
    }

    /** No such account any more: whatever is still signed in elsewhere stores nothing. */
    void gone(String address) {
        publish(address, 0, 0L);
    }

    /** Whole or not at all, and only what changes. */
    private static void write(Path directory, String name, String text) {
        Path file = directory.resolve(name);
        try {
            if (text.equals(content(file))) {
                return;
            }
        } catch (IOException e) {
            // to be written
        }
        Path fresh = directory.resolve("." + name + "." + ProcessHandle.current().pid());
        try {
            Files.deleteIfExists(fresh);
            Files.createSymbolicLink(fresh, Path.of(text));
            Files.move(fresh, file, StandardCopyOption.ATOMIC_MOVE);
        } catch (IOException e) {
            Log.error("Cannot write {}, for the other programs that keep people's files", file, e);
        }
    }

    private static void delete(Path file) {
        try {
            Files.deleteIfExists(file);
        } catch (IOException e) {
            Log.error("Cannot delete {}, for the other programs that keep people's files", file, e);
        }
    }

    private static Set<String> people(Path directory, String domain) throws IOException {
        Set<String> people = new HashSet<>();
        for (String name : names(directory)) {
            String address = address(name, domain);
            if (address != null) {
                people.add(address);
            }
        }
        return people;
    }

    /**
     * Whom of DOMAIN the others have: all of them, or with FRESH those alone whom we have told nothing of. Whom they no
     * longer have is taken away. When not every name of theirs can be read, nobody goes and nobody comes: all are those we
     * have told of.
     */
    Set<String> people(String domain, boolean fresh) {
        Set<String> ours = new HashSet<>();
        try {
            ours = people(chat, domain);
            Set<String> theirs = new HashSet<>();
            List<String> programs = programs();
            if (programs.isEmpty()) { // there would be no board: one that is gone is a fault
                throw new IOException("no other program is in " + directory);
            }
            for (String program : programs) {
                theirs.addAll(people(directory.resolve("used").resolve(program), domain));
            }
            Set<String> gone = people(limits, domain);
            whole = true;
            gone.addAll(ours);
            gone.removeAll(theirs);
            for (String address : gone) {
                delete(chat.resolve(name(address)));
                delete(limits.resolve(name(address)));
            }
            if (fresh) {
                theirs.removeAll(ours);
            }
            return theirs;
        } catch (IOException e) {
            if (whole) {
                Log.error("Not every name on the board can be read: until then nobody new is counted for the other programs", e);
            }
            whole = false;
            return fresh ? new HashSet<>() : ours;
        }
    }

    /** A round over all is done. The programs whose own last was a day ago; each is said once. */
    Set<String> round(long now) {
        try {
            Files.write(chat.resolve("round"), new byte[0]);
            for (String program : programs()) {
                Path theirs = directory.resolve("used").resolve(program);
                Path round = theirs.resolve("round");
                long last = Files.getLastModifiedTime(Files.exists(round) ? round : theirs).toMillis() / 1000;
                if (now - last <= DAY) {
                    silent.remove(program);
                } else if (silent.add(program)) {
                    Log.warn("{} has not counted its files for a day: the room people have here is by its last numbers", program);
                }
            }
        } catch (IOException e) {
            Log.warn("The programs that keep people's files cannot be looked at", e);
        }
        return silent;
    }
}
