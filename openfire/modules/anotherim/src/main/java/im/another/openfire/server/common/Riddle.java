/*
 * Copyright (c) 2026 Another Foundation MTÜ
 * SPDX-License-Identifier: MPL-2.0
 */
package im.another.openfire.server.common;

/** What a stranger is asked, for one answer until expiresAt (Hashcash.now): a proof of work, or the text of a picture. */
public interface Riddle {
    String id();

    /** Whom it was given for: a domain, or an address in a room. */
    String prefix();

    long expiresAt();

    boolean solvedBy(String answer, long now);
}
