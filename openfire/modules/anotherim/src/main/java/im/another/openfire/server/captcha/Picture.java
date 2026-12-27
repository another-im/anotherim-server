/*
 * Copyright (c) 2026 Another Foundation MTÜ
 * SPDX-License-Identifier: MPL-2.0
 */
package im.another.openfire.server.captcha;

import im.another.openfire.server.common.Hashcash;
import im.another.openfire.server.common.Riddle;
import org.dom4j.DocumentHelper;
import org.dom4j.Element;
import org.dom4j.QName;
import org.xmpp.forms.DataForm;
import org.xmpp.forms.FormField;

import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.util.Arrays;
import java.util.Base64;
import java.util.HexFormat;
import java.util.Locale;
import java.util.concurrent.TimeUnit;

/** A picture of characters (CAPTCHA_ENABLED=image), as ejabberd's captcha_cmd has it; its text is in no log. */
record Picture(String id, String prefix, String text, byte[] png, long expiresAt) implements Riddle {
    /** A person reads it, who chooses a name and a password meanwhile. */
    static final long LIFETIME_MS = 300_000;
    private static final int MAX = 65536;
    private static final int TEXT = 6;
    private static final byte[] PNG = {(byte) 137, 'P', 'N', 'G', '\r', '\n', 26, '\n'};

    /**
     * What PROGRAM (captcha/ of this repository) draws: it writes a line with the text it has chosen, and the PNG. So the
     * text stands in no argument.
     */
    static Picture draw(String program, String prefix, long now) throws IOException {
        Process process = new ProcessBuilder(program).redirectError(ProcessBuilder.Redirect.DISCARD).start();
        Thread clock = new Thread(() -> {
            try {
                if (process.waitFor(5, TimeUnit.SECONDS)) {
                    return; // (to stop one that has ended closes its output, which may not be read yet)
                }
            } catch (InterruptedException e) {
                // it is stopped
            }
            process.destroyForcibly();
        }, "captcha-image");
        clock.setDaemon(true);
        clock.start();
        byte[] all;
        try (var in = process.getInputStream()) {
            all = in.readNBytes(MAX + 1);
        }
        int start = TEXT + 1;
        if (all.length > MAX || all.length < start + PNG.length || all[TEXT] != '\n'
                || !Arrays.equals(all, start, start + PNG.length, PNG, 0, PNG.length)) {
            throw new IOException(program + " gave no picture");
        }
        return new Picture(Hashcash.randomHex(16), prefix, new String(all, 0, TEXT, StandardCharsets.US_ASCII),
            Arrays.copyOfRange(all, start, all.length), now + LIFETIME_MS);
    }

    /** Capitals or small letters, and spaces around it: a phone's keyboard makes them. */
    @Override
    public boolean solvedBy(String answer, long now) {
        return now < expiresAt && answer != null && answer.length() <= 64 && answer.strip().toUpperCase(Locale.ROOT).equals(text);
    }

    String cid() {
        try {
            return "sha1+" + HexFormat.of().formatHex(MessageDigest.getInstance("SHA-1").digest(png)) + "@bob.xmpp.org";
        } catch (NoSuchAlgorithmException e) {
            throw new IllegalStateException(e);
        }
    }

    /** The picture itself (XEP-0231), which stands beside the form. */
    Element data() {
        Element data = DocumentHelper.createElement(QName.get("data", "urn:xmpp:bob"));
        data.addAttribute("cid", cid()).addAttribute("type", "image/png").addAttribute("max-age", "0");
        return data.addText(Base64.getEncoder().encodeToString(png));
    }

    /** ejabberd's fields for it; URL: its web page, or null. */
    void fields(DataForm form, String url) {
        if (url != null) {
            Form.field(form, "captcha-fallback-text", FormField.Type.fixed, null, "If you don't see the CAPTCHA image here, visit the web page.");
            Form.field(form, "captcha-fallback-url", FormField.Type.text_single, "CAPTCHA web page", url + "/image");
        }
        Form.field(form, "ocr", FormField.Type.text_single, "Enter the text you see", null).setRequired(true);
        for (Element field : form.getElement().elements("field")) {
            if ("ocr".equals(field.attributeValue("var"))) { // (FormField lets nobody at its element)
                field.addElement(QName.get("media", "urn:xmpp:media-element"))
                    .addElement("uri").addAttribute("type", "image/png").setText("cid:" + cid());
            }
        }
    }

    @Override
    public boolean equals(Object other) {
        return other instanceof Picture picture && picture.id.equals(id);
    }

    @Override
    public int hashCode() {
        return id.hashCode();
    }

    @Override
    public String toString() {
        return "Picture[" + id + "]";
    }
}
