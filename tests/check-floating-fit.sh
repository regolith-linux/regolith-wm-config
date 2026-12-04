#!/bin/bash
# Check regolith-wm-floating-fit, which keeps floating windows inside their
# output in i3 and sway:
# - its package installs the helper and the common partial, and both root
#   configurations recommend it;
# - the partial reads wm.floatingwindow.max_size with set_from_resource and
#   starts the helper with exec_always, so restarts and reloads apply new
#   values;
# - the cap parses pixels and whole percentages, rejects other values, and is
#   never larger than the usable area;
# - fitting shrinks frames to the cap (rounded to size increments), keeps the
#   minimum size flush with the area's start, centres what it shrank or what
#   stuck out, and leaves windows that fit and user-sized windows alone;
# - on sway, the press that applies a native window's minimum size goes to
#   its bottom-right border corner, and only where that is safe.
# Run from the top of the source tree (debian/rules runs it at build time).
set -eu

HELPER=$PWD/scripts/regolith-wm-floating-fit
PARTIAL=usr/share/regolith/common/config.d/45_floating-window-fit
status=0
fail() { echo "FAIL: $*"; status=1; }
pass() { echo "ok: $*"; }

if [ -x "$HELPER" ]; then pass "the helper is executable"; else fail "$HELPER is not executable"; fi
for entry in "scripts/regolith-wm-floating-fit usr/bin" "$PARTIAL"; do
  if grep -qxF "$entry" debian/regolith-wm-floating-fit.install; then
    pass "regolith-wm-floating-fit installs ${entry%% *}"
  else
    fail "debian/regolith-wm-floating-fit.install lacks $entry"
  fi
done
if grep -qx "Package: regolith-wm-floating-fit" debian/control; then
  pass "debian/control builds regolith-wm-floating-fit"
else
  fail "debian/control lacks regolith-wm-floating-fit"
fi
for dep in python3 python3-xlib; do
  if sed -n '/^Package: regolith-wm-floating-fit$/,/^$/p' debian/control | grep -qE "^ +$dep,?$"; then
    pass "regolith-wm-floating-fit depends on $dep"
  else
    fail "regolith-wm-floating-fit does not depend on $dep"
  fi
done
for wm in i3 sway; do
  if sed -n "/^Package: regolith-$wm-root-config\$/,/^\$/p" debian/control \
      | sed -n '/^Recommends:/,/^[A-Z]/p' | grep -q "regolith-wm-floating-fit"; then
    pass "regolith-$wm-root-config recommends regolith-wm-floating-fit"
  else
    fail "regolith-$wm-root-config does not recommend regolith-wm-floating-fit"
  fi
done
if grep -qxF 'set_from_resource $wm.floatingwindow.max_size wm.floatingwindow.max_size 100% x 100%' "$PARTIAL"; then
  pass "the partial reads wm.floatingwindow.max_size, 100% x 100% by default"
else
  fail "$PARTIAL doesn't read wm.floatingwindow.max_size"
fi
if grep -qxF "exec_always --no-startup-id regolith-wm-floating-fit '\$wm.floatingwindow.max_size'" "$PARTIAL"; then
  pass "the partial starts the helper with exec_always"
else
  fail "$PARTIAL doesn't start the helper with exec_always"
fi

python3 -B - "$HELPER" <<'PY' || status=1
import importlib.machinery
import importlib.util
import sys

loader = importlib.machinery.SourceFileLoader("fit", sys.argv[1])
spec = importlib.util.spec_from_loader("fit", loader)
fit = importlib.util.module_from_spec(spec)
loader.exec_module(fit)
failed = []


def check(name, got, expected):
    if got == expected:
        print(f"ok: {name}")
    else:
        print(f"FAIL: {name}: {got!r} != {expected!r}")
        failed.append(name)


def rect(x, y, w, h):
    return {"x": x, "y": y, "width": w, "height": h}


check("pixels and percentages", fit.parse_max_size(" 900 x 70% "), ((900, False), (70, True)))
check("none", fit.parse_max_size("None"), None)
for bad in ("bogus", "90.5% x 80%", "900 x", "900 x 600 x 400", "0 x 600", "-5 x 600", ""):
    try:
        fit.parse_max_size(bad)
    except ValueError:
        print(f"ok: {bad!r} is rejected")
    else:
        print(f"FAIL: {bad!r} is accepted")
        failed.append(bad)
area = rect(0, 26, 1280, 774)
check("percentages of the area", fit.resolve_cap(fit.parse_max_size("90% x 80%"), area), (1152, 619))
check("caps beyond the area", fit.resolve_cap(fit.parse_max_size("150% x 9999"), area), (1280, 774))
cap = (1280, 774)
none = fit.SizeHints()
check("a window that fits is left alone",
      fit.plan_fit(rect(340, 200, 602, 402), (600, 400), area, cap, none), None)
check("an oversized dialog is shrunk and centred",
      fit.plan_fit(rect(36, -63, 1209, 979), (1207, 977), area, cap, none), (35, 26, 1209, 774))
check("a window sticking out is centred",
      fit.plan_fit(rect(1100, 700, 602, 402), (600, 400), area, cap, none), (339, 212, 602, 402))
check("user-specified sizes are left alone",
      fit.plan_fit(rect(10, 10, 1502, 1002), (1500, 1000), area, cap, fit.SizeHints(user_size=True)),
      None)
steps = fit.SizeHints.from_wm_size_hints([64 | 512, 0, 0, 0, 0, 0, 0, 0, 0, 17, 23])
check("size increments round down",
      fit.plan_fit(rect(0, 0, 1806, 1211), (1804, 1209), area, cap, steps), (1, 32, 1277, 761))
minimum = fit.SizeHints.from_wm_size_hints([16, 0, 0, 0, 0, 1000, 900])
check("the minimum size wins, flush with the area's start",
      fit.plan_fit(rect(100, 0, 1002, 902), (1000, 900), area, cap, minimum), (139, 26, 1002, 902))
check("a minimum larger than the area starts at its top-left corner",
      fit.plan_fit(rect(-60, 100, 1402, 1002), (1400, 1000), area, (900, 400),
                   fit.SizeHints.from_wm_size_hints([16, 0, 0, 0, 0, 1400, 1000])),
      (0, 26, 1402, 1002))
check("the cap applies inside the area",
      fit.plan_fit(rect(340, 200, 602, 402), (600, 400), area, (500, 300), none), (390, 263, 500, 300))


class Shown:
    border, border_width, shown, above, area = "pixel", 1, True, [], area


check("sway: press on the bottom-right border corner",
      fit.corner_press((190, 213, 900, 400), Shown()), (1089, 612))
for name, change in (("no border", {"border": "none"}), ("a hidden workspace", {"shown": False}),
                     ("a window above", {"above": [rect(1000, 500, 200, 200)]})):
    check(f"sway: no press with {name}",
          fit.corner_press((190, 213, 900, 400), type("W", (Shown,), change)()), None)
check("sway: the press is on the middle of the pixel",
      fit.absolute_motion((1089, 612), rect(0, 0, 2560, 800)), (2179, 1225, 5120, 1600))
check("workspaces do not count as fullscreen",
      fit._has_fullscreen({"type": "workspace", "fullscreen_mode": 1, "nodes": []}), False)
sys.exit(1 if failed else 0)
PY

exit "$status"
