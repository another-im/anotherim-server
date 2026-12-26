#!/bin/sh
# Copyright (c) 2026 Another Foundation MTÜ
# SPDX-License-Identifier: MPL-2.0
# The image's hook at three moments (compose.yaml mounts it at each): before
# Nextcloud is installed, after, and before every start. As www-data. The
# settings are put back at every start, so state/<domain>/nextcloud/env is
# the one place for them.
set -eu
cp /anotherim/anotherim.config.php /var/www/html/config/zz-anotherim.config.php.tmp
mv /var/www/html/config/zz-anotherim.config.php.tmp /var/www/html/config/zz-anotherim.config.php
occ() { php /var/www/html/occ --no-ansi --no-interaction "$@"; }
die() { echo "Nextcloud does not start: $* (docs/nextcloud.md, \"When it does not start\")" >&2; exit 1; }
# TLS_CA_BUNDLE beside the authorities Nextcloud knows; config.php takes the file when it is there
ca=/var/www/html/config/anotherim-ca.crt
if [ -s /ca/ca.pem ]; then cat /var/www/html/resources/config/ca-bundle.crt /ca/ca.pem > "$ca.tmp"; mv "$ca.tmp" "$ca"; else rm -f "$ca"; fi
# s3 METHOD PATH [CURL-ARG...]: the store of the files, asked as Nextcloud asks it; $answer and its status in $code
s3() {
    m=$1 p=$2; shift 2
    answer=$(printf 'user = "%s:%s"\naws-sigv4 = "aws:amz:%s:s3"\n' "$S3_KEY" "$S3_SECRET" "$S3_REGION" |
        curl -sS -m 20 -K - -X "$m" $([ ! -f "$ca" ] || echo "--cacert $ca") "$@" -w '\n%{http_code}\n' "$S3_ENDPOINT/$S3_BUCKET$p" 2>&1) || :
    code=$(echo "$answer" | tail -n 1)
}
# The bucket is there before Nextcloud, and an empty one is made anew when it is
# lost. So a mark of ours lies in it from the installation on, beside the files,
# which Nextcloud names urn:oid:<number>
mark=anotherim-nextcloud
n=0
until s3 GET '?list-type=2&max-keys=2'; [ "$code" = 200 ]; do
    n=$((n + 1)); [ $n -lt 30 ] || die "the store of the files, $S3_ENDPOINT, does not answer or does not open its bucket $S3_BUCKET: $answer"
    sleep 2
done
keys=$(echo "$answer" | grep -o '<Key>[^<]*' || :)
files=$(echo "$keys" | grep -vx "<Key>$mark" || :)
case $0 in
*/pre-installation/*)
    # a new Nextcloud counts its objects from 1 and would write over these
    [ -z "$files" ] || die "it would be a new one, and the store has the files of another: put back its database and the volume nextcloud too, or empty the bucket"
    s3 PUT "/$mark" -H 'Content-Type: text/plain' -d 'the files of a Nextcloud lie here'
    [ "$code" = 200 ] || die "the store of the files takes nothing: $answer"
    exit 0 ;;
esac
if ! grep -q "'installed' => true" /var/www/html/config/config.php 2>/dev/null; then
    # Nextcloud writes that file in place: a crash in that moment empties it
    [ -z "$files" ] || die "its config.php is damaged. EVERYBODY'S FILES ARE STILL THERE: remove nothing, put config.php back from the backup"
    die "it has no config.php and the store is empty: its first start broke off, or both were lost"
fi
echo "$keys" | grep -qx "<Key>$mark" || die "the store of the files is not the one it filled, its bucket is empty or another's: put back the files from the backup. Nothing was changed"
# A newer app of ours: until this has run Nextcloud takes no other command (its
# own update is the image's, before). 2: there was nothing to do, and an upgrade
# that was cut short, or somebody, left the maintenance mode on
occ upgrade || [ $? = 2 ]
occ maintenance:mode --off
occ app:enable anotherim
# what a store of files does without. Each is turned off once, at the
# installation or when a newer tree names it: an administrator may turn it on again
off="app_api circles contactsinteraction dashboard federation firstrunwizard nextcloud_announcements office photos
recommendations related_resources sharebymail support survey_client updatenotification user_status weather_status webhook_listeners"
had=$(occ config:app:get anotherim switched_off 2>/dev/null || :) new=
for a in $off; do case " $had " in *" $a "*) ;; *) new="$new $a" ;; esac; done
if [ -n "$new" ]; then
    occ app:disable $new
    occ config:app:set anotherim switched_off --value "$(echo $off)" >/dev/null
fi
links=no; [ "$NEXTCLOUD_LINKS" != 1 ] || links=yes
# a link: with a password, gone after seven days, not a place to upload to;
# no list of who has an account here (the exact address finds a person, and never
# what somebody wrote down as their e-mail, which may be another's address); an
# account that is off has no links either
occ config:import <<JSON
{"apps": {
  "core": {"backgroundjobs_mode": "cron",
    "shareapi_allow_links": "$links", "shareapi_enable_link_password_by_default": "yes",
    "shareapi_enforce_links_password": "yes", "shareapi_default_expire_date": "yes",
    "shareapi_enforce_expire_date": "yes", "shareapi_expire_after_n_days": "7",
    "shareapi_allow_public_upload": "no", "shareapi_allow_share_dialog_user_enumeration": "no",
    "shareapi_restrict_user_enumeration_full_match_email": "no"},
  "dav": {"system_addressbook_exposed": "no"},
  "files_sharing": {"outgoing_server2server_share_enabled": "no", "incoming_server2server_share_enabled": "no",
    "hide_disabled_user_shares": "yes"},
  "password_policy": {"enforceHaveIBeenPwned": "0"},
  "files": {"default_quota": "$QUOTA_FILES"}}}
JSON
