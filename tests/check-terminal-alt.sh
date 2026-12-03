#!/bin/bash
# Check the alternate terminal key (wm.binding.terminal_alt, Ctrl+Alt+T):
# - the common launcher partial reads the resource with its default and lists
#   the key for the keybinding viewer; both session partials include the
#   helper's binding (sway's include quoted, one argument) and start its
#   follower; regolith-wm-base-launchers ships the helper and both partials;
# - the key runs exactly what Super+Enter runs;
# - regolith-terminal-alt binding writes the binding only where the desktop
#   doesn't own the keys: not where the media-keys schema has a terminal key
#   (whatever its value), not while a custom shortcut is on the same keys
#   (however the accelerator is spelled), and not for "none"; i3 gets Alt as
#   Mod1; where neither regolith3 folder can be made, the binding goes to a
#   folder of the user's own in the temporary folder.
# Run from the top of the source tree (debian/rules runs it at build time).
set -eu

TOP=$PWD
HELPER=$TOP/scripts/regolith-terminal-alt
COMMON=$TOP/usr/share/regolith/common/config.d/15_base_launchers
INSTALL=$TOP/debian/regolith-wm-base-launchers.install
status=0
fail() { echo "FAIL: $*"; status=1; }
pass() { echo "ok: $*"; }

# --- the partials and packaging --------------------------------------------

if grep -qxF 'set_from_resource $wm.binding.terminal_alt wm.binding.terminal_alt Ctrl+Alt+t' "$COMMON"; then
    pass "15_base_launchers reads wm.binding.terminal_alt, default Ctrl+Alt+t"
else
    fail "15_base_launchers doesn't read wm.binding.terminal_alt with the default Ctrl+Alt+t"
fi
if grep -qxF '## Launch // Terminal (alternate) // <Ctrl><Alt> t ##' "$COMMON"; then
    pass "the keybinding viewer lists the key in the Launch section"
else
    fail "15_base_launchers has no viewer comment for the key"
fi

declare -A include_line=(
    [i3]="include \$(/usr/bin/regolith-terminal-alt binding i3 '\$wm.binding.terminal_alt')"
    [sway]="include \"\$(/usr/bin/regolith-terminal-alt binding sway '\$wm.binding.terminal_alt')\""
)
for wm in i3 sway; do
    partial=usr/share/regolith/$wm/config.d/15_base_launchers
    if grep -qxF "${include_line[$wm]}" "$partial"; then
        pass "$partial includes the binding in force"
    else
        fail "$partial doesn't include: ${include_line[$wm]}"
    fi
    if grep -qxF "exec_always --no-startup-id /usr/bin/regolith-terminal-alt follow $wm" "$partial"; then
        pass "$partial starts the follower on every load"
    else
        fail "$partial doesn't start the follower with exec_always"
    fi
    grep -qxF "$partial" "$INSTALL" && pass "regolith-wm-base-launchers ships $partial" \
        || fail "$INSTALL doesn't list $partial"
done
grep -qxF 'scripts/regolith-terminal-alt usr/bin' "$INSTALL" \
    && pass "regolith-wm-base-launchers ships regolith-terminal-alt" \
    || fail "$INSTALL doesn't install scripts/regolith-terminal-alt to usr/bin"
[ -x "$HELPER" ] && pass "the helper is executable" || fail "$HELPER isn't executable"

# The Super+Enter command, as the common partial binds it
super_enter=$(sed -n 's/^bindsym \$mod+\$wm\.binding\.terminal \(.*\)$/\1/p' "$COMMON")
helper_command=$(sed -n 's/^COMMAND = "\(.*\)"$/\1/p' "$HELPER")
if [ -n "$super_enter" ] && [ "$super_enter" = "$helper_command" ]; then
    pass "the key runs what Super+Enter runs: $super_enter"
else
    fail "the key runs '$helper_command', Super+Enter runs '$super_enter'"
fi

# --- regolith-terminal-alt binding ------------------------------------------

# Without GObject introspection the helper reads no settings and binds the
# key everywhere, which would pass half of the cases below for nothing.
if ! env -i PATH=/usr/bin:/bin python3 -s -c 'import gi; gi.require_version("Gio", "2.0")' 2>/dev/null; then
    fail "python3 can't load Gio through gi (python3-gi, gir1.2-glib-2.0)"
    exit $status
fi

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

# write_schemas <dir> yes|no: media-keys schemas, with or without the
# terminal key, compiled in <dir>
write_schemas() {
    local dir=$1 terminal=$2 key=""
    mkdir -p "$dir"
    if [ "$terminal" = yes ]; then
        key='<key name="terminal" type="as"><default>["&lt;Primary&gt;&lt;Alt&gt;t"]</default></key>'
    fi
    cat > "$dir/test.media-keys.gschema.xml" <<EOF
<schemalist>
  <schema id="org.gnome.settings-daemon.plugins.media-keys" path="/org/gnome/settings-daemon/plugins/media-keys/">
    <key name="custom-keybindings" type="as"><default>[]</default></key>
    $key
  </schema>
  <schema id="org.gnome.settings-daemon.plugins.media-keys.custom-keybinding">
    <key name="name" type="s"><default>''</default></key>
    <key name="command" type="s"><default>''</default></key>
    <key name="binding" type="s"><default>''</default></key>
  </schema>
</schemalist>
EOF
    glib-compile-schemas "$dir"
}
write_schemas "$work/schemas-custom" no
write_schemas "$work/schemas-terminal" yes
mkdir -p "$work/schemas-none"

# settings <binding>: one custom shortcut with that binding in the keyfile store
settings() {
    mkdir -p "$work/config/glib-2.0/settings"
    {
        echo '[org/gnome/settings-daemon/plugins/media-keys]'
        echo "custom-keybindings=['/org/gnome/settings-daemon/plugins/media-keys/custom-keybindings/custom0/']"
        echo
        echo '[org/gnome/settings-daemon/plugins/media-keys/custom-keybindings/custom0]'
        echo "name='Terminal'"
        echo "command='x-terminal-emulator'"
        echo "binding='$1'"
    } > "$work/config/glib-2.0/settings/keyfile"
}

# binding <schemas> <wm> <combination>: the bindsym line the helper writes,
# or "unbound"
binding() {
    local run=$work/run-$RANDOM out
    mkdir -m 0700 "$run"
    out=$(env -i PATH=/usr/bin:/bin HOME="$work/home" XDG_RUNTIME_DIR="$run" \
        XDG_DATA_DIRS="$work/no-data" XDG_CONFIG_HOME="$work/config" \
        GSETTINGS_SCHEMA_DIR="$work/schemas-$1" GSETTINGS_BACKEND=keyfile \
        python3 -s "$HELPER" binding "$2" "$3" 2>"$work/stderr") || {
        echo "helper failed: $(cat "$work/stderr")"; return; }
    if [ "$out" != "$run/regolith3/terminal-alt/$2" ]; then
        echo "printed '$out'"; return
    fi
    grep '^bindsym ' "$out" || echo unbound
}

# expect <description> <expected> <schemas> <wm> <combination>
expect() {
    local got
    got=$(binding "$3" "$4" "$5")
    if [ "$got" = "$2" ]; then
        pass "$1"
    else
        fail "$1: expected '$2', got '$got'"
    fi
}

cmd='exec --no-startup-id systemd-run --user --scope $wm.program.terminal'
settings ''
expect "sway binds Ctrl+Alt+t without desktop settings" \
    "bindsym Ctrl+Alt+t $cmd" none sway 'Ctrl+Alt+t'
expect "i3 binds Ctrl+Alt+t as Ctrl+Mod1+t" \
    "bindsym Ctrl+Mod1+t $cmd" none i3 'Ctrl+Alt+t'
expect "i3 writes Super as Mod4" \
    "bindsym Mod4+Shift+t $cmd" none i3 'Super+Shift+t'
expect "binding options are kept" \
    "bindsym --to-code Ctrl+Alt+t $cmd" none sway '--to-code Ctrl+Alt+t'
expect "none leaves the key unbound" unbound none sway 'none'
expect "an unset resource leaves the key unbound" unbound none i3 '$wm.binding.terminal_alt'
expect "an empty custom shortcut doesn't take the keys" \
    "bindsym Ctrl+Alt+t $cmd" custom sway 'Ctrl+Alt+t'
expect "a terminal key in the media-keys schema keeps the key unbound (sway)" \
    unbound terminal sway 'Ctrl+Alt+t'
expect "a terminal key in the media-keys schema keeps the key unbound (i3)" \
    unbound terminal i3 'Ctrl+Alt+t'
settings '<Primary><Alt>T'
expect "a custom shortcut on <Primary><Alt>T takes Ctrl+Alt+t (sway)" \
    unbound custom sway 'Ctrl+Alt+t'
expect "a custom shortcut on <Primary><Alt>T takes Ctrl+Alt+t (i3)" \
    unbound custom i3 'Ctrl+Alt+t'
settings '<Alt><Control>t'
expect "modifier order doesn't matter" unbound custom sway 'Alt+Ctrl+t'
settings '<Control><Alt>y'
expect "a custom shortcut on other keys leaves Ctrl+Alt+t bound" \
    "bindsym Ctrl+Alt+t $cmd" custom sway 'Ctrl+Alt+t'

# Where neither regolith3 folder can be made, regolith-wm-partials falls back
# to the shipped partials; the key must stay bound there too, from a folder
# of the user's own in the temporary folder.
blocked=$work/blocked
mkdir -m 0700 "$blocked" "$blocked/run" "$blocked/home" "$blocked/tmp"
mkdir "$blocked/home/.cache"
touch "$blocked/run/regolith3" "$blocked/home/.cache/regolith3"
out=$(env -i PATH=/usr/bin:/bin HOME="$blocked/home" XDG_RUNTIME_DIR="$blocked/run" \
    TMPDIR="$blocked/tmp" XDG_DATA_DIRS="$work/no-data" XDG_CONFIG_HOME="$work/config" \
    GSETTINGS_SCHEMA_DIR="$work/schemas-none" GSETTINGS_BACKEND=keyfile \
    python3 -s "$HELPER" binding sway 'Ctrl+Alt+t' 2>"$work/stderr") || out="helper failed: $(cat "$work/stderr")"
temporary=$blocked/tmp/regolith3-terminal-alt-$(id -u)
if [ "$out" = "$temporary/sway" ] && grep -qxF "bindsym Ctrl+Alt+t $cmd" "$out" \
        && [ "$(stat -c %a "$temporary")" = 700 ]; then
    pass "without the regolith3 folders the binding goes to the temporary folder, owner-only"
else
    fail "without the regolith3 folders: printed '$out'"
fi

exit $status
