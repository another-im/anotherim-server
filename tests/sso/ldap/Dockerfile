# OpenLDAP for tests/sso.sh, from Alpine: people and a reader in memory of
# the container, TLS by the rig's certificate.
FROM docker.io/library/alpine:latest
RUN apk add --no-cache openldap openldap-back-mdb openldap-clients
COPY slapd.conf people.ldif /etc/rig-ldap/
COPY start.sh /start.sh
CMD ["sh", "/start.sh"]
