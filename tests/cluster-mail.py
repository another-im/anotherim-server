#!/usr/bin/env python3
"""The mail side of tests/cluster-parts.sh, against the mail server HOST.

  login HOST USER PASSWORD             yes, no or later, and the seconds it took
  send HOST FROM PASSWORD TO MARK N    N mails, one every two seconds: a line `took MARK-I` for each that the server took
  box HOST USER PASSWORD MARK          the marks in the mailbox, sorted, one line each
"""
import imaplib, re, smtplib, ssl, sys, time
from email.message import EmailMessage

tls = ssl.create_default_context()
tls.check_hostname, tls.verify_mode = False, ssl.CERT_NONE       # (the rig's certificate is its own)


def login(host, user, password):
    t = time.time()
    try:
        imaplib.IMAP4_SSL(host, 993, ssl_context=tls, timeout=30).login(user, password)
        said = "yes"
    except imaplib.IMAP4.error as e:
        said = "no" if "AUTHENTICATIONFAILED" in str(e) else "later"
    except OSError as e:
        said = f"later ({type(e).__name__})"
    print(said, round(time.time() - t))


def send(host, sender, password, to, mark, n):
    for i in range(int(n)):
        m = EmailMessage()
        m["From"], m["To"], m["Subject"] = sender, to, "in a cluster"
        m.set_content(f"{mark}-{i}.")
        for _ in range(20):     # as a mail program does: again until it is taken
            try:
                with smtplib.SMTP_SSL(host, 465, context=tls, timeout=20) as s:
                    s.login(sender, password)
                    s.send_message(m)
                print(f"took {mark}-{i}", flush=True)
                break
            except (OSError, smtplib.SMTPException) as e:
                print(f"not yet {mark}-{i}: {str(e)[:80]}", flush=True)
                time.sleep(3)
        time.sleep(2)


def box(host, user, password, mark):
    m = imaplib.IMAP4_SSL(host, 993, ssl_context=tls, timeout=30)
    m.login(user, password)
    m.select("INBOX", readonly=True)
    marks = []
    for i in m.search(None, "ALL")[1][0].split():
        marks += re.findall(rf"({re.escape(mark)}-\d+)\.", m.fetch(i, "(BODY.PEEK[TEXT])")[1][0][1].decode(errors="replace"))
    print("\n".join(sorted(marks)))


globals()[sys.argv[1]](*sys.argv[2:])
