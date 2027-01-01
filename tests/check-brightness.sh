#!/bin/bash
# Check regolith-wm-brightness, the brightness keys on rwm's brightness
# module:
# - both sessions start the rwm daemon and bind the brightness keys to
#   "nop rwm brightness up|down <step>" with the step resource, sway with
#   --locked, and nothing runs lightctl or the former Python service;
# - the package's drop-in switches the brightness module on, and nothing
#   else;
# - the package ships the i3 partial and the drop-in and no program, depends
#   on rwm and brightnessctl, recommends ddcutil, and the sessions pull it in.
# The module's own behaviour is tested in rwm.
# Run from the top of the source tree (debian/rules runs it at build time).
set -eu

I3=usr/share/regolith/i3/config.d/65_brightness_keybindings
SWAY=usr/share/regolith/sway/config.d/65_media_keybindings
DROPIN=usr/share/regolith/rwm/conf.d/65_brightness_keybindings.toml
INSTALL=debian/regolith-wm-brightness.install
status=0
fail() { echo "FAIL: $*"; status=1; }
pass() { echo "ok: $*"; }
stanza() { sed -n "/^Package: $1\$/,/^\$/p" debian/control; }
field() { stanza "$1" | sed -n "/^$2:/,/^[A-Z]/p" | sed '$!b;/^[A-Z]/d'; }

expect() {  # file, description, exact line
  grep -qxF "$3" "$1" && pass "$2" || fail "${1##*/} lacks: $3"
}

expect "$I3" "i3 reads the step" \
  'set_from_resource $wm.media.brightness.step wm.media.brightness.step 5'
expect "$SWAY" "sway reads the step" \
  'set_from_resource $wm.media.brightness.step wm.media.brightness.step 5'
expect "$I3" "i3 starts the rwm daemon" 'exec_always --no-startup-id exec rwm daemon'
expect "$SWAY" "sway starts the rwm daemon" 'exec_always exec rwm daemon'
for key in Up:up Down:down; do
  expect "$I3" "i3 binds XF86MonBrightness${key%:*} to the module" \
    "bindsym XF86MonBrightness${key%:*} nop rwm brightness ${key#*:} \$wm.media.brightness.step"
  expect "$SWAY" "sway binds XF86MonBrightness${key%:*} to the module, on the lock screen too" \
    "bindsym --locked XF86MonBrightness${key%:*} nop rwm brightness ${key#*:} \$wm.media.brightness.step"
done
for partial in "$I3" "$SWAY"; do
  if grep -vE '^[[:space:]]*#' "$partial" | grep -qE 'lightctl|regolith-brightness|ddc\.exclude'; then
    fail "$partial still runs lightctl or the Python brightness service"
  else
    pass "${partial##*/} runs neither lightctl nor the Python brightness service"
  fi
done
[ "$(grep -c 'XF86MonBrightness' "$I3")" = 2 ] && [ "$(grep -c 'XF86MonBrightness' "$SWAY")" = 2 ] \
  && pass "each session binds the two brightness keys once" \
  || fail "the brightness keys are bound more than once"

if grep -qxF "[brightness]" "$DROPIN" && grep -qxF "enabled = true" "$DROPIN" \
    && [ "$(grep -cvE '^[[:space:]]*(#|$)' "$DROPIN")" = 2 ]; then
  pass "$DROPIN switches the brightness module on, and sets nothing else"
else
  fail "$DROPIN doesn't just switch [brightness] on"
fi
if python3 -c 'import tomllib' 2>/dev/null; then
  python3 -c '
import sys, tomllib
with open(sys.argv[1], "rb") as fh:
    data = tomllib.load(fh)
sys.exit(0 if data == {"brightness": {"enabled": True}} else 1)' "$DROPIN" \
    && pass "the drop-in reads as TOML" || fail "$DROPIN doesn't read as [brightness] enabled = true"
else
  echo "skip: no tomllib to read the drop-in with"
fi

for f in "$I3" "$DROPIN"; do
  grep -qxF "$f" "$INSTALL" && pass "$INSTALL lists $f" || fail "$INSTALL lacks $f"
done
# Regolith's Fedora packaging (generated from debian/*.install) ships it too.
[ "$(grep -cv '^$' "$INSTALL")" = 2 ] && pass "the package installs no program" \
  || fail "$INSTALL lists more than the partial and the drop-in"
for f in scripts/regolith-brightness scripts/regolith-brightnessd; do
  [ -e "$f" ] && fail "$f is still in the tree" || pass "$f is gone"
done

depends=$(field regolith-wm-brightness Depends)
for dep in regolith-wm-config brightnessctl 'rwm (>= '; do
  printf '%s\n' "$depends" | grep -qF -- "$dep" && pass "regolith-wm-brightness depends on ${dep% (*}" \
    || fail "regolith-wm-brightness doesn't depend on $dep"
done
for dep in python3 python3-gi gir1.2-glib-2.0; do
  printf '%s\n' "$depends" | grep -qw -- "$dep" && fail "regolith-wm-brightness still depends on $dep" \
    || pass "regolith-wm-brightness doesn't depend on $dep"
done
field regolith-wm-brightness Recommends | grep -qw ddcutil \
  && pass "regolith-wm-brightness recommends ddcutil" || fail "regolith-wm-brightness doesn't recommend ddcutil"
field regolith-sway-media-keys Depends | grep -qw regolith-wm-brightness \
  && pass "regolith-sway-media-keys depends on regolith-wm-brightness" \
  || fail "regolith-sway-media-keys doesn't depend on regolith-wm-brightness"
field regolith-i3-root-config Recommends | grep -qw regolith-wm-brightness \
  && pass "regolith-i3-root-config recommends regolith-wm-brightness" \
  || fail "regolith-i3-root-config doesn't recommend regolith-wm-brightness"

exit $status
