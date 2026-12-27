#!/bin/bash
# Check the opt-in navigation keys that can stop at the ends:
# - 30_navigation (regolith-wm-navigation, the default) keeps the window
#   manager's own workspace next|prev|next_on_output|prev_on_output and starts
#   nothing;
# - 30_navigation_workspace_step (regolith-wm-workspace-step) is the same
#   partial, except that the eight next and previous workspace keys are nop
#   bindings for rwm's workspace-step module, a comment about it and one line
#   that starts the rwm daemon;
# - the package ships the partial and the drop-in that switches the module
#   on, conflicts with regolith-wm-navigation, and is only suggested.
# Run from the top of the source tree (debian/rules runs it at build time).
set -eu

NAVIGATION=usr/share/regolith/common/config.d/30_navigation
VARIANT=usr/share/regolith/common/config.d/30_navigation_workspace_step
DROP_IN=usr/share/regolith/rwm/conf.d/30_navigation_workspace_step.toml
INSTALL=debian/regolith-wm-workspace-step.install
CONTROL=debian/control
status=0
fail() { echo "FAIL: $*"; status=1; }
pass() { echo "ok: $*"; }

stanza() { awk -v p="$1" '$0 == "Package: " p {s = 1; next} s && /^$/ {exit} s' "$CONTROL"; }
# The value of a field of a stanza, folded onto one line.
field() {
    awk -v f="$2:" '$1 == f {s = 1; sub(/^[^:]*:/, ""); print; next}
        s && /^[ \t]/ {print; next} {s = 0}' <<< "$1" | tr -s ' \t\n' ' '
}

for resource in ws_next ws_next2 ws_next_on_output ws_next_on_output2 \
    ws_prev ws_prev2 ws_prev_on_output ws_prev_on_output2; do
    direction=${resource#ws_}
    direction=${direction%2}
    line=$(grep -E "^bindsym .*\\\$wm\\.binding\\.$resource " "$NAVIGATION" || true)
    if [[ $line == *" workspace $direction" ]]; then
        pass "30_navigation: $resource runs workspace $direction"
    else
        fail "30_navigation: $resource: $line"
    fi
    line=$(grep -E "^bindsym .*\\\$wm\\.binding\\.$resource " "$VARIANT" || true)
    if [[ $line == *" nop rwm workspace-step $direction" ]]; then
        pass "30_navigation_workspace_step: $resource goes to rwm as $direction"
    else
        fail "30_navigation_workspace_step: $resource: $line"
    fi
done
if grep -qE '^[[:space:]]*(exec|exec_always)[[:space:]]|rwm|workspace-step' "$NAVIGATION"; then
    fail "30_navigation starts or names something: the default keys must stay native"
else
    pass "30_navigation starts nothing"
fi
n=$(grep -cx 'exec_always --no-startup-id exec rwm daemon' "$VARIANT" || true)
if [ "$n" = 1 ]; then
    pass "one line starts the rwm daemon"
else
    fail "expected one line that starts the rwm daemon, found $n"
fi

# Without its comment, the daemon line and with the native commands back,
# the variant is 30_navigation byte for byte.
restored=$(awk '
    /^# regolith-wm-workspace-step:/ {skip = 1}
    skip && /^$/ {skip = 0; next}
    /^# The rwm daemon carries out the presses/ {tail = 1}
    !skip && !tail' "$VARIANT" \
  | sed -E 's/ nop rwm workspace-step ((next|prev)(_on_output)?)$/ workspace \1/' \
  | sed -e :a -e '/^\n*$/{$d;N;ba' -e '}')
if [ "$restored" = "$(cat "$NAVIGATION")" ]; then
    pass "30_navigation_workspace_step differs from 30_navigation only in the eight keys"
else
    fail "30_navigation_workspace_step has drifted from 30_navigation:"
    diff <(cat "$NAVIGATION") <(printf '%s\n' "$restored") || true
fi

if [ "$(grep -vE '^[[:space:]]*(#|$)' "$DROP_IN")" = "$(printf '[workspace-step]\nenabled = true')" ]; then
    pass "the drop-in switches the workspace-step module on"
else
    fail "$DROP_IN does not just switch [workspace-step] on"
fi
for path in "$VARIANT" "$DROP_IN"; do
    if grep -qx "$path" "$INSTALL"; then
        pass "regolith-wm-workspace-step ships $path"
    else
        fail "regolith-wm-workspace-step does not ship $path"
    fi
done

package=$(stanza regolith-wm-workspace-step)
# Both partials bind the same keys, which i3 reports as an error: only one
# of the two packages can be installed.
if [ "$(field "$package" Conflicts)" = " regolith-wm-navigation " ]; then
    pass "regolith-wm-workspace-step conflicts with regolith-wm-navigation"
else
    fail "regolith-wm-workspace-step Conflicts: $(field "$package" Conflicts)"
fi
if [[ $(field "$package" Depends) == *" rwm (>= "* ]]; then
    pass "regolith-wm-workspace-step depends on rwm"
else
    fail "regolith-wm-workspace-step does not depend on rwm"
fi
navigation=$(stanza regolith-wm-navigation)
if [[ $(field "$navigation" Depends) == *python* ]]; then
    fail "regolith-wm-navigation depends on python: $(field "$navigation" Depends)"
else
    pass "regolith-wm-navigation needs no python"
fi
for root in regolith-i3-root-config regolith-sway-root-config; do
    root_stanza=$(stanza "$root")
    if [[ $(field "$root_stanza" Suggests) == *" regolith-wm-workspace-step "* ]] &&
        [[ $(field "$root_stanza" Depends)$(field "$root_stanza" Recommends) != *regolith-wm-workspace-step* ]]; then
        pass "$root only suggests regolith-wm-workspace-step"
    else
        fail "$root must suggest regolith-wm-workspace-step, and only suggest it"
    fi
done
# regolith-wm-config recommends the default keys, which the opt-in package
# stands in for once installed.
config=$(stanza regolith-wm-config)
if [[ $(field "$config" Recommends) == *" regolith-wm-navigation | regolith-wm-workspace-step,"* ]] &&
    [[ $(field "$config" Depends) != *regolith-wm-workspace-step* ]]; then
    pass "regolith-wm-config recommends regolith-wm-navigation first"
else
    fail "regolith-wm-config Recommends: $(field "$config" Recommends)"
fi

exit $status
