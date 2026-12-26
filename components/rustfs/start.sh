#!/bin/sh
# RustFS's start in its container (compose.yaml). Beside it, once it answers:
# for each BUCKET:SECRET in STORE_KEYS the bucket, if it is not there, and the
# key BUCKET with SECRET, which may read, write, list and delete in that bucket
# and nothing else. At every start, so a changed secret or policy is taken. The
# keys go by curl's standard input and a file in memory, never on a command line.
rm -f /tmp/keys
admin=rustfs/admin/v3
root() { # root METHOD PATH [CURL-ARG...]: a request with the root key; its status in $code
    m=$1 p=$2; shift 2
    code=$(printf 'user = "%s:%s"\naws-sigv4 = "aws:amz:us-east-1:s3"\n' "$RUSTFS_ACCESS_KEY" "$RUSTFS_SECRET_KEY" |
        curl -s -m 20 -K - -X "$m" -o /tmp/answer -w '%{http_code}' "$@" "http://127.0.0.1:9000/$p")
    [ "$code" = 200 ]
}
part() { # part BUCKET SECRET
    root GET "$1?location=" || { [ "$code" = 404 ] && root PUT "$1"; } || return 1
    b=arn:aws:s3:::$1
    printf '{"Version":"2012-10-17","Statement":[
        {"Effect":"Allow","Action":["s3:ListBucket","s3:GetBucketLocation","s3:ListBucketMultipartUploads"],"Resource":["%s"]},
        {"Effect":"Allow","Action":["s3:GetObject","s3:PutObject","s3:DeleteObject","s3:AbortMultipartUpload","s3:ListMultipartUploadParts"],"Resource":["%s/*"]}]}' "$b" "$b" > /tmp/body
    root PUT "$admin/add-canned-policy?name=$1" -H 'Content-Type: application/json' --data-binary @/tmp/body || return 1
    printf '{"secretKey":"%s","status":"enabled"}' "$2" > /tmp/body
    root PUT "$admin/add-user?accessKey=$1" -H 'Content-Type: application/json' --data-binary @/tmp/body || return 1
    root PUT "$admin/set-user-or-group-policy?isGroup=false&policyName=$1&userOrGroup=$1"
}
most() { # most BUCKET BYTES: the most the bucket may hold. Set when it is another: each time RustFS counts anew, and answers
    # the first write 503, which is therefore one of ours
    root GET "$admin/quota/$1" && grep -q "\"quota\":$2[,}]" /tmp/answer && return
    printf '{"quota":%s,"quota_type":"HARD"}' "$2" > /tmp/body
    root PUT "$admin/quota/$1" -H 'Content-Type: application/json' --data-binary @/tmp/body || return 1
    for i in 1 2 3 4 5; do root PUT "$1/anotherim-first-write" --data-binary . && break; sleep 1; done
    root DELETE "$1/anotherim-first-write"; [ "$code" = 204 ] || [ "$code" = 200 ]
}
(
    umask 077
    until curl -fs -m 5 -o /dev/null http://127.0.0.1:9000/health/ready; do sleep 1; done
    for k in $STORE_KEYS; do
        until part "${k%%:*}" "${k#*:}"; do
            echo "the store: no bucket or key for ${k%%:*} yet (HTTP $code: $(head -c 200 /tmp/answer)); again in 5 s" >&2; sleep 5
        done
    done
    for k in ${STORE_LIMITS:-}; do
        # (a net for the disk: without it the store serves all the same)
        most "${k%%:*}" "${k#*:}" || echo "the store: no limit set for ${k%%:*} (HTTP $code: $(head -c 200 /tmp/answer))" >&2
    done
    rm -f /tmp/body /tmp/answer
    : > /tmp/keys
) &
exec /etc/rustfs/entrypoint.sh rustfs
