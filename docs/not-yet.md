# Not yet: telephone calls, Delta Chat, Matrix

They come with the next release. Leave their switches alone until then.

## Telephone calls (SIP)

People will call ordinary numbers from their XMPP app and be called on one, over
a telephone company of your choice.

- One switch, `SIP=1|0`. `make env` answers `SIP=1` with "not available yet".
- [FreeSWITCH](https://signalwire.com/freeswitch) will run beside the server as the
  component `sip.<domain>`. A number is the address `+37251234567@sip.<domain>`.
- **Nobody may call out until you allow it**, person by person: with which
  number, to which countries, how many minutes a day.
- Such a call is encrypted as far as your server and not end to end.

## Delta Chat and Matrix

Neither gateway is in this release. `make env` answers `DELTAGRAM=1`,
`MATRIGRAM=1` and the words `imap` and `matrix` of `PROTOCOLS` with "not
available yet", unless you name an image of your own (`DELTAGRAM_IMAGE=`,
`MATRIGRAM_IMAGE=`). Without them no mail runs and no Matrix server is
reachable.
