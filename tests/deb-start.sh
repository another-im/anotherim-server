#!/bin/bash
# deb-start.sh PACKAGE...: in a Debian container, ProcessOne's ejabberd from
# its .deb (/debs/ejabberd_*.deb) with ejabberd-PACKAGE_*.deb of ours on it,
# as its owner would add them, on /conf.yml; then in the foreground. A
# restart of the container finds it installed. /certs-ro, when it is there,
# holds the certificates (/opt/ejabberd/conf/certs/ in the configuration).
set -e
if [ ! -d /opt/ejabberd-26.12 ]; then
    mkdir /certs; [ ! -d /certs-ro ] || cp /certs-ro/*.pem /certs/
    # no systemd here: the package's scripts call it
    printf '#!/bin/sh\n' | tee /usr/bin/systemctl >/usr/local/bin/deb-systemd-invoke
    chmod 755 /usr/bin/systemctl /usr/local/bin/deb-systemd-invoke
    id ejabberd >/dev/null 2>&1 || useradd -r -d /opt/ejabberd ejabberd
    cd /debs
    dpkg --force-depends -i ejabberd_*.deb
    for p; do dpkg -i ejabberd-"$p"_*.deb; done
    chown -R ejabberd /certs
    sed 's|/opt/ejabberd/conf/certs/|/certs/|' /conf.yml >/opt/ejabberd/conf/ejabberd.yml
fi
cd /
exec setpriv --reuid ejabberd --regid "$(id -g ejabberd)" --init-groups env HOME=/opt/ejabberd \
    /opt/ejabberd-26.12/bin/ejabberdctl foreground
