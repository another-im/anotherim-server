/*
 * Copyright (C) 2026 Paavel A.
 * SPDX-License-Identifier: MIT
 */
package im.another.openfire.server.push;

import org.dom4j.DocumentHelper;
import org.dom4j.Element;
import org.dom4j.QName;
import org.json.JSONObject;

import java.nio.charset.StandardCharsets;
import java.security.GeneralSecurityException;
import java.util.Base64;
import java.util.List;

/** What a device is told, sealed to its key, and the notification that carries it. */
final class Summary {
    /** apushd passes on no envelope longer than 3072 characters: the JSON that fits one. */
    static final int PLAIN_MAX = 3072 / 4 * 3 - Seal.OVERHEAD;

    private Summary() {
    }

    static JSONObject of(String kind, String account) {
        return new JSONObject().put("v", 2).put("kind", kind).put("account", account);
    }

    /** The JSON within the limit: less its name, nick and ids as far as needed; a wake when the chat alone is too long. */
    static JSONObject fitted(JSONObject summary) {
        for (String field : List.of("name", "nick", "status", "archive_id", "id")) {
            if (bytes(summary).length <= PLAIN_MAX) {
                return summary;
            }
            summary.remove(field);
        }
        return bytes(summary).length <= PLAIN_MAX ? summary : of("wake", summary.getString("account"));
    }

    private static byte[] bytes(JSONObject summary) {
        return summary.toString().getBytes(StandardCharsets.UTF_8);
    }

    /**
     * The form: the summary sealed, and in the clear only what apushd needs:
     * the kind of a push that is no message, a message's collapse tag, and
     * the placeholder body without which apushd's public path makes a wake,
     * which shows nothing, of a push that has no envelope.
     */
    static Element form(Registration r, JSONObject summary, byte[] collapseSecret) throws GeneralSecurityException {
        Element form = DocumentHelper.createElement(QName.get("x", Registration.DATA));
        form.addAttribute("type", "submit");
        field(form, "FORM_TYPE", "urn:xmpp:push:summary").addAttribute("type", "hidden");
        JSONObject told = r.key == null ? summary : fitted(summary);
        String kind = told.getString("kind");
        if (r.key != null) {
            field(form, "apushEncrypted", Base64.getEncoder().encodeToString(Seal.seal(r.key, bytes(told))));
        }
        switch (kind) {
            case "message" -> {
                field(form, "apushCollapse",
                    Seal.collapse(collapseSecret, told.getString("account"), told.getString("chat")));
                field(form, "last-message-body", "New message");
            }
            case "call" -> {
                field(form, "apushKind", "voip");
                if (r.key == null) {
                    field(form, "last-message-body", "New message");
                }
            }
            // meant to be seen, and no kind of its own: to a device without a key it is what a stock module sends for a
            // message, and apushd treats it so (shown, one in ten seconds)
            case "subscribe" -> field(form, "last-message-body", "New message");
            default -> field(form, "apushKind", kind);
        }
        return form;
    }

    private static Element field(Element form, String var, String value) {
        Element field = form.addElement("field").addAttribute("var", var);
        field.addElement("value").setText(value);
        return field;
    }
}
