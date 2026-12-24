/*
 * Copyright (C) 2026 Paavel A.
 *
 * Licensed under the GNU General Public License, version 3 (the "License");
 * you may not use this file except in compliance with the License.
 * You may obtain a copy of the License at
 *
 *     https://www.gnu.org/licenses/gpl-3.0.txt
 *
 * Unless required by applicable law or agreed to in writing, software
 * distributed under the License is distributed on an "AS IS" BASIS,
 * WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
 * See the License for the specific language governing permissions and
 * limitations under the License.
 */
package im.another.openfire.server.register;

import org.dom4j.Element;
import org.jivesoftware.openfire.XMPPServer;
import org.jivesoftware.openfire.commands.AdHocCommand;
import org.jivesoftware.openfire.commands.SessionData;
import org.jivesoftware.openfire.user.UserManager;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.xmpp.forms.DataForm;
import org.xmpp.forms.FormField;
import org.xmpp.packet.JID;

import java.sql.SQLException;
import java.time.Instant;
import java.util.List;
import java.util.Map;

/**
 * XEP-0401's two commands, for this server's accounts alone. invite: a contact's invitation. create-account: an
 * account's; an administrator fills a form first (the username, whether the two become contacts), anyone else gets
 * his at once: Openfire keeps a command that waits for its form until the form comes, which for everyone would be a
 * table anyone can grow.
 */
class InviteCommand extends AdHocCommand {
    static final String INVITE = "urn:xmpp:invite#invite";
    static final String CREATE_ACCOUNT = "urn:xmpp:invite#create-account";
    private static final String INVITATION = "urn:xmpp:invite#invitation";
    private static final Logger Log = LoggerFactory.getLogger(InviteCommand.class);

    private final String code;
    private final Invites invites;
    private final Accounts accounts;

    InviteCommand(String code, Invites invites, Accounts accounts) {
        this.code = code;
        this.invites = invites;
        this.accounts = accounts;
        setLabel(getDefaultLabel());
    }

    @Override
    public String getCode() {
        return code;
    }

    @Override
    public String getDefaultLabel() {
        return INVITE.equals(code) ? "Invite User" : "Create Account";
    }

    @Override
    public boolean hasPermission(JID requester) {
        return requester != null && requester.getNode() != null && XMPPServer.getInstance().isLocal(requester)
            && UserManager.getInstance().isRegisteredUser(requester, false)
            && (INVITE.equals(code) || invites.mayInviteAccounts(requester.getNode()));
    }

    @Override
    public int getMaxStages(SessionData data) {
        return CREATE_ACCOUNT.equals(code) && accounts.isAdmin(data.getOwner().getNode()) ? 1 : 0;
    }

    @Override
    public void execute(SessionData data, Element command) {
        String inviter = data.getOwner().getNode();
        try {
            Map<String, List<String>> form = data.getData();
            String accountName = accountName(first(form, "username"));
            boolean contact = List.of("1", "true").contains(String.valueOf(first(form, "roster-subscription")));
            Invites.Kind kind = INVITE.equals(code) ? Invites.Kind.CONTACT
                : contact ? Invites.Kind.ACCOUNT_AND_CONTACT : Invites.Kind.ACCOUNT;
            long expires = Invites.now() + Invites.lifetime();
            String token = invites.create(kind, inviter, accountName);
            String domain = accounts.domain().getDomain();
            command.add(result(Invites.uri(kind, token, domain, inviter, accountName, invites.mayInviteAccounts(inviter)), expires));
            Log.info("{} made an invitation ({})", inviter, kind);
        } catch (Invites.RefusedException e) {
            note(command, e.getMessage());
        } catch (SQLException | RuntimeException e) {
            Log.error("An invitation of {} could not be made", inviter, e);
            note(command, "The invitation could not be made");
        }
    }

    private String accountName(String name) throws Invites.RefusedException, SQLException {
        if (name == null || name.isBlank()) {
            return null;
        }
        String node;
        try {
            node = JID.nodeprep(name.trim());
        } catch (IllegalArgumentException e) {
            throw new Invites.RefusedException("Username invalid");
        }
        if (node == null || node.isEmpty() || node.length() > 64 || accounts.guestName(node)) {
            throw new Invites.RefusedException("Username invalid");
        }
        if (accounts.exists(node) || accounts.tombstoned(node)) {
            throw new Invites.RefusedException("User already exists");
        }
        return node;
    }

    static Element result(String uri, long expires) {
        DataForm form = new DataForm(DataForm.Type.result);
        field(form, "FORM_TYPE", FormField.Type.hidden, null, INVITATION);
        field(form, "uri", FormField.Type.text_single, "Invite URI", uri);
        field(form, "expire", FormField.Type.text_single, "Invite token valid until", Instant.ofEpochSecond(expires).toString());
        return form.getElement();
    }

    private static void field(DataForm form, String var, FormField.Type type, String label, String value) {
        FormField field = form.addField();
        field.setVariable(var);
        field.setType(type);
        field.setLabel(label);
        if (value != null) {
            field.addValue(value);
        }
    }

    private static void note(Element command, String text) {
        command.addElement("note").addAttribute("type", "error").setText(text);
    }

    private static String first(Map<String, List<String>> form, String name) {
        List<String> values = form.get(name);
        return values == null || values.isEmpty() ? null : values.get(0);
    }

    @Override
    protected void addStageInformation(SessionData data, Element command) {
        DataForm form = new DataForm(DataForm.Type.form);
        form.setTitle("Account Creation Invite");
        field(form, "username", FormField.Type.text_single, "Username", null);
        field(form, "roster-subscription", FormField.Type.boolean_type, "Roster Subscription", null);
        command.add(form.getElement());
    }

    @Override
    protected List<Action> getActions(SessionData data) {
        return List.of(Action.complete);
    }

    @Override
    protected Action getExecuteAction(SessionData data) {
        return Action.complete;
    }
}
