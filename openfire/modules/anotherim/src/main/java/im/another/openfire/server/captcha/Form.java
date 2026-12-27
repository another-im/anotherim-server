/*
 * Copyright (c) 2026 Another Foundation MTÜ
 * SPDX-License-Identifier: MPL-2.0
 */
package im.another.openfire.server.captcha;

import im.another.openfire.server.common.Hashcash;
import im.another.openfire.server.common.Riddle;
import org.dom4j.Element;
import org.xmpp.forms.DataForm;
import org.xmpp.forms.FormField;

import java.util.function.UnaryOperator;

/** The fields of ejabberd's CAPTCHA, in a registration's form and in a room's challenge. */
public final class Form {
    private Form() {
    }

    /** What a form says first, for a client that shows it and can do no more; a picture's fields say it themselves. */
    public static void instruction(DataForm form, Riddle riddle, String url) {
        if (url != null && riddle instanceof Hashcash.Challenge) {
            form.addInstruction(Page.instruction(url));
        }
    }

    /** The picture of RIDDLE, if it is one, into STANZA, beside the form. */
    public static void picture(Element stanza, Riddle riddle) {
        if (riddle instanceof Picture picture) {
            stanza.add(picture.data());
        }
    }

    /** The answer a form sent back has in it: a picture's text or a proof of work. */
    public static String answer(UnaryOperator<String> values) {
        String text = values.apply("ocr");
        return text != null ? text : values.apply("SHA-256");
    }

    /** The clients solve the field SHA-256, whose label is the digits the digest ends with. URL: the web page, or null. */
    public static void challenge(DataForm form, Riddle challenge, String stanzaId, String url) {
        field(form, "from", FormField.Type.hidden, "Attribute 'to' of stanza that triggered challenge", challenge.prefix());
        FormField id = field(form, "challenge", FormField.Type.hidden, "Challenge ID", null);
        id.setRequired(true);
        id.addValue(challenge.id());
        field(form, "sid", FormField.Type.hidden, "Stanza ID", stanzaId == null ? "" : stanzaId);
        if (challenge instanceof Picture picture) {
            picture.fields(form, url);
        } else if (challenge instanceof Hashcash.Challenge proof) {
            field(form, "SHA-256", FormField.Type.text_single, proof.label(), null).setRequired(true);
        }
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
