# xmppcheck, as deltagram has it

The program that asks the XMPP server whether an address and a password are
right (SASL on the client port over TLS; a resource is bound with `-marks` alone), and bounds the
guessing by the asker's address before the server is asked. It is written in
[deltagram](https://dev.another.im/another-im/deltagram) for the mail
server's sign-in. `cmd/xmppcheck` and `internal/xmppauth` are its
`engine/cmd/xmppcheck` and `engine/internal/xmppauth` at 4f04950 (on fix/xmppcheck-mark),
under deltagram's licence, GPL-3.0. **Change nothing here:** change it there and
copy both directories anew. `go.mod` is cut to the two modules they need.
