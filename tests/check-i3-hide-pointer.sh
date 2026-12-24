#!/bin/bash
# Check the i3 pointer hiding of regolith-i3-unclutter, done by rwm's
# hide-pointer module:
# - the i3 partial reads the sway session's wm.hide_cursor.* Xresources with
#   the same defaults, and hands them to `rwm hide-pointer` with exec_always,
#   expanding the timout fallback that i3 leaves alone in a default;
# - wm.program.unclutter still names another pointer hider, started once,
#   which leaves the module idle; its default is `true`;
# - the partial starts the rwm daemon, and the package's drop-in of the same
#   name switches the hide-pointer module on, and nothing else;
# - the package ships the partial and the drop-in and no program, depends on
#   rwm, not on Python or unclutter-xfixes, and only recommends
#   unclutter-xfixes;
# - the sway partial still uses sway's own hide_cursor with the same
#   resources.
# The hiding itself is rwm's, and tested there.
# Run from the top of the source tree (debian/rules runs it at build time).
set -eu

PARTIAL=usr/share/regolith/i3/config.d/86_unclutter
SWAY=usr/share/regolith/sway/config.d/86_unclutter
DROPIN=usr/share/regolith/rwm/conf.d/86_unclutter.toml
INSTALL=debian/regolith-i3-unclutter.install
status=0
fail() { echo "FAIL: $*"; status=1; }
pass() { echo "ok: $*"; }
stanza() { sed -n "/^Package: $1\$/,/^\$/p" debian/control; }
field() { stanza "$1" | sed -n "/^$2:/,/^[A-Z]/p" | sed '$!b;/^[A-Z]/d'; }
# The partial with continuation lines joined.
joined() { sed -e ':a' -e '/\\$/N; s/\\\n[[:space:]]*//; ta' "$1"; }

for line in \
  'set_from_resource $wm.hide_cursor.timout wm.hide_cursor.timout 5000' \
  'set_from_resource $wm.hide_cursor.timeout wm.hide_cursor.timeout $wm.hide_cursor.timout' \
  'set_from_resource $wm.hide_cursor.show_when_typing wm.hide_cursor.show_when_typing enable'; do
  grep -qxF "$line" "$PARTIAL" && pass "i3 reads: ${line#set_from_resource }" || fail "$PARTIAL lacks: $line"
  grep -qxF "$line" "$SWAY" && pass "sway reads it the same way" || fail "$SWAY lacks: $line"
done
grep -qxF 'seat * hide_cursor $wm.hide_cursor.timeout' "$SWAY" \
  && grep -qxF 'seat * hide_cursor when-typing $wm.hide_cursor.show_when_typing' "$SWAY" \
  && pass "sway still hides the pointer itself" || fail "the sway partial changed"

command="exec_always --no-startup-id rwm hide-pointer --variable 'wm.hide_cursor.timout=\$wm.hide_cursor.timout' --timeout '\$wm.hide_cursor.timeout' --when-typing '\$wm.hide_cursor.show_when_typing' --replaced-by '\$wm.program.unclutter'"
joined "$PARTIAL" | grep -qxF "$command" \
  && pass "rwm hide-pointer gets the resources with exec_always" || fail "$PARTIAL lacks: $command"
grep -qxF 'set_from_resource $wm.program.unclutter wm.program.unclutter true' "$PARTIAL" \
  && grep -qxF 'exec --no-startup-id $wm.program.unclutter' "$PARTIAL" \
  && pass "wm.program.unclutter still starts another hider once, true by default" \
  || fail "wm.program.unclutter isn't handled as expected"
grep -qxF 'exec_always --no-startup-id exec rwm daemon' "$PARTIAL" \
  && pass "the partial starts the rwm daemon" || fail "the partial doesn't start the rwm daemon"
[ "$(joined "$PARTIAL" | grep -c '^exec')" = 3 ] \
  && pass "the partial starts nothing else" || fail "the partial starts something else"
if grep -vE '^[[:space:]]*#' "$PARTIAL" | grep -qE 'regolith-i3-hide-pointer|/usr/bin/unclutter'; then
  fail "the partial still starts a Python helper or unclutter by default"
else
  pass "the partial starts no Python helper and no unclutter by default"
fi

if grep -qxF "[hide-pointer]" "$DROPIN" && grep -qxF "enabled = true" "$DROPIN" \
    && [ "$(grep -cvE '^[[:space:]]*(#|$)' "$DROPIN")" = 2 ]; then
  pass "$DROPIN switches the hide-pointer module on, and sets nothing else"
else
  fail "$DROPIN doesn't just switch [hide-pointer] on"
fi
[ "$(basename "$DROPIN" .toml)" = "$(basename "$PARTIAL")" ] \
  && pass "the drop-in is named after the partial" || fail "the drop-in isn't named after the partial"
for f in "$PARTIAL" "$DROPIN"; do
  grep -qxF "$f" "$INSTALL" && pass "$INSTALL lists $f" || fail "$INSTALL lacks $f"
done
if [ "$(grep -cv '^$' "$INSTALL")" = 2 ]; then pass "the package installs no program"
else fail "$INSTALL lists more than the partial and the drop-in"; fi
[ -e scripts/regolith-i3-hide-pointer ] && fail "scripts/regolith-i3-hide-pointer is in the tree" \
  || pass "there is no Python helper in the tree"

depends=$(field regolith-i3-unclutter Depends)
for dep in regolith-wm-config 'rwm (>= '; do
  printf '%s\n' "$depends" | grep -qF -- "$dep" && pass "regolith-i3-unclutter depends on ${dep% (*}" \
    || fail "regolith-i3-unclutter doesn't depend on $dep"
done
for dep in unclutter-xfixes python3 libx11-6 libxi6 libxfixes3; do
  printf '%s\n' "$depends" | grep -qw -- "$dep" && fail "regolith-i3-unclutter depends on $dep" \
    || pass "regolith-i3-unclutter doesn't depend on $dep"
done
# Recommends, not Suggests: apt keeps a recommended package that was
# installed automatically, so upgraded systems keep unclutter for a
# wm.program.unclutter that runs it; nothing starts it by default.
field regolith-i3-unclutter Recommends | grep -qw unclutter-xfixes \
  && pass "regolith-i3-unclutter recommends unclutter-xfixes, for wm.program.unclutter" \
  || fail "regolith-i3-unclutter doesn't recommend unclutter-xfixes"

exit $status
