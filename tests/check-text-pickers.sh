#!/bin/bash
# Check regolith-wm-text-pickers, the optional clipboard history and emoji
# picker on rwm:
# - the four Super keys have an Xresource, a default and a keybinding viewer
#   line, run the rwm picker and pass the look's ilia stylesheet;
# - the partial starts the rwm daemon, and the package's drop-in of the same
#   name switches the clipboard module on, and nothing else;
# - the package ships the partial, the drop-in and its documentation, depends
#   on rwm, ilia and unicode-data, and is only suggested by the root configs,
#   so nothing installs it by default.
# Run from the top of the source tree (debian/rules runs it at build time).
set -eu

PARTIAL=usr/share/regolith/common/config.d/83_text_pickers
DROPIN=usr/share/regolith/rwm/conf.d/83_text_pickers.toml
INSTALL=debian/regolith-wm-text-pickers.install
DOC="docs/text-pickers.md usr/share/doc/regolith-wm-text-pickers"
SUPER=$'\xef\x85\xba'  # U+F17A, the glyph the other viewer lines use
status=0
fail() { echo "FAIL: $*"; status=1; }
pass() { echo "ok: $*"; }
stanza() { sed -n "/^Package: $1\$/,/^\$/p" debian/control; }
field() { stanza "$1" | sed -n "/^$2:/,/^[A-Z]/p" | sed '$!b;/^[A-Z]/d'; }

# resource | default | command | viewer action | viewer keys
expected="clipboard.history|Ctrl+v|rwm clipboard pick|Clipboard History|<$SUPER><Ctrl> v
clipboard.delete|Ctrl+Shift+v|rwm clipboard delete|Delete from Clipboard History|<$SUPER><Ctrl><Shift> v
clipboard.clear|Ctrl+Shift+Delete|rwm clipboard clear|Clear Clipboard History|<$SUPER><Ctrl><Shift> Delete
emoji|Ctrl+e|rwm emoji|Emoji Picker|<$SUPER><Ctrl> e"

while IFS='|' read -r res default command action keys; do
  line="set_from_resource \$wm.binding.$res wm.binding.$res $default"
  grep -qxF "$line" "$PARTIAL" && pass "wm.binding.$res defaults to $default" \
    || fail "$PARTIAL lacks: $line"
  line="bindsym \$mod+\$wm.binding.$res exec --no-startup-id $command -t \$wm.text_pickers.ilia_stylesheet"
  grep -qxF "$line" "$PARTIAL" && pass "\$mod+\$wm.binding.$res runs '$command'" \
    || fail "$PARTIAL lacks: $line"
  grep -qxF "## Launch // $action // $keys ##" "$PARTIAL" \
    && pass "'$action' has a keybinding viewer line" \
    || fail "no keybinding viewer line '## Launch // $action // $keys ##'"
done <<< "$expected"

grep -qxF 'set_from_resource $wm.text_pickers.ilia_stylesheet ilia.stylesheet ${REGOLITH_NO_ILIA_STYLESHEET}' "$PARTIAL" \
  && pass "the pickers read ilia.stylesheet" || fail "the partial doesn't read ilia.stylesheet"
[ "$(grep -c '^exec' "$PARTIAL")" = 1 ] \
  && grep -qxF 'exec_always --no-startup-id exec rwm daemon' "$PARTIAL" \
  && pass "the partial starts the rwm daemon, and nothing else" || fail "the daemon isn't started as expected"
if grep -vE '^[[:space:]]*#' "$PARTIAL" | grep -qE 'regolith-(clipboard|emoji)'; then
  fail "the partial still runs the Python pickers"
else
  pass "the partial runs no Python picker"
fi

if grep -qxF "[clipboard]" "$DROPIN" && grep -qxF "enabled = true" "$DROPIN" \
    && [ "$(grep -cvE '^[[:space:]]*(#|$)' "$DROPIN")" = 2 ]; then
  pass "$DROPIN switches the clipboard module on, and sets nothing else"
else
  fail "$DROPIN doesn't just switch [clipboard] on"
fi

for f in "$PARTIAL" "$DROPIN"; do
  grep -qxF "$f" "$INSTALL" && pass "$INSTALL lists $f" || fail "$INSTALL lacks $f"
done
# The page goes through the .install file, not a .docs file, so that
# Regolith's Fedora packaging (generated from debian/*.install) ships it too.
grep -qxF "$DOC" "$INSTALL" && [ -s docs/text-pickers.md ] \
  && pass "the package ships docs/text-pickers.md in /usr/share/doc" || fail "$INSTALL doesn't ship docs/text-pickers.md"
[ ! -e debian/regolith-wm-text-pickers.docs ] && pass "no .docs file (Fedora's generator doesn't read them)" \
  || fail "debian/regolith-wm-text-pickers.docs is back"
if [ "$(grep -cv '^$' "$INSTALL")" = 3 ]; then pass "the package installs no program"
else fail "$INSTALL lists more than the partial, the drop-in and the page"; fi
for f in scripts/regolith-clipboard scripts/regolith-emoji; do
  [ -e "$f" ] && fail "$f is still in the tree" || pass "$f is gone"
done

depends=$(field regolith-wm-text-pickers Depends)
for dep in ilia regolith-wm-config 'rwm (>= ' unicode-data; do
  printf '%s\n' "$depends" | grep -qF -- "$dep" && pass "regolith-wm-text-pickers depends on ${dep% (*}" \
    || fail "regolith-wm-text-pickers doesn't depend on $dep"
done
for dep in python3 wl-clipboard xclip gir1.2-gtk-3.0; do
  printf '%s\n' "$depends" | grep -qw -- "$dep" && fail "regolith-wm-text-pickers still depends on $dep" \
    || pass "regolith-wm-text-pickers doesn't depend on $dep"
done
for root in regolith-i3-root-config regolith-sway-root-config; do
  field "$root" Suggests | grep -qw regolith-wm-text-pickers \
    && pass "$root suggests regolith-wm-text-pickers" || fail "$root doesn't suggest regolith-wm-text-pickers"
done
for kind in Depends Recommends; do
  if grep -vE '^Package: regolith-wm-text-pickers$' debian/control | python3 -c '
import re, sys
kind = sys.argv[1]
for stanza in sys.stdin.read().split("\n\n"):
    fields = dict(re.findall(r"^([A-Za-z-]+):((?:.*\n?(?:[ \t].*\n?)*))", stanza, re.M))
    if re.search(r"(^|[\s,|])regolith-wm-text-pickers([\s,(|]|$)", fields.get(kind, "")):
        sys.exit(1)' "$kind"; then
    pass "no package has regolith-wm-text-pickers in $kind"
  else
    fail "a package has regolith-wm-text-pickers in $kind"
  fi
done

exit $status
