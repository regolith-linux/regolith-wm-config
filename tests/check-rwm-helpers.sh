#!/bin/bash
# Check that the default helpers run in rwm, with every user-facing interface
# of the Python helpers they replace:
# - each feature package ships, next to its partial, an rwm drop-in of the
#   same name (plus .toml) that switches its module on, and depends on rwm;
# - each of those partials starts the daemon with exec_always and starts no
#   Python helper;
# - the swap-focus key, its resource and the pid file it signals are kept;
# - the Python helpers stay installed for configurations that start them.
# Run from the top of the source tree (debian/rules runs it at build time).
set -eu

SUPER=$'\xef\x85\xba'  # U+F17A, the glyph the keybinding viewer lines use
status=0
fail() { echo "FAIL: $*"; status=1; }
pass() { echo "ok: $*"; }

stanza() { sed -n "/^Package: $1\$/,/^\$/p" debian/control; }

# package, partial, drop-in module table, Python helper left installed
while read -r package partial table helper; do
  name=${partial##*/}
  dropin=usr/share/regolith/rwm/conf.d/$name.toml
  install=debian/$package.install
  if [ -f "$dropin" ] && grep -qxF "[$table]" "$dropin" \
      && grep -qxF "enabled = true" "$dropin"; then
    pass "$dropin switches [$table] on"
  else
    fail "$dropin doesn't switch [$table] on"
  fi
  if [ "$(grep -cvE '^[[:space:]]*(#|$)' "$dropin")" = 2 ]; then
    pass "$dropin sets nothing else"
  else
    fail "$dropin sets more than [$table] enabled = true"
  fi
  for path in "$partial" "$dropin"; do
    if grep -qxF "$path" "$install"; then
      pass "$package installs $path"
    else
      fail "$install lacks $path"
    fi
  done
  if [ "$(grep -cxF 'exec_always --no-startup-id exec rwm daemon' "$partial")" = 1 ]; then
    pass "$name starts the rwm daemon once, with exec_always"
  else
    fail "$name lacks one 'exec_always --no-startup-id exec rwm daemon' line"
  fi
  if grep -vE '^[[:space:]]*#' "$partial" | grep -qw -- "$helper"; then
    fail "$name still starts $helper"
  else
    pass "$name doesn't start $helper"
  fi
  if stanza "$package" | grep -qE '^[[:space:]]+rwm \(>= [0-9.]+\),?$'; then
    pass "$package depends on rwm"
  else
    fail "$package doesn't depend on rwm"
  fi
done <<'EOF'
regolith-wm-swap-focus usr/share/regolith/common/config.d/40_i3-swap-focus focus i3-swap-focus
regolith-i3-workspace-memory usr/share/regolith/i3/config.d/40_workspace-memory workspace-memory regolith-i3-workspace-memory
regolith-i3-touchpad-gestures usr/share/regolith/i3/config.d/61_touchpad_gestures gestures regolith-i3-touchpad-gestures
EOF

# The base, root config and session packages don't need rwm.
needing=$(python3 - <<'PY'
import re
for stanza in open("debian/control").read().split("\n\n"):
    fields = dict(re.findall(r"^([A-Za-z-]+):((?:.*\n?(?:[ \t].*\n?)*))", stanza, re.M))
    depends = re.split(r"[,|]", fields.get("Depends", "") + "," + fields.get("Pre-Depends", ""))
    if any(re.match(r"\s*rwm(\s|\(|$)", d) for d in depends):
        print(fields["Package"].strip())
PY
)
others=$(printf '%s\n' "$needing" | grep -xE 'regolith-wm-config|regolith-(i3|sway)-(root-config|session)' || true)
if [ -z "$others" ]; then
  pass "the base, root config and session packages don't depend on rwm"
else
  fail "these packages depend on rwm: $others"
fi

# The Python helpers stay installed, for configurations that start them.
if stanza regolith-wm-swap-focus | grep -qE '^[[:space:]]+i3-swap-focus,?$'; then
  pass "regolith-wm-swap-focus keeps i3-swap-focus installed"
else
  fail "regolith-wm-swap-focus no longer depends on i3-swap-focus"
fi
for helper in regolith-i3-workspace-memory regolith-i3-touchpad-gestures; do
  if grep -qxF "scripts/$helper usr/bin" "debian/$helper.install"; then
    pass "$helper is still installed"
  else
    fail "debian/$helper.install no longer installs scripts/$helper"
  fi
done

# The swap-focus key, its resource and the pid file users signal are kept.
partial=usr/share/regolith/common/config.d/40_i3-swap-focus
for line in \
  "## Navigate // Last Focused Window // <$SUPER> . ##" \
  'set_from_resource $wm.binding.swap_focus wm.binding.swap_focus period' \
  'bindsym $mod+$wm.binding.swap_focus exec --no-startup-id pkill -USR1 -F "${XDG_RUNTIME_DIR}/swap_focus.pid"'; do
  if grep -qxF "$line" "$partial"; then
    pass "40_i3-swap-focus keeps: $line"
  else
    fail "40_i3-swap-focus lacks: $line"
  fi
done

exit $status
