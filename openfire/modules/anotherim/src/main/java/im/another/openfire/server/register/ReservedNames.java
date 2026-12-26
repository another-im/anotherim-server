/*
 * Copyright (c) 2026 Another Foundation MTÜ
 * SPDX-License-Identifier: MPL-2.0
 */
package im.another.openfire.server.register;

import im.another.openfire.server.common.Settings;

import java.io.BufferedReader;
import java.io.IOException;
import java.io.InputStreamReader;
import java.io.UncheckedIOException;
import java.nio.charset.StandardCharsets;
import java.util.Arrays;
import java.util.Set;
import java.util.stream.Collectors;

/**
 * The names no client registers, by an invitation neither: a role's, the server's own voice and its services'. The
 * operator's own list, plugin.anotherim.register.reserved, names divided by spaces, replaces the default one as a whole:
 * the resource reserved-names, one name a line, the same for ejabberd, Prosody and Openfire.
 */
final class ReservedNames {
    private static final Set<String> DEFAULT = read();

    private ReservedNames() {
    }

    static boolean contains(String username) {
        String own = Settings.text("register.reserved").trim();
        return own.isEmpty() ? DEFAULT.contains(username) : Arrays.asList(own.split("\\s+")).contains(username);
    }

    private static Set<String> read() {
        try (BufferedReader file = new BufferedReader(new InputStreamReader(
                ReservedNames.class.getResourceAsStream("/reserved-names"), StandardCharsets.UTF_8))) {
            return file.lines().map(line -> line.replaceFirst("#.*", "").trim()).filter(line -> !line.isEmpty())
                .collect(Collectors.toUnmodifiableSet());
        } catch (IOException e) {
            throw new UncheckedIOException(e);
        }
    }
}
