# The e2e check names, one source of truth for check-e2e.sh and vm-e2e.sh
# (arch M10: the VM script's own list had drifted and lacked gates/hover/density).
# The checks themselves are check_<name> (dashes as underscores) in
# e2e/<surface>.sh. Sourced, never run.

# The order `all` runs in. The shared-app checks (from deck, whose launch they
# share, to drop) run back to back; every other check launches its own app.
# `deckstart` launches its own app (it seeds pins and open windows), and it
# restores the shared-app state `deck` leaves for the checks after it.
ALL_CHECKS=(tls pair setup gates forgot pairflow direct mirror spotlight clip sharein links share apk dock shortcuts nickname settings notify notify-actions notify-media low-battery media notify-vm menubar-vm handoff
            deck deckstart windows multiwin two-macs phones zoom render resize dragbar crisp stats chain netvideo input hover mouseback pinch chrome livetext menus density trackpad pause nav audio audiogap drop drop-sources paste files files-bridge files-write files-watch intents mcp mcp-hidden focus controls
            pathkill pathmirror pathswitch pathgrace pathstart pathversion pathrejoin pathrestart pathbulk pathblip
            switchpath switchlink
            dnd-edge panel-edge
            files-domain files-thumbs files-thumbs-scale nfr bar-title menubar-shots cover-bar-dark cover-bar-light styles-shots styles-fullscreen)


# True when $1 is one of ALL_CHECKS.
valid_check() {
    local c
    for c in "${ALL_CHECKS[@]}"; do
        [ "$c" = "$1" ] && return 0
    done
    return 1
}

# The names joined with `|`, for the usage lines.
check_list() {
    local IFS='|'
    echo "${ALL_CHECKS[*]}"
}
