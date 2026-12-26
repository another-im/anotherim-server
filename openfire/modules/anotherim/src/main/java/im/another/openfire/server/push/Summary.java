/*
 * Copyright (c) 2026 Another Foundation MTÜ
 * SPDX-License-Identifier: MPL-2.0
 */
package im.another.openfire.server.push;

import org.dom4j.DocumentHelper;
import org.dom4j.Element;
import org.dom4j.QName;
import org.json.JSONObject;
import org.xmpp.forms.DataForm;
import org.xmpp.forms.FormField;

import java.nio.charset.StandardCharsets;
import java.security.GeneralSecurityException;
import java.util.Arrays;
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

    /** The JSON within the limit: less its claimed name, name, nick and ids as far as needed; a wake when the chat alone is too long. */
    static JSONObject fitted(JSONObject summary) {
        for (String field : List.of("claimed", "name", "nick", "status", "archive_id", "id")) {
            if (bytes(summary).length <= PLAIN_MAX) {
                return summary;
            }
            summary.remove(field);
        }
        return bytes(summary).length <= PLAIN_MAX ? summary : of("wake", summary.getString("account"));
    }

    /**
     * A sealed wake's JSON, always this long: what follows it is spaces, inside the box, since the box's length would
     * tell the push service which of them say that somebody is mentioned.
     */
    static final int SEALED_SIZE = 1024;

    /** That, the room's name cut to fit it, the room left out if that is not enough; null when it cannot be. */
    static byte[] sealed(JSONObject summary) {
        while (bytes(summary).length > SEALED_SIZE) {
            String name = summary.optString("name", null);
            if (name == null && summary.remove("chat") == null) {
                return null;
            }
            if (name != null) {
                summary.remove("name");
                summary.putOpt("name", Event.capped(name, name.codePointCount(0, name.length()) - 1));
            }
        }
        byte[] json = bytes(summary);
        byte[] padded = Arrays.copyOf(json, SEALED_SIZE);
        Arrays.fill(padded, json.length, SEALED_SIZE, (byte) ' ');
        return padded;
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
        boolean wake = summary.getString("kind").equals("sealed");
        JSONObject told = r.key == null || wake ? summary : fitted(summary);
        String kind = told.getString("kind");
        if (r.key != null) {
            field(form, "apushEncrypted", Base64.getEncoder().encodeToString(Seal.seal(r.key, wake ? sealed(told) : bytes(told))));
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
            case "sealed" -> {
                field(form, "apushKind", "wake");
                field(form, "apushSealed", told.getBoolean("any") ? "any" : "1");
            }
            // meant to be seen, and no kind of its own: to a device without a key it is what a stock module sends for a
            // message, and apushd treats it so (shown, one in ten seconds)
            case "subscribe" -> field(form, "last-message-body", "New message");
            default -> field(form, "apushKind", kind);
        }
        return form;
    }

    /**
     * What Ignite Realtime's pushnotification plugin sends of a message with a body, by its defaults: an App Server that
     * shows something only when it is given a body shows it for ours too. The same for every message.
     */
    static Element placeholder() {
        DataForm form = new DataForm(DataForm.Type.form);
        form.addField("FORM_TYPE", null, FormField.Type.hidden).addValue("urn:xmpp:push:summary");
        form.addField("message-count", null, FormField.Type.text_single).addValue(1);
        form.addField("last-message-sender", null, FormField.Type.text_single);
        form.addField("last-message-body", null, FormField.Type.text_single).addValue("New Message");
        return form.getElement().createCopy();
    }

    private static Element field(Element form, String var, String value) {
        Element field = form.addElement("field").addAttribute("var", var);
        field.addElement("value").setText(value);
        return field;
    }
}
