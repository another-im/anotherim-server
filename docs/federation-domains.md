# Federation and more domains

## Which servers yours talks to

```sh
make env DOMAIN=<domain> IP=<address> FEDERATION_DOMAINS="friend.example.org other.example.net"
make up  DOMAIN=<domain>
```

| | the server talks to | ejabberd | Prosody | Openfire |
|---|---|---|---|---|
| the default | every server | yes | yes | yes |
| `ENABLE_FEDERATION=no` | none | yes | yes | no |
| `FEDERATION_DOMAINS`, by spaces or commas | those domains and their subdomains, both ways | yes | no | no |

- Naming domains turns federation on. They are kept while it is off. `FEDERATION_DOMAINS=`
  with nothing in it is everybody again.
- `make env` refuses what a server cannot do.
- The deployment's own names (`conference.`, `push.`) always work among
  its users.
- The Matrix gateway to come needs `ENABLE_FEDERATION=yes`, unless `ENABLE_MATRIX_FEDERATION=yes`
  says that it may federate all the same.
- Port 5269 stays published with `ENABLE_FEDERATION=no`. ejabberd answers there and refuses;
  Prosody does not listen.
- Prosody needs a valid certificate of the other server. ejabberd also takes
  dialback.
- An older image does not know the setting and would talk to everybody. `make
  up` asks the image first and does not start such a one.

## More domains on one server (ejabberd alone)

```sh
make env DOMAINS=a.example.org,b.example.org,c.example.net IP=<address>
make dns DOMAIN=a.example.org IP=<address>     # a zone for each: state/a.example.org/dns.<other>.zone
make up  DOMAIN=a.example.org
```

`DOMAINS` stands in place of `DOMAIN`, and the first is the main one: `DOMAIN` in
every other command. It is always the whole list. Without it `make env` keeps the
domains there are.

The certificate must name each domain and its `conference.`. With `TLS_CERTS=acme`
enter every domain's records first: one name that fails, fails the order.

| each domain has its own | the first domain's, for all |
|---|---|
| accounts and registration | the state directory, the database |
| rooms, `conference.<each>` | the administrator: `admin@<first>` alone |
| upload directory, at `https://upload.<first>/files/<that domain>/` | `upload.<first>`, one name and one proxy |
| | push, `push.<first>` |
| | guests, `ENABLE_FEDERATION` |
| | the Telegram gateway: only the first domain's users can use it |

`admin@` of another domain is an ordinary account that no client can register.

You may add a domain at any time: give the list with it. Taking one out is fixed
once started: its accounts would stay in the database, out of reach. The list
without it and `CONVERTED=yes` do it all the same.

**With `WITH_MUX=yes`** each domain gets a MUX of its own at `conference.<domain>`,
with its own volume `mux-<domain, dots as dashes>`. Back those up too. Voice and
guests are at the first domain's alone. `ROOMS_DOMAINS="a.example.org
b.example.org"` names the domains that have rooms; the first always has. People
of a domain left out make their rooms at the first domain's MUX. This was run
with two domains, not in a cluster; there it is refused.
