# scripts/free-name.sh: the link to Telegram, which the gateway ends by itself only when it runs while the account is deleted
tackygram_ties() { echo "the link to Telegram, and what the gateway keeps for it"; }
tackygram_free() {  # tackygram_free ADDRESS
    tg_said=$(compose exec -T tackygram tackygram forget -jid "$1" 2>&1) || {
        case $tg_said in *"unknown option forget"*|"usage: main.tcl"*) echo "this gateway cannot end a link by itself, 0.7-rc3 and later can: $(newer tackygram)" ;; *) echo "$tg_said" ;; esac
        return 1; }
    printf '%s\n' "$tg_said"
}
