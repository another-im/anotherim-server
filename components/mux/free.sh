# scripts/free-name.sh: rights in rooms, follows and invitation links go, in each domain's MUX; messages and rooms stay
mux_ties() { echo "the rights in group rooms, the rooms followed and the invitation links"; }
mux_free() {    # mux_free ADDRESS
    mux_all=$(compose config --services) || { echo "$mux_all"; return 1; }
    mux_all=$(printf '%s\n' "$mux_all" | grep -E '^mux(-.*)?$' | grep -vx mux-tls) || { echo "no MUX in the deployment's compose files"; return 1; }
    for mux_one in $mux_all; do
        mux_said=$(compose exec -T "$mux_one" mux forget -data /var/lib/mux -jid "$1" 2>&1) || {
            case $mux_said in *"unknown option forget"*|"usage: mux ?-option"*) echo "this MUX cannot do it, 0.4-rc3 and later can: $(newer mux)" ;; *) echo "$mux_said" ;; esac
            return 1; }
        printf '%s\n' "$mux_said"
    done
}
