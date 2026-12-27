/*
 * Copyright (c) 2026 Another Foundation MTÜ
 * SPDX-License-Identifier: MPL-2.0
 */
package im.another.openfire.server.captcha;

import im.another.openfire.server.common.Hashcash;
import im.another.openfire.server.common.RateLimit;
import im.another.openfire.server.common.Riddle;
import im.another.openfire.server.common.Settings;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

import java.io.IOException;
import java.util.function.LongSupplier;

/**
 * What registrations and rooms ask: a proof of work, or with plugin.anotherim.captcha.image a picture of characters.
 * Properties besides: plugin.anotherim.register.pow, the proof's hex digits, 0 none; captcha.image.program; and
 * captcha.image.rate, how many pictures a minute one address, account or other server may have (60), since each costs a
 * process.
 */
public final class Asker {
    private static final Logger Log = LoggerFactory.getLogger(Asker.class);

    /** There is no picture: too many were asked for, or the program does not work. */
    public static final class NoPicture extends Exception {
        public final boolean tooMany;

        NoPicture(boolean tooMany) {
            super(tooMany ? "Too many CAPTCHA requests" : "Unable to generate a CAPTCHA", null, false, false);
            this.tooMany = tooMany;
        }
    }

    private final RateLimit rate = new RateLimit(20_000);
    private final LongSupplier clock;

    public Asker(LongSupplier clock) {
        this.clock = clock;
    }

    private static boolean pictures() {
        return Settings.on("captcha.image", false);
    }

    private static int digits() {
        return Hashcash.digits(Settings.number("register.pow", 6));
    }

    /** Whether anything is asked at all. */
    public static boolean asks() {
        return pictures() || digits() > 0;
    }

    /** One for KEY (an address, an account, another server), given for PREFIX. */
    public Riddle ask(String key, String prefix) throws NoPicture {
        long now = clock.getAsLong();
        if (!pictures()) {
            return new Hashcash.Challenge(Hashcash.randomHex(16), prefix, Hashcash.label(digits()), now + Hashcash.LIFETIME_MS);
        }
        if (!rate.acquire(key, Settings.number("captcha.image.rate", 60), 60_000, now)) {
            throw new NoPicture(true);
        }
        String program = Settings.text("captcha.image.program");
        try {
            return Picture.draw(program.isEmpty() ? "/usr/local/bin/captcha-image" : program, prefix, now);
        } catch (IOException e) {
            Log.error("No picture for a CAPTCHA: {}", e.getMessage());
            throw new NoPicture(false);
        }
    }
}
