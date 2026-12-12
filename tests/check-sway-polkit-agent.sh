#!/bin/bash
# Check that both polkit partials start regolith-sway-polkit-agent, that both
# polkit packages ship it, and which agent it starts for each distribution's
# layout. The agent paths are moved under a scratch folder in a copy of the
# script. Then, with stubs for the agent and swaymsg, when the script starts
# the agent again and when it doesn't. Run from the top of the source tree (debian/rules runs it at build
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
expect "Debian and Ubuntu (agent in /usr/libexec, mate-polkit on PATH): the agent itself, with the arguments" \
    0 "$LIBEXEC --one two words"
stub "$SHIM" "$TRIPLET"
expect "Ubuntu 22.04 (agent under /usr/lib/<triplet>, mate-polkit on PATH): the agent itself" \
    0 "$TRIPLET --one two words"
stub "$SHIM"
expect "agent in neither place, mate-polkit on PATH: mate-polkit" \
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

# -- starting the agent again
#
# The stub agent, in /usr/libexec of the copy, records each start with its
# arguments, then does what MODE says. swaymsg is a stub that exits with
# SWAYMSG_STATUS. With a date stub, each call returns a time DATE_STEP
# seconds after the one before.

ulimit -c 0
STARTS=$WORK/starts
rm -rf "${WORK:?}/bin"
mkdir -p "$WORK/bin"
mkdir -p "${LIBEXEC%/*}"
cat > "$LIBEXEC" << 'EOF'
#!/bin/sh
echo "$*" >> "$STARTS"
n=$(wc -l < "$STARTS")
case $MODE in
  crash) kill -SEGV $$ ;;
  crash-twice) [ "$n" -gt 2 ] || kill -SEGV $$ ;;
  crash-until-8) [ "$n" -ge 8 ] || kill -SEGV $$ ;;
  fail) exit 1 ;;
  signal-*) kill -"${MODE#signal-}" $$ ;;
esac
exit 0
EOF
cat > "$WORK/bin/swaymsg" << 'EOF'
#!/bin/sh
exit "$SWAYMSG_STATUS"
EOF
cat > "$WORK/date" << 'EOF'
#!/bin/sh
n=$(cat "$NOW" 2> /dev/null || echo 1000)
echo $((n + DATE_STEP)) | tee "$NOW"
EOF
chmod +x "$LIBEXEC" "$WORK/bin/swaymsg" "$WORK/date"

# supervise NAME MODE SWAYMSG_STATUS STATUS STARTS [DATE_STEP]
supervise() {
    local rc=0 lines
    rm -f "$STARTS" "$WORK/now" "$WORK/bin/date"
    if [ -n "${6-}" ]; then
        cp "$WORK/date" "$WORK/bin/date"
    fi
    STARTS=$STARTS MODE=$2 SWAYMSG_STATUS=$3 SWAYSOCK=${SOCK-/run/sway-ipc.sock} \
        NOW=$WORK/now DATE_STEP=${6-0} \
        PATH=$WORK/bin:/usr/bin:/bin timeout 20 /bin/sh "$WORK/agent" --one "two words" \
        > /dev/null 2> "$WORK/err" || rc=$?
    lines=$(wc -l < "$STARTS" 2> /dev/null || echo 0)
    if [ "$rc" = "$4" ] && [ "$lines" = "$5" ] && [ "$(sort -u "$STARTS")" = "--one two words" ]; then
        pass "$1"
    else
        fail "$1: expected status $4 after $5 starts with the arguments, got status $rc after $lines: $(sort -u "$STARTS" 2> /dev/null) $(cat "$WORK/err")"
    fi
}

supervise "a crashing agent is started again, with the same arguments" crash-twice 0 0 3
if [ "$(grep -c 'stopped with status 139; starting it again' "$WORK/err")" = 2 ]; then
    pass "each restart is reported on stderr"
else
    fail "expected two restart lines on stderr, got: $(cat "$WORK/err")"
fi
supervise "an agent that keeps crashing is given up after 5 starts within 10 seconds" crash 0 139 5
if grep -q 'failed 5 times within 10 seconds (last status 139); not starting it again' "$WORK/err"; then
    pass "giving up is reported on stderr"
else
    fail "expected the give-up line on stderr, got: $(cat "$WORK/err")"
fi
supervise "an agent that keeps exiting with an error is given up after 5 starts" fail 0 1 5
supervise "crashes more than 10 seconds apart are not counted together" crash-until-8 0 0 8 11
supervise "crashes 2 seconds apart are" crash-until-8 0 139 5 2
for signal in HUP INT PIPE TERM; do
    case $signal in HUP) code=129 ;; INT) code=130 ;; PIPE) code=141 ;; TERM) code=143 ;; esac
    supervise "an agent stopped with SIG$signal is not started again" "signal-$signal" 0 "$code" 1
done
supervise "an agent killed with SIGKILL is started again" signal-KILL 0 137 5
supervise "no restart once sway no longer answers" crash 1 139 1
SOCK='' supervise "no restart outside sway (SWAYSOCK unset)" crash 0 139 1

exit $status
