# tests/switch.sh's hooks for the group rooms: what a person has there, and
# that it is still there after the part was off. $1 is the part's address.
mux_use() {
    out=$(c muxroom ann@$DOMAIN secret-ann "$1" lounge)
    check "a user makes a room at $1 ($out)" matches "^created lounge@"
    c groupchat ann@$DOMAIN secret-ann "lounge@$1" ann "hello mux" >/dev/null
    out=$(c mammuc bob@$DOMAIN secret-bob "lounge@$1" bob)
    check "and another reads what she wrote there" matches "^archived lounge@.*hello mux"
}
mux_still() {
    out=$(c mammuc bob@$DOMAIN secret-bob "lounge@$1" bob)
    check "the room made before at $1 and its history are still there" matches "^archived lounge@.*hello mux"
}
