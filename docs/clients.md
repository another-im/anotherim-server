# Dino, Conversations and Psi

What people meet who use only these three on your server. Tried on 25 December
2026 with Dino 0.5.1, Conversations 2.21.5 and Psi 2.1, by hand, on a deployment as
`make env` makes it. "Theirs": the program's own doing, on any server.

## Getting in

| | Dino | Conversations | Psi |
|---|---|---|---|
| registration with `captcha` in `REGISTRATION_VIA` ([accounts.md](accounts.md#who-may-register)) | a link to the server's page; its answer goes into the form | no: "Registration failed" | as Dino; tried on ejabberd alone |
| the same with [`CAPTCHA_ENABLED=image`](accounts.md#the-captcha) | not tried | yes: it shows the picture and takes the text (2.21.5, on ejabberd) | not tried |
| an [invitation](accounts.md#an-invitation) | nothing happens | yes | nothing happens |
| a self-signed certificate | no | asks | asks |
| a new password, by the person | yes | [only right after adding the account](accounts.md#logging-in) | yes |

Dino 0.5.1 registers so on all three servers, and Conversations with an invitation. With
202612.2 Dino could not on Openfire and Prosody.

## What works

On all three servers: contacts and messages between Psi and Dino and between Psi and
Conversations, OMEMO one to one, a picture from Dino to Psi, a room of all three and
its history, the room after a restart of the server, history on a second device.
Messages between Dino and Conversations were tried in rooms.

On all three an audio call between two Dinos through the server's relay, on networks
that do not reach each other. One call of four had sound one way only; the next was
whole.

## What does not, and what helps

- **Conversations: the first message of a new account can be missing**, on ejabberd.
  When somebody has never received a message and the first one comes while the app is
  off, the app does not show it. It is in the server's archive, and later messages
  come. Write to a new person while the app is open. ejabberd without our settings does
  the same. On Prosody and Openfire it is shown.
- **Two programs on one account**, one of which never reads the archive. What came while
  both were off goes to the first that signs in: from the archive, if it reads that, and
  then the other does not get it. So on ejabberd and Prosody. All three programs here read it.
- **A restart of Prosody can put people out of their rooms**; a stock Prosody does it
  too. Dino enters again by itself within about three minutes, and what it sends
  before that is refused. Psi says "You have been removed from the room due to
  technical problem": enter the room again.
- **Psi: calls.** Its media plugin is off when it is installed (Options, Plugins).
  While it is off, Psi can answer a call with "busy", and that ends the call for the
  person's other devices too. Theirs.
- **Dino: calls between two private networks.** It uses no relay with a private
  address, and the server's relay serves no private addresses. Inside one local
  network calls go directly.
- **Psi: private rooms with OMEMO.** It reads and cannot write
  ([rooms.md](rooms.md)). Theirs.
- **Psi: the lock.** A chat opened from a notice may answer unencrypted: look at the
  lock before the first answer. Psi asks to approve each new device before it sends.
  Theirs.
- **Dino: a message taken back** stays to be seen. Theirs.
- **Files past the limit of an account.** Conversations shows the server's reason on a
  long press; Dino says only "File transfer failed"; Psi says nothing and offers the
  file from its own computer.

## Not tried

Voice messages, video, calls with Conversations or Psi, pushes to Conversations (its
own push service is on the internet), a change of network, contacts on another
server, and newer or older versions of the three.
