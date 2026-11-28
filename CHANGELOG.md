# Changelog

## Unreleased

- The proof of work solved in a web browser (`ejabberd-captcha-pow-web.patch`, in `ejabberd-patch-captcha-pow` and the image): a client that cannot compute `captcha_pow` in band opens the challenge's page `/captcha/<id>` (linked from the message's body and OOB and from the challenge's and the registration form's instructions), where the page's script solves it and shows the answer to paste into the client's field, or sends it for a room join or a stranger's subscription request; `mod_register_web` with `captcha_pow` alone registers through the same proof of work (before, it registered with no CAPTCHA at all). The image serves `/captcha` on 5443.
