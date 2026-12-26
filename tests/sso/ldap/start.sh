set -eu
cp /rig/ldap.pem /rig/ldap.key /tmp/
if [ ! -d /tmp/db ]; then
    mkdir /tmp/db
    slapadd -f /etc/rig-ldap/slapd.conf -l /etc/rig-ldap/people.ldif
fi
exec slapd -d 0 -f /etc/rig-ldap/slapd.conf -h "ldap:/// ldaps:///"
