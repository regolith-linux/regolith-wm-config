#!/bin/bash
# Check how regolith-sway-clamshell tells battery from AC power for the lid
# close action: from systemd-ac-power, wherever systemd installs it, and
# without Debian's on_ac_power. The lid close actions log which one ran. The
# old systemd-ac-power location is moved under a scratch folder in a copy of
# the script. Run from the top of the source tree (debian/rules runs it at
# build time).
set -eu

SCRIPT=$PWD/scripts/regolith-sway-clamshell
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
status=0

pass() { echo "ok: $1"; }
fail() { echo "FAIL: $1" >&2; status=1; }

OLD_AC_POWER=$WORK/lib/systemd/systemd-ac-power
sed "s|/usr/lib/systemd/systemd-ac-power|$OLD_AC_POWER|" "$SCRIPT" > "$WORK/clamshell"
if [ "$(grep -cF "$OLD_AC_POWER" "$WORK/clamshell")" != 1 ]; then
    fail "the old systemd-ac-power path in the script is not the one this check expects"
    exit 1
fi

# Only these programs, so that the system's own systemd-ac-power is never run
mkdir -p "$WORK/bin" "${OLD_AC_POWER%/*}"
# One display, a laptop panel; logind can't be asked; trawlcat serves the
# resources below
printf '#!/bin/sh\necho "[{\\"name\\":\\"eDP-1\\"}]"\n' > "$WORK/bin/swaymsg"
printf '#!/bin/sh\nexit 1\n' > "$WORK/bin/busctl"
cat > "$WORK/bin/trawlcat" <<'STUB'
#!/bin/sh
case $1 in
    wm.lidclose.action.power) echo LOCK ;;
    wm.lidclose.action.battery) echo SHUTDOWN ;;
    wm.program.lock_sway) echo "action ac" ;;
    wm.program.shutdown) echo "action battery" ;;
    *) echo "${2-}" ;;
esac
STUB
# shellcheck disable=SC2016 # expanded by the stand-in, not here
printf '#!/bin/sh\necho "$*" >> "$STUB_LOG"\n' > "$WORK/bin/action"
chmod +x "$WORK/bin/"*
for tool in bash jq sed sleep; do
    ln -s "$(command -v "$tool")" "$WORK/bin/$tool"
done
export STUB_LOG=$WORK/log

# ac_power PATH ANSWER STATUS: a systemd-ac-power at PATH that prints ANSWER
# when given --verbose (nothing for "-"), and exits with STATUS, as
# systemd-ac-power does: "yes" 0 on mains power, "no" 1 on battery, nothing
# and 1 when it fails
ac_power() {
    if [ "$2" = - ]; then
        printf '#!/bin/sh\necho "Failed to read AC status" >&2\nexit %s\n' "$3" > "$1"
    else
        # shellcheck disable=SC2016 # expanded by the stand-in, not here
        printf '#!/bin/sh\n[ "$1" = --verbose ] && echo %s\nexit %s\n' "$2" "$3" > "$1"
    fi
    chmod +x "$1"
}

# expect DESCRIPTION ACTION: the lid close ran ACTION's command ("ac" or
# "battery"); the systemd-ac-power stand-ins are removed afterwards
expect() {
    : > "$STUB_LOG"
    PATH=$WORK/bin bash "$WORK/clamshell" LID_CLOSE > "$WORK/out" 2>&1 || true
    if [ "$(cat "$STUB_LOG")" = "$2" ]; then
        pass "$1"
    else
        fail "$1: expected the $2 action, got [$(cat "$STUB_LOG")]; output: $(cat "$WORK/out")"
    fi
    rm -f "$WORK/bin/systemd-ac-power" "$WORK/bin/on_ac_power" "$OLD_AC_POWER"
}

ac_power "$WORK/bin/systemd-ac-power" yes 0
expect "systemd-ac-power says mains power: the AC action" ac
ac_power "$WORK/bin/systemd-ac-power" no 1
expect "systemd-ac-power says battery: the battery action" battery
ac_power "$WORK/bin/systemd-ac-power" - 1
expect "systemd-ac-power fails (exit 1, no answer): the AC action, as logind decides" ac
expect "no systemd-ac-power: the AC action" ac
ac_power "$OLD_AC_POWER" no 1
expect "systemd-ac-power in /usr/lib/systemd only (Ubuntu 22.04), battery: the battery action" battery
ac_power "$OLD_AC_POWER" yes 0
expect "systemd-ac-power in /usr/lib/systemd only (Ubuntu 22.04), mains power: the AC action" ac
ac_power "$WORK/bin/systemd-ac-power" yes 0
printf '#!/bin/sh\nexit 1\n' > "$WORK/bin/on_ac_power"
chmod +x "$WORK/bin/on_ac_power"
expect "Debian's on_ac_power is not asked: the AC action, as systemd-ac-power says" ac

if grep -v '^[[:space:]]*#' "$SCRIPT" | grep -qw on_ac_power; then
    fail "the script still runs on_ac_power"
else
    pass "the script doesn't run on_ac_power"
fi

exit "$status"
