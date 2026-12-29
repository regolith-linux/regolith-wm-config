#!/bin/bash
# Run regolith-compositor-stop-replaced through a session's provider
# switches, with stand-ins for the provider inits and for the programs it
# calls, and check what it stops. The init path is moved under a scratch
# folder in a copy of the script. dpkg-query and rpm stand-ins fail and log
# their use: the script must not need a package database. Run from the top
# of the source tree (debian/rules runs it at build time).
set -eu

SCRIPT=$PWD/scripts/regolith-compositor-stop-replaced
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
status=0

pass() { echo "ok: $1"; }
fail() { echo "FAIL: $1" >&2; status=1; }

INIT=$WORK/share/regolith-compositor/init
sed "s|^INIT=/usr/share/regolith-compositor/init$|INIT=$INIT|" "$SCRIPT" > "$WORK/stop-replaced"
if ! grep -qxF "INIT=$INIT" "$WORK/stop-replaced"; then
    fail "the init path in the script is not the one this check expects"
    exit 1
fi
mkdir -p "${INIT%/*}" "$WORK/bin" "$WORK/run"

# Stand-ins: each logs its arguments. pkill finds a process, and pgrep finds
# none left after it.
for cmd in systemctl pkill dpkg-query rpm; do
    # shellcheck disable=SC2016 # expanded by the stand-in, not here
    printf '#!/bin/sh\necho "%s $*" >> "$STUB_LOG"\n' "$cmd" > "$WORK/bin/$cmd"
done
printf '#!/bin/sh\nexit 1\n' > "$WORK/bin/pgrep"
printf '#!/bin/sh\necho 1000\n' > "$WORK/bin/id"
chmod +x "$WORK/bin/"*
export STUB_LOG=$WORK/log XDG_RUNTIME_DIR=$WORK/run

# The shape of each provider's init: comments may name other compositors,
# and an init may look for its own compositor before it starts it.
# shellcheck disable=SC2016 # init text, expanded by no one here
provider() {
    case $1 in
        picom) printf '%s\n' '#!/bin/bash' \
            '# Replaces a running picom; see also compton and xcompmgr.' \
            'UNIT=regolith-compositor-picom.service' \
            'own_picom() { pgrep -u "$(id -u)" -x picom; }' \
            'if [[ "${1-}" == "--foreground" ]]; then' \
            '  exec /usr/bin/picom --config "$config"' \
            'fi' \
            '/usr/bin/picom --config "$config" --daemon' ;;
        compton) printf '%s\n' '#!/bin/bash' \
            'compositor_PID=$(pidof compton)' \
            'exec /usr/bin/compton -f --config "$CONFIG_PATH"' ;;
        xcompmgr) printf '%s\n' '#!/bin/sh' \
            'compositor_PID=$(pidof xcompmgr)' \
            '  /usr/bin/xcompmgr -c -t-5 -l-5 -r4.2 -o.55' ;;
        none) printf '%s\n' '#!/bin/sh' \
            '# Intentionally empty. Unlike picom, starts no compositor.' ;;
    esac > "$INIT"
}

# step DESCRIPTION PROVIDER [EXPECTED LINE...]: install the provider's init,
# run the copy, and check that it ran exactly the expected commands
step() {
    local desc=$1; shift
    if [ "$1" = missing ]; then rm -f "$INIT"; else provider "$1"; fi
    shift
    : > "$STUB_LOG"
    PATH=$WORK/bin:/usr/bin:/bin /bin/sh "$WORK/stop-replaced" 2> "$WORK/err" \
        || echo "exit status $?" >> "$STUB_LOG"
    if [ "$(cat "$STUB_LOG" "$WORK/err")" = "$(if [ "$#" -gt 0 ]; then printf '%s\n' "$@"; fi)" ]; then
        pass "$desc"
    else
        fail "$desc: expected [$*], got [$(cat "$STUB_LOG" "$WORK/err")]"
    fi
}

step "first start with picom: stops nothing" picom
step "restart, still picom: stops nothing" picom
step "picom replaced by xcompmgr: stops picom's service and picom" xcompmgr \
    "systemctl --user stop regolith-compositor-picom.service" \
    "pkill -x -U 1000 picom"
step "restart, still xcompmgr: stops nothing" xcompmgr
step "xcompmgr replaced by none: stops xcompmgr" none \
    "pkill -x -U 1000 xcompmgr"
step "none replaced by compton: stops nothing" compton
step "compton replaced by picom: stops compton" picom \
    "pkill -x -U 1000 compton"
step "no provider installed: stops nothing" missing
step "picom installed again: stops nothing" picom

rm -f "$XDG_RUNTIME_DIR"/*
printf '%s\n' regolith-compositor-picom-glx > "$XDG_RUNTIME_DIR/regolith-compositor-provider"
step "a session started before this version (package name kept): stops nothing" xcompmgr
step "the switch after that is seen: stops xcompmgr" picom \
    "pkill -x -U 1000 xcompmgr"

# A standalone session (REGOLITH_SESSION_MODE=standalone) leaves the user's
# service manager, which belongs to the user's other session, alone
rm -f "$XDG_RUNTIME_DIR"/*
export REGOLITH_SESSION_MODE=standalone
step "standalone session, first start with picom: stops nothing" picom
step "standalone session, picom replaced by xcompmgr: stops picom, not the user service" xcompmgr \
    "pkill -x -U 1000 picom"
unset REGOLITH_SESSION_MODE

unset XDG_RUNTIME_DIR
step "no XDG_RUNTIME_DIR: stops nothing" none

exit "$status"
