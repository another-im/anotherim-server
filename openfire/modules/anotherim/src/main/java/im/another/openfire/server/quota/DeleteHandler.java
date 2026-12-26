/*
 * Copyright (c) 2026 Another Foundation MTÜ
 * SPDX-License-Identifier: MPL-2.0
 */
package im.another.openfire.server.quota;

import org.dom4j.Element;
import org.jivesoftware.openfire.IQHandlerInfo;
import org.jivesoftware.openfire.handler.IQHandler;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.xmpp.packet.IQ;
import org.xmpp.packet.JID;
import org.xmpp.packet.PacketError;

import java.io.IOException;
import java.net.URI;
import java.net.URISyntaxException;
import java.sql.SQLException;
import java.util.function.BooleanSupplier;

/**
 * Who uploaded a file deletes it, from any of their clients, by an IQ with its URL to the upload service, as proposed for
 * XEP-0363 in https://github.com/xsf/xeps/pull/1584 (open: the text may still change). The service is the HTTP File Upload
 * plugin's; UploadsModule hands these requests on to here.
 */
final class DeleteHandler extends IQHandler {
    static final String NAMESPACE = "urn:xmpp:http:upload:delete:0";
    private static final Logger Log = LoggerFactory.getLogger(DeleteHandler.class);
    private static final IQHandlerInfo INFO = new IQHandlerInfo("delete", NAMESPACE);

    interface Delete {
        /** Deletes the file ID of OWNER, a bare address. */
        Uploads.Deleted file(String owner, String id) throws SQLException, IOException;
    }

    private final Delete delete;
    private final String service;
    private final BooleanSupplier on;

    /** ON: without it the answer is that to a request the server does not know. */
    DeleteHandler(Delete delete, String service, BooleanSupplier on) {
        super("XEP-0363: deletion of uploaded files");
        this.delete = delete;
        this.service = service;
        this.on = on;
    }

    @Override
    public IQHandlerInfo getInfo() {
        return INFO;
    }

    @Override
    public IQ handleIQ(IQ iq) {
        if (iq.isResponse()) {
            return null;
        }
        IQ answer = IQ.createResultIQ(iq);
        answer.setFrom(new JID(service));
        PacketError error = iq.getType() != IQ.Type.set || !on.getAsBoolean() ? new PacketError(PacketError.Condition.service_unavailable)
            : answer(iq.getFrom().toBareJID(), iq.getChildElement());
        if (error != null) {
            answer.setChildElement(iq.getChildElement().createCopy());
            answer.setError(error);
        }
        return answer;
    }

    private PacketError answer(String owner, Element request) {
        String url = request.attributeValue("url");
        if (!request.getName().equals("delete") || !isUrl(url)) {
            return new PacketError(PacketError.Condition.bad_request, PacketError.Type.modify, "Not the URL of a file", "en");
        }
        // the file's name is random and nobody else's, so that and its owner say which it is
        String id = UploadsModule.id(url);
        try {
            return switch (id == null ? Uploads.Deleted.NONE : delete.file(owner, id)) {
                case DONE -> {
                    Log.info("The upload {} is deleted, as {} asked", id, owner);
                    yield null;
                }
                case NONE -> new PacketError(PacketError.Condition.item_not_found, PacketError.Type.cancel);
                case NOT_YOURS -> new PacketError(PacketError.Condition.forbidden, PacketError.Type.auth);
            };
        } catch (SQLException | IOException e) {
            Log.warn("The upload {} could not be deleted", id, e);
            return new PacketError(PacketError.Condition.internal_server_error, PacketError.Type.wait);
        }
    }

    private static boolean isUrl(String url) {
        try {
            URI uri = new URI(url == null ? "" : url);
            return uri.getHost() != null && ("https".equalsIgnoreCase(uri.getScheme()) || "http".equalsIgnoreCase(uri.getScheme()));
        } catch (URISyntaxException e) {
            return false;
        }
    }
}
