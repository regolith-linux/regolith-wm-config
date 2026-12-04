#!/bin/bash
# Check that both polkit partials start regolith-sway-polkit-agent, that both
# polkit packages ship it, and which agent it starts for each distribution's
# layout. The agent paths are moved under a scratch folder in a copy of the
# script. Run from the top of the source tree (debian/rules runs it at build
# time).
set -eu

SCRIPT=$PWD/scripts/regolith-sway-polkit-agent
SWAY=$PWD/usr/share/regolith/sway/config.d
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
status=0

pass() { echo "ok: $1"; }
fail() { echo "FAIL: $1" >&2; status=1; }

# -- the partials and the packages

for line in "85_polkit:exec regolith-sway-polkit-agent" \
            "85_polkit_xwayland:exec env GDK_BACKEND=x11 regolith-sway-polkit-agent"; do
    partial=${line%%:*}
    if [ "$(grep -v '^[[:space:]]*\(#\|$\)' "$SWAY/$partial")" = "${line#*:}" ]; then
        pass "$partial starts the agent through regolith-sway-polkit-agent"
    else
        fail "$partial: expected only \"${line#*:}\", found: $(cat "$SWAY/$partial")"
    fi
done
for package in regolith-sway-polkit regolith-sway-polkit-xwayland; do
    if grep -qxE 'scripts/regolith-sway-polkit-agent[[:space:]]+usr/bin' "debian/$package.install"; then
        pass "$package ships regolith-sway-polkit-agent"
    else
        fail "$package does not ship regolith-sway-polkit-agent"
    fi
done

# -- which agent starts

ROOT=$WORK/root
sed -e "s|/usr/libexec/polkit-mate-|$ROOT&|" -e "s|/usr/lib/\*/polkit-mate/|$ROOT&|" \
    "$SCRIPT" > "$WORK/agent"
if [ "$(grep -cF "$ROOT/" "$WORK/agent")" != 2 ]; then
    fail "the agent paths in the script are not the two this check expects"
    exit 1
fi

LIBEXEC=$ROOT/usr/libexec/polkit-mate-authentication-agent-1
TRIPLET=$ROOT/usr/lib/x86_64-linux-gnu/polkit-mate/polkit-mate-authentication-agent-1
SHIM=$WORK/bin/mate-polkit

# stub PATH...: an executable that prints its path and arguments
stub() {
    for path in "$@"; do
        mkdir -p "${path%/*}"
        printf '#!/bin/sh\necho "%s $*"\n' "$path" > "$path"
        chmod +x "$path"
    done
}

# expect NAME STATUS OUTPUT: run the copy with only the stubs on PATH
expect() {
    local rc=0 out
    out=$(PATH=$WORK/bin /bin/sh "$WORK/agent" --one "two words" 2> "$WORK/err") || rc=$?
    if [ "$rc" = "$2" ] && [ "$out" = "$3" ]; then
        pass "$1"
    else
        fail "$1: expected status $2 and \"$3\", got status $rc and \"$out\" $(cat "$WORK/err")"
    fi
    rm -rf "${ROOT:?}" "${WORK:?}/bin"
    mkdir -p "$WORK/bin"
}
MISSING="regolith-sway-polkit-agent: the MATE polkit agent is not installed"

mkdir -p "$WORK/bin"
stub "$SHIM" "$LIBEXEC"
expect "Debian and Ubuntu (mate-polkit on PATH): mate-polkit, with the arguments" \
    0 "$SHIM --one two words"
stub "$LIBEXEC"
expect "Fedora (agent in /usr/libexec only): that agent, with the arguments" \
    0 "$LIBEXEC --one two words"
stub "$TRIPLET"
expect "Ubuntu 22.04 and Mint 21 (agent under /usr/lib/<triplet>): that agent" \
    0 "$TRIPLET --one two words"
stub "$TRIPLET"
mkdir -p "${LIBEXEC%/*}"
touch "$LIBEXEC"
expect "a non-executable /usr/libexec file is passed over" \
    0 "$TRIPLET --one two words"
mkdir -p "${LIBEXEC%/*}"
touch "$LIBEXEC"
expect "only a non-executable file: refused" 1 ""
expect "no agent installed: refused" 1 ""

# the message on stderr when no agent is found
rc=0
PATH=$WORK/bin /bin/sh "$WORK/agent" 2> "$WORK/err" > /dev/null || rc=$?
if [ "$rc" = 1 ] && [ "$(cat "$WORK/err")" = "$MISSING" ]; then
    pass "no agent installed: one line on stderr"
else
    fail "no agent installed: expected status 1 and \"$MISSING\", got $rc and \"$(cat "$WORK/err")\""
fi

exit $status
