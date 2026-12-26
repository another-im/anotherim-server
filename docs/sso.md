# One sign-on for chat, mail and files

With `AUTHENTICATION=keycloak` or `oidc` people sign in at an identity provider, and that one sign-in gives
them chat, the mailbox and Nextcloud. The provider is a **Keycloak of your own**
that comes with the deployment, or **the one your company has**: anything that
speaks OpenID Connect. It goes with ejabberd, Prosody and Openfire alike.

What a person does: open `https://sso.<domain>`, sign in, and copy the address and
the password shown there into their chat, mail and files programs. Any program
will do. The page is the same on the second device, and so is the password.

What you do: nothing for each person. The first visit makes the account. When
somebody leaves the company, their accounts are shut within minutes.

## What was seen working, and what was not

One sign-on is new in this release and off unless you turn it on.

Seen on a test deployment, on 25 and 26 December 2026:
- with our own Keycloak 26.8, on ejabberd, Prosody and Openfire: signing in, linking an account
  from before, a new password, shutting who leaves, the provider away, the
  mailbox, backup and restore, turning it off and on;
- **Nextcloud**, on the three servers: its button, its sessions ending when somebody leaves, and that nobody gets
  the files of who had an account before;
- on ejabberd alone: people from an OpenLDAP; Dex 2.45 as another provider, also with identifiers made
  of names; the limits of files and messages set at Keycloak; and the
  **mail server** that comes with `WITH_DELTAGRAM=yes`: when somebody leaves, an open mailbox is ended and nothing
  more is sent; a new password ends an open mailbox too, but **a connection open for sending goes on until it is
  closed** (after a lost device restart the mail server, which ends them all:
  `docker compose --env-file state/<domain>/compose.env restart mailhost`); and nobody is put out while the
  connector is away.

In a **cluster** of three ejabberd nodes on one host too: who is shut is out at each node, also at one that has lost
sight of the others; the connector takes another node when its own goes.

All of it on closed networks, without the internet.

**Not tried:**
- Active Directory, Entra ID, Google, and a Keycloak that is not ours;
- LDAP, another provider and the mail server with one sign-on on Prosody and Openfire;
- in a cluster: Nextcloud and mail with one sign-on, and separate machines.

## Turning it on: our own Keycloak

```sh
make env DOMAIN=<domain> IP=<address> AUTHENTICATION=keycloak
make dns DOMAIN=<domain> IP=<address>      # now with sso.<domain> and id.<domain>
make up  DOMAIN=<domain>                   # Keycloak's first start takes a minute or two
```

Pass both names to it from your TLS proxy. With nginx:

```nginx
server {
    listen 443 ssl;
    server_name sso.chat.example.org;
    # ssl_certificate ...
    location / {
        proxy_pass http://127.0.0.1:5447;
        proxy_set_header Host $host;
    }
}
server {
    listen 443 ssl;
    server_name id.chat.example.org;
    # ssl_certificate ...
    location / {
        proxy_pass http://127.0.0.1:5448;
        proxy_set_header Host $host;
        proxy_set_header X-Forwarded-For $remote_addr;
        proxy_set_header X-Forwarded-Proto https;
        proxy_set_header X-Forwarded-Port 443;
        proxy_buffer_size 16k;
        proxy_buffers 4 16k;
    }
    # the administrator's pages, from your own network alone
    location ~ ^/(admin|realms/master)/ {
        allow 10.0.0.0/8; allow 192.168.0.0/16; deny all;
        proxy_pass http://127.0.0.1:5448;
        proxy_set_header Host $host;
        proxy_set_header X-Forwarded-For $remote_addr;
        proxy_set_header X-Forwarded-Proto https;
        proxy_set_header X-Forwarded-Port 443;
    }
}
```

Then make the people: `https://id.<domain>/admin`, realm **main**, Users. The
administrator is `admin`, the password is in `state/<domain>/sso/admin-password`;
change it there after the first sign-in. The name you give a person is their
address: `ann` becomes `ann@<domain>`. (With `OIDC_NAME=email` tick "Email verified"
for each person too.) Everything else is Keycloak's default, and
second factors, password rules and the like are yours to set in the realm.

## With the company's LDAP or Active Directory

Our Keycloak reads the directory, and people sign in with the password they have:

```sh
make env DOMAIN=<domain> IP=<address> AUTHENTICATION=keycloak \
    LDAP_URL=ldaps://ad.example.com LDAP_KIND=ad \
    LDAP_BASE="OU=People,DC=example,DC=com" \
    LDAP_BIND="CN=reader,OU=Service,DC=example,DC=com" \
    LDAP_SECRET_FILE=/root/reader-password
```

- `LDAP_KIND=ad` takes the name from `sAMAccountName`; `other` (OpenLDAP and
  the like) from `uid`, of entries that are `inetOrgPerson`.
- The account in `LDAP_BIND` only needs to read. Nothing is ever written there.
- The connection is TLS always: `ldaps://`, or `ldap://` and then StartTLS. The
  directory's certificate is checked; with an authority of your own give
  `TLS_CA_BUNDLE=<its certificate>`.
- `LDAP_FILTER="(memberOf=CN=Chat,OU=Groups,DC=example,DC=com)"` lets in those
  it matches alone.
- Active Directory shuts who is disabled there. **A real Active Directory was not
  tried;** OpenLDAP was. OpenLDAP has no common word for
  "disabled": remove the entry, or give a filter that no longer matches it.
- Who is taken out of the directory is shut a minute later than the table below says:
  Keycloak remembers people for that long.
- **While the directory is away nobody is shut.** New sign-ins do not work then;
  every password people already have does.

## With the provider your company has

```sh
make env DOMAIN=<domain> IP=<address> AUTHENTICATION=oidc \
    OIDC_ISSUER=https://login.example.com/... \
    OIDC_CLIENT_ID=... OIDC_CLIENT_SECRET_FILE=/root/client-secret
```

For the administrator of the provider, whatever it is:

| | |
|---|---|
| what to make | a client (an "application") for a web server, confidential, with a secret |
| flow | authorization code, with PKCE (S256) |
| redirect address | `https://sso.<domain>/back`, this one alone |
| scopes | `openid profile offline_access`; `email` with `OIDC_NAME=email` |
| must give | a refresh token. Without one nobody could learn that a person has left, and the page refuses them |
| should do | heed `max_age`, and say `auth_time`: the page then shows the password only to who has signed in within the last five minutes. One that does not say when is taken at its word |
| gets from us | the issuer's address, the client's ID and secret |

**A provider that does not say who has left.** The standard's word for it is
`invalid_grant`. Dex (tested: 2.45.1) answers with an error instead, the same as
while its directory is away. So a person is shut too when, for a whole day, only
errors came about them while others were answered with a yes. An outage never
counts. With such a provider "within minutes" is "within a day"; `ctl.sh off`
shuts at once. **With one or two people it never happens by itself:** `make check`
says that somebody cannot be asked about, and `off` is yours to say. The day begins
anew when the connector starts: one that is restarted every day never shuts
anybody this way.

**Whoever has an account there gets one here** when `OIDC_ALLOW` is not given. At a
provider where anybody can make an account that is the whole world.

**None of the three below was tried with the real service**: not a Keycloak that is
not ours, not Entra ID, not Google. Whether they heed `max_age` was not tried either;
the connector's log says so when one does not. They are from the
providers' public documentation of December 2026. Tried in the tests: Keycloak
26.8 and one more provider ([tests.md](tests.md)).

- **Keycloak.** Clients, Create client, OpenID Connect; "Client authentication"
  on, "Standard flow" alone. `OIDC_ISSUER=https://<host>/realms/<realm>`. For
  `OIDC_ALLOW=groups=...` add a mapper "Group Membership" named `groups`, "Full group
  path" off, "Add to ID token" on.
- **Microsoft Entra ID.** App registrations, New registration, "this
  organizational directory only", platform Web. The secret is under Certificates
  & secrets, and it runs out: note the day. `OIDC_ISSUER=https://login.microsoftonline.com/<tenant ID>/v2.0`,
  with the ID and never `common`. Under Token configuration add the claim `groups` or
  define app roles; then `OIDC_ALLOW=roles=<role>` or `groups=<the group's ID>`. A person
  is shut when their refresh token is refused: after "Revoke sessions", or once
  the account is disabled. Keep `OIDC_NAME=preferred_username`: Entra does not say
  whether an e-mail address is verified, and such a one is refused here.
- **Google Workspace.** Cloud Console, Credentials, OAuth client ID, "Web
  application", the consent screen "Internal". `OIDC_ISSUER=https://accounts.google.com`,
  `OIDC_NAME=email`, and `OIDC_ALLOW=hd=<your Workspace domain>`, which is required: everybody
  has an account at Google. Google asks for consent at each visit to the page.

## Settings

| setting of `make env` | what it does | default |
|---|---|---|
| `AUTHENTICATION` | `keycloak` or `oidc`; `local`: without one sign-on, each account has a password of its own | `local` |
| `OIDC_ISSUER`, `OIDC_CLIENT_ID`, `OIDC_CLIENT_SECRET_FILE` | with `oidc`: the provider, to the letter as it calls itself; our client there; a file with its secret, copied once | required |
| `OIDC_ALLOW` | who may sign in: `claim=value`, several with commas, one of which must hold. `groups=chat` | whoever the provider lets in |
| `OIDC_NAME` | the claim an address is proposed from; `email` takes the part before the @, and only of an address the provider calls verified (`email_verified`). So does `OIDC_ALLOW=email=...` | `preferred_username` |
| `LDAP_URL`, `LDAP_KIND`, `LDAP_BASE`, `LDAP_BIND`, `LDAP_SECRET_FILE`, `LDAP_FILTER` | with `keycloak`: the directory, above. `LDAP_URL=` takes it away | none |
| `TLS_CA_BUNDLE` | the certificate of your own authority, for the provider or the directory; it goes for the other parts too ([settings.md](settings.md)) | the public ones |
| `OIDC_QUOTA` | with `oidc`, `yes`: the provider says how much an account may keep ([below](#how-much-each-may-keep)) | `no` |
| `SSO_PORT`, `KEYCLOAK_PORT` | the ports on the host's loopback, for your proxy | 5447, 5448 |

`make check` looks at both names, at the provider and what it calls itself, at the
connector, and says when everybody was last asked about.

## Who has which account

A person is the identifier the provider gives them (`sub`), and nothing else. The
name there only proposes the address, once.

- **Renamed at the provider:** the address stays as it is. (Our own Keycloak renames
  nobody until "Edit username" is on in the realm's Login settings.)
- **Two people with one name:** the second is refused and shown their identifier.
- **A name that people can change themselves at the provider is first come, first
  served:** whoever calls themselves `director` there first is `director@<domain>`
  here. Take a claim that only the company sets.
- **An account that was there before:** the page sends a code to it in chat, and
  who can read it there has shown that the account is theirs. It then gets the
  password of the page, and its devices ask for it.
- **Deleted and made anew at the provider:** a new identifier, so a stranger.
- **An account you deleted on the server:** `forget` it as well, or the page goes on
  showing its address. Shut the person at the provider first: their next visit
  makes the account anew.
- Names that are reserved ([accounts.md](accounts.md)), and those with other
  characters than a to z, digits and `. _ -`, are refused.

You decide the rest:

```sh
components/sso/ctl.sh <domain> list             # who has which account, open or shut, and their identifier
components/sso/ctl.sh <domain> link ann <ID>    # the account ann is this person's: another password at once
components/sso/ctl.sh <domain> forget ann       # it is nobody's; the account stays as it is, open too
components/sso/ctl.sh <domain> off ann          # shut now, whatever the provider says; `on ann` takes it back
components/sso/ctl.sh <domain> check            # ask the provider about everybody now
components/sso/ctl.sh <domain> new-key          # the key has leaked: all passwords anew
```

**`forget` alone shuts nobody out:** whoever has the account's password still gets
in. To shut it, `off` first. To give it to another person, `forget` and then `link`:
the former holder is out at once, and the new one has it at their first visit, open,
with everything in it.

## How much each may keep

`./quota.sh <domain> set ann files 5G` works for these accounts as for any
([accounts.md](accounts.md#the-quotas)). Or the provider says it, for a person or
a group, and then it holds for chat, and for the files and the mail that go by
the same limits:

- **Our own Keycloak:** Users, the person, "Files: limit" and "Messages: limit"; or
  Groups, the group, Attributes, `quota_files` and `quota_messages`. A size such as
  `500M`, `5G` or `unlimited`. Only the administrator sees and changes them.
- **Another provider:** `OIDC_QUOTA=yes` at `make env`, and two claims of these names in
  the ID token. Before that they are not heeded: at some providers people can write
  such a value into their own account. Make sure that yours is not one.
- Of several values, a person's own and those of all their groups, **the largest
  holds**. For less take the person out of the group.
- It comes with the sign-in, and to people who are there within five minutes.
- `quota.sh` then refuses to set another and says where the number comes from.
  Without the claim nothing is touched; one that goes away leaves the last limit,
  which is `quota.sh`'s again.
- **A lower limit of messages deletes nothing at once.** When the account keeps
  more, the old limit stays, and `make check` and the connector's log say so, with
  the line that sets it all the same: `./quota.sh <domain> set ann messages 64M --yes`.
  It is tried again every hour, and set without another word once the account keeps
  less. **A limit that is set trims from then on:** each hour the oldest messages
  past it go, as with `quota.sh`.
- A word that is no size is ignored, and named there too.
- With ejabberd. Prosody and Openfire do not take it from the provider yet.

## When somebody leaves

Disable the person at the provider. It is asked about everybody every five minutes.

| | shut after at most |
|---|---|
| chat, with every device that is signed in | 5 minutes |
| mail (`WITH_DELTAGRAM=yes`), also a program that is connected | 7 minutes; it asks every minute who is shut |
| files (Nextcloud), browsers and devices too | 10 minutes |

- The account is shut, not deleted: its messages and files stay. Deleting is
  yours ([accounts.md](accounts.md)).
- Let back in at the provider, the person is let in here by itself, with the same
  password.
- **Shut by mistake?** Nothing is lost. The person signs in on
  `https://sso.<domain>` once more, and the account is open again with its messages,
  contacts and password. Or you open it: `components/sso/ctl.sh <domain> on ann`.
  That holds unless the provider says no again at the next question. `list` says
  why somebody is shut, and the connector's log has the words.
- **When more than half are refused within an hour nobody more is shut**, since that
  is more often a fault of the provider's. `make check` says so. If it is so, `ctl.sh
  <domain> believe` shuts them.

**A name given to somebody else.** When a person is deleted at the provider and another gets the same name,
they are two persons here, for each has an identifier of their own (`sub`). The new one does not get the account:
the page shows them an identifier, and you decide (`forget`, then `link`). Then they have the chat account, and not
the files in Nextcloud: those are refused until you say `components/nextcloud/ctl.sh <domain> same <name>`, when it is the
same person after all, or `delete`, which removes them for good. `link` reminds you of it. So it is too with an account
from before one sign-on whose owner never came to the page.
- **Our own Keycloak**, also with LDAP: so it is; from a directory it takes `entryUUID`, or Active Directory's
  `objectGUID`.
- **Another provider** must do the same. Some make the identifier of the name ("bob"), and nobody can tell the
  second bob from the first. When the connector sees that, its log says so at the first sign-in, and an account that
  was shut there, or refused, is closed to whoever comes by the name until you open it (`on`; the person then signs in
  on the page once, and is not asked about before that). It cannot see a name that was given away within five minutes, nor an
  identifier made of something else that is given away, such as a number. Ask whoever runs the provider for a lasting one.
  When such a provider refuses everybody at once by a fault of its own (a Dex that lost its sessions), chat goes on, and
  each of them needs an `on`: `list` names them.

## What to know

- **One password a person.** It is long and random, good for chat, mail and files,
  and not the company's. When a device is lost the person makes a new one on the
  page and enters it on each of the others.
- With one sign-on nobody registers, invites or changes a password in a program:
  that would be a way round the company. `REGISTRATION` is `closed` and
  `INVITES_ENABLED` 0 of themselves; `make env` refuses anything else beside it, and
  `./invite.sh` makes no links. Accounts you make by hand
  ([accounts.md](accounts.md)) work on, and so do the rooms' guests.
- **`state/<domain>/sso/key` is everybody's password.** Whoever has it and the
  volume `sso` can work them all out. The same goes for every backup. If either
  got into other hands: `ctl.sh <domain> new-key`, and a new secret for the client.
- The connector may make and shut any account. It runs without rights on the host,
  its files are read-only, and only the web page can be reached from outside.
- The administrator of the chat server is not made by the provider, on purpose.
- **Away:** without the provider nobody new comes in and nobody is shut; without
  the connector the same. Chat, mail and files go on with the passwords people have.
- **Without the internet, in a company's own network,** all of it works with
  `AUTHENTICATION=keycloak`. With `oidc` it needs the provider and nothing else.
- Web mail asks for the password of the page; only Nextcloud's page has the
  button of the company's sign-in.
- In a cluster it runs on one host ([cluster.md](cluster.md)). With several `DOMAINS` only the first domain's
  accounts come from the provider, and registration is off on all of them.

## Backup

[The server's backup](update-backup.md) takes all of it: the volume `sso` (who has
which account), Keycloak's database `keycloak-db` with its people, and the key in
`state/`. The volume `sso` and the key are worth nothing without each other.
Restoring the volumes is on that page too; put `sso` and the server's database back
from the same backup. Whom the provider has refused since then is shut again when
the connector next asks. What you did since is not in it: say `off`, `forget` and `link`
once more. **Never put `sso` back alone:** an account you have given to somebody
else since would be the former person's again.

If the volume `sso` is lost, nobody loses an account, and nobody who is shut comes in: chat goes on with the
passwords there are, and each person links their account once more by the code in chat. In Nextcloud they have
their files as before, for they are the same person at the provider. (Not where its identifiers are made of names:
there it takes `components/nextcloud/ctl.sh <domain> same <name>`.) Who is shut gets no code: for them it is `link`.

## Another provider

At another provider each person has another identifier, so everybody is a stranger
there. `make env` refuses the change until you add `SSO_OTHER_PROVIDER=yes`. Then each
person signs in once and links their account by the code in chat, or you `forget`
and `link` them. Until then their accounts go on with the password they have, and
**nobody asks whether they have left**: `make check` says how many those are, `ctl.sh
list` who, and `off` shuts one. An account that was shut goes to nobody by a code.

## Turning it off

```sh
make env DOMAIN=<domain> IP=<address> AUTHENTICATION=local
make up  DOMAIN=<domain>
```

Accounts and passwords stay as they are, those that are shut stay shut, and people
change their passwords in their programs again. Nobody is shut any more when they
leave. Registration stays closed until you say otherwise, for instance
`REGISTRATION=restricted INVITES_ENABLED=yes` ([accounts.md](accounts.md#who-may-register)).

`AUTHENTICATION=keycloak` or `oidc` brings everything back. Everybody is asked
about once more, and who has left meanwhile is shut.
Who changed their password in a program meanwhile finds the old one on the page:
"Make a new password" there puts it right.

**With Nextcloud, before that:** let people sign in there once with their address and password. Who has only used the
button until then cannot be told by a password, and is refused; it then takes
`components/nextcloud/ctl.sh <domain> same <name>` for each.
