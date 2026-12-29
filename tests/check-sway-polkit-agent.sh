#!/bin/bash
# Check the sway session's polkit agent: both polkit partials start the
# regolith-sway-polkit-agent user service (and, in a standalone session, the
# program the service runs, without the service), both polkit packages ship it,
# systemd accepts the unit (with and without the XWayland drop-in), and which
# agent regolith-sway-polkit-agent starts for each distribution's layout. The
# agent paths are moved under a scratch folder in a copy of the script. Run
# from the top of the source tree (debian/rules runs it at build time).
set -eu

SCRIPT=$PWD/scripts/regolith-sway-polkit-agent
SWAY=$PWD/usr/share/regolith/sway/config.d
UNIT_NAME=regolith-sway-polkit-agent.service
UNIT=$PWD/usr/lib/systemd/user/$UNIT_NAME
DROPIN=$PWD/usr/lib/systemd/user/$UNIT_NAME.d/xwayland.conf
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
status=0

pass() { echo "ok: $1"; }
fail() { echo "FAIL: $1" >&2; status=1; }

# -- the partials and the packages

# Each partial's exec commands, run by sh as sway runs them, with stand-ins
# for systemctl and the agent on PATH that print what they were given: a
# session started by systemd starts the user service; a standalone session
# (REGOLITH_SESSION_MODE=standalone) leaves the user's service manager alone
# and runs the program that the unit's ExecStart names, with the drop-in's
# environment for regolith-sway-polkit-xwayland.
AGENT=$(sed -n 's|^ExecStart=||p' "$UNIT")
AGENT_NAME=${AGENT##*/}
mkdir -p "$WORK/partial-bin"
cat > "$WORK/partial-bin/systemctl" <<'EOF'
#!/bin/sh
echo "systemctl $*"
EOF
cat > "$WORK/partial-bin/$AGENT_NAME" <<'EOF'
#!/bin/sh
echo "agent GDK_BACKEND=${GDK_BACKEND-} $*"
EOF
chmod +x "$WORK/partial-bin"/*
run_partial() { # PARTIAL MODE
    local cmd
    grep '^exec ' "$SWAY/$1" | while IFS= read -r cmd; do
        env -i PATH="$WORK/partial-bin:/usr/bin:/bin" ${2:+REGOLITH_SESSION_MODE=$2} \
            /bin/sh -c "${cmd#exec }"
    done
}
for partial in 85_polkit 85_polkit_xwayland; do
    if [ "$partial" = 85_polkit_xwayland ]; then backend=x11; else backend=; fi
    if [ "$(run_partial "$partial" "")" = "systemctl --user start $UNIT_NAME" ]; then
        pass "$partial starts the agent's user service"
    else
        fail "$partial: expected \"systemctl --user start $UNIT_NAME\", got: $(run_partial "$partial" "")"
    fi
    if [ "$(run_partial "$partial" standalone)" = "agent GDK_BACKEND=$backend " ]; then
        pass "$partial in a standalone session: $AGENT_NAME${backend:+ with GDK_BACKEND=$backend}, no service"
    else
        fail "$partial in a standalone session: expected only $AGENT_NAME${backend:+ with GDK_BACKEND=$backend}, got: $(run_partial "$partial" standalone)"
    fi
    if grep -v '^[[:space:]]*\(#\|$\)' "$SWAY/$partial" | grep -qv '^exec '; then
        fail "$partial: only exec lines expected: $(cat "$SWAY/$partial")"
    fi
done
if [ "$AGENT" = "/usr/bin/$AGENT_NAME" ]; then
    pass "a standalone session's agent is the unit's ExecStart, in /usr/bin"
else
    fail "the unit's ExecStart is $AGENT, not in /usr/bin where a session's PATH finds it"
fi
for package in regolith-sway-polkit regolith-sway-polkit-xwayland; do
    for line in "usr/lib/systemd/user/$UNIT_NAME" \
                "scripts/regolith-sway-polkit-agent[[:space:]]+usr/bin"; do
        if grep -qxE "$line" "debian/$package.install"; then
            pass "$package ships ${line%%\[*}"
        else
            fail "$package does not ship ${line%%\[*}"
        fi
    done
done
if grep -qxF "usr/lib/systemd/user/$UNIT_NAME.d/xwayland.conf" debian/regolith-sway-polkit-xwayland.install \
    && ! grep -qF "$UNIT_NAME.d" debian/regolith-sway-polkit.install; then
    pass "only regolith-sway-polkit-xwayland ships the XWayland drop-in"
else
    fail "the XWayland drop-in must be in regolith-sway-polkit-xwayland.install only"
fi

# -- the unit

# has FILE SECTION LINE: LINE is in [SECTION] of FILE
has() {
    sed -n "/^\[$2\]\$/,/^\[/p" "$1" | grep -qxF "$3"
}
for spec in "Unit:After=regolith-wayland.service" \
            "Unit:PartOf=regolith-wayland.target" \
            "Unit:StartLimitIntervalSec=30" \
            "Unit:StartLimitBurst=5" \
            "Service:ExecStart=/usr/bin/regolith-sway-polkit-agent" \
            "Service:Restart=on-failure" \
            "Service:RestartSec=2"; do
    if has "$UNIT" "${spec%%:*}" "${spec#*:}"; then
        pass "the unit has ${spec#*:} in [${spec%%:*}]"
    else
        fail "the unit lacks ${spec#*:} in [${spec%%:*}]"
    fi
done
if grep -q '^\[Install\]' "$UNIT"; then
    fail "the unit has an [Install] section: the partials start it, nothing enables it"
else
    pass "the unit has no [Install] section"
fi
if has "$DROPIN" Service "Environment=GDK_BACKEND=x11" \
    && [ "$(grep -cv '^[[:space:]]*\(#\|$\)' "$DROPIN")" = 2 ]; then
    pass "the XWayland drop-in only sets GDK_BACKEND=x11"
else
    fail "the XWayland drop-in should only set GDK_BACKEND=x11: $(cat "$DROPIN")"
fi

# systemd-analyze verify on copies of the unit whose ExecStart is the script
# in this tree. It exits 0 on unknown keys and bad values, so any line about
# the unit or its drop-in is a failure too (lines about the system's own user
# units are not). The drop-in is read from the unit's folder.
verify() { # NAME FOLDER
    local rc=0 out
    out=$(XDG_RUNTIME_DIR=$WORK/run systemd-analyze --user verify --man=no \
          "$2/$UNIT_NAME" 2>&1) || rc=$?
    out=$(printf '%s\n' "$out" | grep -F "$UNIT_NAME" || true)
    if [ "$rc" = 0 ] && [ -z "$out" ]; then
        pass "systemd-analyze --user verify: $1"
    else
        fail "systemd-analyze --user verify: $1: status $rc: $out"
    fi
}
mkdir -p "$WORK/run" "$WORK/plain" "$WORK/xwayland/$UNIT_NAME.d"
chmod 700 "$WORK/run"
for dir in plain xwayland; do
    sed "s|^ExecStart=/usr/bin/regolith-sway-polkit-agent\$|ExecStart=$SCRIPT|" \
        "$UNIT" > "$WORK/$dir/$UNIT_NAME"
done
cp "$DROPIN" "$WORK/xwayland/$UNIT_NAME.d/"
if ! grep -qxF "ExecStart=$SCRIPT" "$WORK/plain/$UNIT_NAME"; then
    fail "the unit's ExecStart is not the one this check expects"
elif ! command -v systemd-analyze > /dev/null; then
    fail "systemd-analyze is missing (Build-Depends: systemd)"
else
    verify "the unit (regolith-sway-polkit)" "$WORK/plain"
    verify "the unit and its drop-in (regolith-sway-polkit-xwayland)" "$WORK/xwayland"
    if XDG_RUNTIME_DIR=$WORK/run SYSTEMD_LOG_LEVEL=debug systemd-analyze --user verify \
        --man=no "$WORK/xwayland/$UNIT_NAME" 2>&1 \
        | grep -qF "DropIn Path: $WORK/xwayland/$UNIT_NAME.d/xwayland.conf"; then
        pass "systemd reads the XWayland drop-in for the unit"
    else
        fail "systemd does not read the XWayland drop-in for the unit"
    fi
fi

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
expect "Debian and Ubuntu (mate-polkit on PATH too): the agent itself, with the arguments" \
    0 "$LIBEXEC --one two words"
stub "$LIBEXEC"
expect "Fedora (agent in /usr/libexec only): that agent, with the arguments" \
    0 "$LIBEXEC --one two words"
stub "$TRIPLET"
expect "Ubuntu 22.04 and Mint 21 (agent under /usr/lib/<triplet>): that agent" \
    0 "$TRIPLET --one two words"
stub "$SHIM" "$TRIPLET"
expect "Ubuntu 22.04 with mate-polkit on PATH: the agent under /usr/lib/<triplet>" \
    0 "$TRIPLET --one two words"
stub "$TRIPLET"
mkdir -p "${LIBEXEC%/*}"
touch "$LIBEXEC"
expect "a non-executable /usr/libexec file is passed over" \
    0 "$TRIPLET --one two words"
stub "$SHIM"
expect "only mate-polkit, which would leave the agent in the background: refused" 1 ""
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

# the agent replaces the script (exec), so that systemd watches the agent
# itself: the stub agent prints its process ID, which is the script's
mkdir -p "${LIBEXEC%/*}"
printf '#!/bin/sh\necho "$$"\n' > "$LIBEXEC"
chmod +x "$LIBEXEC"
pids=$(PATH=$WORK/bin /bin/sh -c 'echo "$$"; exec /bin/sh "$0"' "$WORK/agent")
if [ "$(printf '%s\n' "$pids" | sort -u | wc -l)" = 1 ] && [ "$(printf '%s\n' "$pids" | wc -l)" = 2 ]; then
    pass "the agent replaces the script, in the same process"
else
    fail "the agent runs in another process than the script: $(printf "%s " "$pids")"
fi

exit $status
