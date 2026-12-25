# ejabberd: patches, modules, packages

The image is ejabberd 26.12, built from source, with 17 patches and seven
modules of ours. The same patches and modules come as packages for ProcessOne's
`.deb` of 26.12, for a server you keep yourself.

## Our modules

| module | what it does | package |
|---|---|---|
| `mod_apush` | what a phone is rung for, sealed to it | `ejabberd-mod-apush` |
| `mod_account_quota` | 128 MiB of messages an account, 1 GiB of files, or its own limits | `ejabberd-mod-account-quota` |
| `mod_message_bounds` | a limit on the size and structure of a message | `ejabberd-mod-message-bounds` |
| `mod_client_access` | the user's devices, listed and ended (XEP-0494) | `ejabberd-mod-client-access` |
| `mod_guests` | what an anonymous guest may do | `ejabberd-mod-guests` |
| `mod_tombstones` | a deleted name is never registered again | `ejabberd-mod-tombstones` |
| `mod_megolm` | one-time keys for Megolm channels | `ejabberd-mod-megolm` |

## On an ejabberd of your own

For ProcessOne's 26.12-1 on Debian 13, amd64. No module needs our image or our
patches. `make module-deb` builds the packages into `dist/`.

1. `apt-get install ./ejabberd-mod-apush_*.deb`, or others. Nothing changes yet.
2. Add the module's lines to `/opt/ejabberd/conf/ejabberd.yml`. They are in
   `/usr/share/doc/<package>/README`. Install first: ejabberd does not start
   with a module it cannot find.
3. `systemctl restart ejabberd`. A new module needs a restart; later changes of
   its options take `ejabberdctl reload_config`.

`mod_apush` also needs [apushd](https://dev.another.im/another-im/apushd) with
the keys of your app, or a public push server. Your own is a component in
`ejabberd.yml`:

```yaml
listen:
  -
    port: 5347
    ip: "127.0.0.1"
    module: ejabberd_service
    hosts:
      push.example.org:
        password: "<componentKey of apushd's settings.json>"
```

Without apushd everything else works. The log then says "Push of a message
through push.example.org held", and the latest of each chat goes out if apushd
comes within two minutes.

**To remove a module**, take its lines out of `ejabberd.yml`, restart, then
`apt-get remove`. In the other order the next start fails. Its tables stay in
the database.

`ejabberd-patch-captcha-pow` has the patches below. It puts patched files in
place of the release's, and removing it puts those back. Each package fits
26.12-1 alone; for a newer ejabberd install all new ones in one `apt-get
install`.

## A newer set of our packages, on 26.12

> **First, if `dpkg-query -W ejabberd-mod-matrix-gw` finds the Matrix gateway:**
> it has no new versions, and it does not go with a newer
> `ejabberd-mod-megolm`. Take `mod_matrix_gw` and its listener out of
> `ejabberd.yml` and its `-pa` out of `ejabberdctl.cfg`,
> `systemctl restart ejabberd`, then `apt-get remove ejabberd-mod-matrix-gw`. In
> the other order the next start fails: ejabberd's own module of that name does
> not know our options. `dpkg -i` does not remove it, and apt then refuses every
> install until `apt-get --fix-broken install`, which does. Its table and its
> key stay.

Keep the packages you have: they are the way back.

```sh
apt-get install -s ./ejabberd-*.deb     # says what it would do: nothing removed, nothing downgraded
systemctl stop ejabberd
apt-get install ./ejabberd-*.deb
systemctl start ejabberd
```

**Back**: the same with the old packages and `--allow-downgrades`.

## From 26.09 to 26.12 with packages

`make test-deb-upgrade` runs these steps and the way back.

1. Back up the database (`pg_dump -Fc -d ejabberd -f ejabberd-26.09.dump`) and
   `/opt/ejabberd/conf`. After step 2 also `/opt/ejabberd/database`.
2. `systemctl stop ejabberd`, `systemctl mask ejabberd`, and
   `/opt/ejabberd-26.09/erts-*/bin/epmd -kill`. Without the mask the package
   starts the server before our packages are in.
3. In `ejabberd.yml` take out `anonymous_username`. The ACLs `anonymous` and
   `guest_names` must match `^[0-9]{16,}$`.
4. Take the Matrix gateway, if you have it, out of both files (the box above). In
   `ejabberdctl.cfg`, where `ERLANG_NODE` is not `ejabberd@localhost`, set
   `INET_DIST_INTERFACE` and `ERL_EPMD_ADDRESS` to the address of its host name.
5. All packages in one run:

   ```sh
   apt-get install -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold \
       ./ejabberd_26.12-1_amd64.deb ./ejabberd-*.deb
   ```

6. In `ejabberd.yml`, under `mod_invites`: `captcha_if_inviter_invited: true`.
   While you may want to go back, and `default_db` is `sql`: `db_type: mnesia`
   under `mod_client_access`, or the list of remembered clients is empty after
   a rollback.
7. `systemctl unmask ejabberd`, `systemctl start ejabberd`.

**Back to 26.09**: stop and mask; the old packages with `--allow-downgrades`;
the two files as they were; `psql -d ejabberd -f
ejabberd/sql/migrate/muc-rollback-26.09.sql`, without which rooms crash; unmask
and start. The backup is the surer way.

**Never `apt remove ejabberd`**: its script deletes the user and the cookie.

What changes: rooms' occupant ids (XEP-0421) are new, once. Guests are named by
digits. `oauth_issue_token`, `add_rosteritem`, `delete_rosteritem`,
`create_room`, `create_room_with_opts`, `get_room_affiliation`,
`user_sessions_info` and `connected_users_info` take or give other arguments;
`ejabberdctl --version 3 <command>` gives the old ones.

**A cluster without our image**: each node makes its own
`ejabberd.shared_key.txt` in the mnesia directory at its first start on 26.12.
Give all nodes the same file, or answers between them are dropped.

## The patches

They are in `ejabberd/patches/`. Each one's head says what it changes and why;
the file `series` gives their order and their pull request upstream. The aim is
none: a patch goes when a release has it. All but
`captcha-cluster`, `http-upload-slot-timeout`, `http-upload-delete` and
`privilege-nodes` are offered.

- CAPTCHA and proof of work: `captcha-pow-web` (solved in a web page),
  `invite-preauth-captcha` (not asked with an invitation),
  `muc-captcha-subscribe-grace`, `muc-captcha-retry`, `muc-captcha-pass-bound`,
  `register-web-host`, `captcha-cluster` (answered on another node)
- blocking: `blocking-error`, `blocked-not-archived`
- rooms: `muc-membersonly` (holds no non-member), `muc-admin-affiliations`
- sessions: `sm-replaced-wait` (resuming no longer waits a second)
- a cluster: `http-upload-cluster-slot`, `sql-schema-lock`
- uploads: `http-upload-slot-timeout` (an upload begins within 10 minutes of its
  slot, not 5 hours: the quota counts a slot for as long), `http-upload-delete`
  (who uploaded a file deletes it, as proposed in xsf/xeps 1584)
- gateways: `privilege-nodes` (`mod_privilege` can name the PEP nodes a
  component may use, `nodes`, in place of all of them). The image's Telegram
  gateway gets the bookmarks, the Delta Chat one also the OpenPGP public keys.
  Neither can change OMEMO device lists, nor send a made-up notice of a change
  as a user; with a grant of all of pubsub, or none of single nodes, a component
  can send such notices. In an `ejabberd.yml` of your own
  nothing changes until you write it so. After such a change the gateway has to
  connect anew: `reload_config` alone leaves it the rights it had.

**A newer ejabberd release**: in `ejabberd/Dockerfile` set `EJABBERD_VERSION`
and `EJABBERD_SRC_SHA256`; in `ejabberd/deb.Dockerfile` `EJABBERD_VERSION`, the
two URLs and their SHA-256; in `ejabberd/module-deb.sh` `ejabberd_version` and
`release_dir`; and drop the patches it has.
