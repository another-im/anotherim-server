/*
 * Copyright (c) 2026 Another Foundation MTÜ
 * SPDX-License-Identifier: MPL-2.0
 */
package im.another.openfire.server.captcha;

import im.another.openfire.server.common.Hashcash;
import org.xmpp.forms.DataForm;
import org.xmpp.forms.FormField;

/** The fields of ejabberd's captcha_pow, in a registration's form and in a room's challenge. */
public final class Form {
    private Form() {
    }

    /** The clients solve the field SHA-256, whose label is the digits the digest ends with. */
    public static void challenge(DataForm form, Hashcash.Challenge challenge, String stanzaId) {
        field(form, "from", FormField.Type.hidden, "Attribute 'to' of stanza that triggered challenge", challenge.prefix());
        FormField id = field(form, "challenge", FormField.Type.hidden, "Challenge ID", null);
        id.setRequired(true);
        id.addValue(challenge.id());
        field(form, "sid", FormField.Type.hidden, "Stanza ID", stanzaId == null ? "" : stanzaId);
        field(form, "SHA-256", FormField.Type.text_single, challenge.label(), null).setRequired(true);
    }

    public static FormField field(DataForm form, String var, FormField.Type type, String label, String value) {
        FormField field = form.addField();
        field.setVariable(var);
        field.setType(type);
        if (label != null) {
            field.setLabel(label);
        }
        if (value != null) {
            field.addValue(value);
        }
        return field;
    }
}
