#!/bin/bash
# Check regolith-sway-volumectl and the volume keys in 65_media_keybindings:
# - with a volumectl that has -n (help lists it), the helper adds -n;
# - with an older volumectl, which rejects -n, it passes the arguments alone;
# - with Over-Amplification on (allow-volume-above-100-percent is true) and
#   a volumectl that has -l, it adds -b -l 153; off, unreadable, or with a
#   volumectl without -l, it adds neither;
# - either way the arguments reach volumectl unchanged and its exit status
#   comes back;
# - every volume key runs the helper, never volumectl -n directly, and the
#   install file ships the helper.
# Run from the top of the source tree (debian/rules runs it at build time).
set -eu

HELPER=$PWD/scripts/regolith-sway-volumectl
KEYS=$PWD/usr/share/regolith/sway/config.d/65_media_keybindings
INSTALL=$PWD/debian/regolith-sway-media-keys.install
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
status=0
fail() { echo "FAIL: $*"; status=1; }
pass() { echo "ok: $*"; }

# Stand-ins for avizo's volumectl. All print help as volumectl -h does; the
# new ones list -n, the newest also -l. They log their arguments, one per
# line, and exit with $VOLUMECTL_STATUS; an option they don't list is
# rejected, as avizo 0.1.6 rejects -n.
stub() { # stub <dir> <has -n: yes|no> <has -l: yes|no>
    mkdir -p "$1"
    cat > "$1/volumectl" <<STUB
#!/bin/sh
for a in "\$@"; do [ "\$a" = -h ] && {
    echo "Options (also accepted after the command):"
    echo "  -b               Allow volume to go above 100% (boost)."
    [ $3 = yes ] && echo "  -l <limit>       Stop raising or setting the volume at <limit> percents"
    echo "  -m               Control the source (mic) instead of sink (output)."
    [ $2 = yes ] && echo "  -n               Name the device in the notification, unless it is a"
    echo "  -u               Unmute when changing the volume (+|-|=)."
    exit 0; }; done
for a in "\$@"; do
    [ $2 = no ] && [ "\$a" = -n ] && { echo "volumectl: unknown option: -n" >&2; exit 1; }
    [ $3 = no ] && [ "\$a" = -l ] && { echo "volumectl: unknown option: -l" >&2; exit 1; }
done
printf '%s\n' "\$@" > "$WORK/args"
exit \${VOLUMECTL_STATUS:-0}
STUB
    chmod +x "$1/volumectl"
}
stub "$WORK/newest" yes yes
stub "$WORK/new" yes no
stub "$WORK/old" no no

# gsettings: prints $AMPLIFY for the Over-Amplification key; with AMPLIFY
# unset it fails as gsettings does without the schema
mkdir -p "$WORK/gsettings"
cat > "$WORK/gsettings/gsettings" <<'STUB'
#!/bin/sh
if [ "$*" = "get org.gnome.desktop.sound allow-volume-above-100-percent" ] && [ -n "${AMPLIFY:-}" ]; then
    echo "$AMPLIFY"
    exit 0
fi
echo "No such schema" >&2
exit 1
STUB
chmod +x "$WORK/gsettings/gsettings"

run() { # run <newest|new|old> <args...>; prints the arguments volumectl got, joined by |
    rm -f "$WORK/args"
    PATH="$WORK/$1:$WORK/gsettings:$PATH" "$HELPER" "${@:2}" || return
    paste -sd '|' "$WORK/args"
}

check() { # check <newest|new|old> <expected> <args...>
    local got
    got=$(run "$1" "${@:3}") || { fail "$1 volumectl ${*:3}: exit $?"; return; }
    if [ "$got" = "$2" ]; then pass "$1 volumectl, amplify=${AMPLIFY:-unset}, ${*:3} -> $got"
    else fail "$1 volumectl, amplify=${AMPLIFY:-unset}, ${*:3}: got '$got', want '$2'"; fi
}

for AMPLIFY in '' false; do
    export AMPLIFY
    check newest '-n|-u|+|5' -u + 5
    check newest '-n|-m|%' -m %
    check new '-n|-u|+|5' -u + 5
    check new '-n|-u|-|2' -u - 2
    check new '-n|%' %
    check new '-n|-m|%' -m %
    check new '-n|-u|+|5%' -u + 5%
    check new '-n|-u|+|a b' -u + 'a b'
    check old '-u|+|5' -u + 5
    check old '-u|-|2' -u - 2
    check old '%' %
    check old '-m|%' -m %
    check old '-u|+|a b' -u + 'a b'
done

export AMPLIFY=true
check newest '-n|-b|-l|153|-u|+|5' -u + 5
check newest '-n|-b|-l|153|-u|-|2' -u - 2
check newest '-n|-b|-l|153|%' %
check newest '-n|-b|-l|153|-u|+|a b' -u + 'a b'
# Without -l, -b would have no limit: neither is passed
check new '-n|-u|+|5' -u + 5
check old '-u|+|5' -u + 5
# Only the exact value true counts
export AMPLIFY="'true'"
check newest '-n|-u|+|5' -u + 5
unset AMPLIFY

for v in old new newest; do
    if VOLUMECTL_STATUS=3 AMPLIFY=true PATH="$WORK/$v:$WORK/gsettings:$PATH" "$HELPER" -u + 5; then rc=0; else rc=$?; fi
    [ "$rc" = 3 ] && pass "$v volumectl: exit status 3 comes back" \
        || fail "$v volumectl: exit status $rc, want 3"
done

# The keys: every volumectl binding goes through the helper
direct=$(grep -cE '^bind(sym|code) .* exec volumectl( |$)' "$KEYS" || true)
helper=$(grep -cE '^bindsym --locked .*XF86Audio(Raise|Lower)Volume exec regolith-sway-volumectl -u [+-] |^bindsym --locked .*XF86Audio(Mic)?Mute exec regolith-sway-volumectl (-m )?%$' "$KEYS" || true)
[ "$direct" = 0 ] && pass "no key runs volumectl directly" || fail "$direct keys run volumectl directly"
[ "$helper" = 15 ] && pass "15 volume keys run regolith-sway-volumectl" || fail "$helper volume keys run the helper, want 15"
grep -qx 'scripts/regolith-sway-volumectl usr/bin' "$INSTALL" \
    && pass "regolith-sway-media-keys ships the helper" || fail "the install file misses the helper"

exit $status
