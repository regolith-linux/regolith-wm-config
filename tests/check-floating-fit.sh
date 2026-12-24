#!/bin/bash
# Check regolith-wm-floating-fit, which keeps floating windows inside their
# output in i3 and sway through rwm's floating-fit module:
# - the common partial starts the rwm daemon, and nothing else; the package's
#   drop-in of the same name switches the floating-fit module on, and nothing
#   else;
# - the package ships the partial and the drop-in, and no program; it depends
#   on rwm and regolith-wm-config, not on Python;
# - both root configurations recommend it.
# The fitting itself is rwm's, and tested there.
# Run from the top of the source tree (debian/rules runs it at build time).
set -eu

PARTIAL=usr/share/regolith/common/config.d/45_floating-window-fit
DROPIN=usr/share/regolith/rwm/conf.d/45_floating-window-fit.toml
INSTALL=debian/regolith-wm-floating-fit.install
status=0
fail() { echo "FAIL: $*"; status=1; }
pass() { echo "ok: $*"; }
stanza() { sed -n "/^Package: $1\$/,/^\$/p" debian/control; }
field() { stanza "$1" | sed -n "/^$2:/,/^[A-Z]/p" | sed '$!b;/^[A-Z]/d'; }

[ "$(grep -c '^exec' "$PARTIAL")" = 1 ] \
  && grep -qxF 'exec_always --no-startup-id exec rwm daemon' "$PARTIAL" \
  && pass "the partial starts the rwm daemon, and nothing else" || fail "the daemon isn't started as expected"
if grep -vE '^[[:space:]]*#' "$PARTIAL" | grep -qE 'regolith-wm-floating-fit|set_from_resource'; then
  fail "the partial still runs the Python helper or reads its resource"
else
  pass "the partial runs no Python helper"
fi
grep -qF "$DROPIN" "$PARTIAL" && grep -qF 'max_size' "$PARTIAL" \
  && pass "the partial's comment names the drop-in and max_size" || fail "the partial doesn't say how to change the cap"

if grep -qxF "[floating-fit]" "$DROPIN" && grep -qxF "enabled = true" "$DROPIN" \
    && [ "$(grep -cvE '^[[:space:]]*(#|$)' "$DROPIN")" = 2 ]; then
  pass "$DROPIN switches the floating-fit module on, and sets nothing else"
else
  fail "$DROPIN doesn't just switch [floating-fit] on"
fi
# The drop-in is named after the partial, so that switching the partial off
# per user can switch the module off too.
[ "$(basename "$DROPIN" .toml)" = "$(basename "$PARTIAL")" ] \
  && pass "the drop-in is named after the partial" || fail "the drop-in isn't named after the partial"

for f in "$PARTIAL" "$DROPIN"; do
  grep -qxF "$f" "$INSTALL" && pass "$INSTALL lists $f" || fail "$INSTALL lacks $f"
done
if [ "$(grep -cv '^$' "$INSTALL")" = 2 ]; then pass "the package installs no program"
else fail "$INSTALL lists more than the partial and the drop-in"; fi
[ -e scripts/regolith-wm-floating-fit ] && fail "scripts/regolith-wm-floating-fit is in the tree" \
  || pass "there is no Python helper in the tree"

grep -qx "Package: regolith-wm-floating-fit" debian/control \
  && pass "debian/control builds regolith-wm-floating-fit" || fail "debian/control lacks regolith-wm-floating-fit"
depends=$(field regolith-wm-floating-fit Depends)
for dep in regolith-wm-config 'rwm (>= '; do
  printf '%s\n' "$depends" | grep -qF -- "$dep" && pass "regolith-wm-floating-fit depends on ${dep% (*}" \
    || fail "regolith-wm-floating-fit doesn't depend on $dep"
done
for dep in python3 python3-xlib; do
  printf '%s\n' "$depends" | grep -qw -- "$dep" && fail "regolith-wm-floating-fit still depends on $dep" \
    || pass "regolith-wm-floating-fit doesn't depend on $dep"
done
for root in regolith-i3-root-config regolith-sway-root-config; do
  field "$root" Recommends | grep -qw regolith-wm-floating-fit \
    && pass "$root recommends regolith-wm-floating-fit" || fail "$root doesn't recommend regolith-wm-floating-fit"
done

exit $status
