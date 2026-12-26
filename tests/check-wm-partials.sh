#!/bin/bash
# Check regolith-wm-partials, which gathers the partials in force for the
# root configurations:
# - both root configurations include its output, and regolith-wm-config, which
#   both root config packages depend on, installs it;
# - every include sway reads is one argument, as sway before 1.11 requires;
# - a user partial replaces shipped partials of the same name in the slot of
#   the first, an empty file or a link to /dev/null switches them off, and
#   the session folder wins over the common one;
# - entries that are not partials and remnant names are passed over;
# - each partial in force is written to a file of its own (one long file is
#   slow for i3), in a private folder per load, and the paths are printed in
#   order; older folders go; with nowhere to write, the shipped partials are
#   printed;
# - a shipped partial switched off by the user, or shipped for the other
#   session only, switches off the rwm drop-in of the same name for that
#   session, through an empty file in rwm's session folder, and only then.
# Run from the top of the source tree (debian/rules runs it at build time).
set -eu

HELPER=$PWD/scripts/regolith-wm-partials
status=0
fail() { echo "FAIL: $*"; status=1; }
pass() { echo "ok: $*"; }

# sway before 1.11 takes exactly one argument after include, so the sway
# line is quoted; i3 reads the rest of the line as the pattern.
declare -A include_line=(
  [i3]='include $(/usr/bin/regolith-wm-partials i3)'
  [sway]='include "$(/usr/bin/regolith-wm-partials sway)"'
)
for wm in i3 sway; do
  if grep -qxF "${include_line[$wm]}" "etc/regolith/$wm/config"; then
    pass "the $wm root config includes the partials in force"
  else
    fail "etc/regolith/$wm/config doesn't include regolith-wm-partials $wm as: ${include_line[$wm]}"
  fi
  if grep -qE '^include .*/config\.d/\*' "etc/regolith/$wm/config"; then
    fail "etc/regolith/$wm/config still includes a config.d folder directly"
  fi
done
# Every include that sway reads must be one argument: a word without blanks,
# or one quoted string.
bad_includes=$(grep -HnE '^[[:space:]]*include[[:space:]]' etc/regolith/sway/config \
    usr/share/regolith/common/config.d/* usr/share/regolith/sway/config.d/* \
  | grep -vE ':[[:space:]]*include[[:space:]]+([^[:space:]"'\'']+|"[^"]*"|'\''[^'\'']*'\'')[[:space:]]*$' || true)
if [ -z "$bad_includes" ]; then
  pass "every include sway reads has one argument"
else
  fail "includes that sway before 1.11 rejects (more than one argument):"
  printf '  %s\n' "$bad_includes"
fi
# The keybinding viewer doesn't run the helper: it reads the files through the link.
if grep -qxF 'include $XDG_RUNTIME_DIR/regolith3/wm-partials/sway/*' etc/regolith/sway/config; then
  pass "the sway root config includes the partials through the link, for the keybinding viewer"
else
  fail "etc/regolith/sway/config lacks the include through the link"
fi
if grep -qxF "scripts/regolith-wm-partials /usr/bin" debian/install; then
  pass "regolith-wm-config installs the helper"
else
  fail "debian/install lacks the helper"
fi
if [ -x "$HELPER" ]; then pass "the helper is executable"; else fail "$HELPER is not executable"; fi
# The root configs need the helper of their own version: an older
# regolith-wm-config without it would leave the session with no partials.
same_version="regolith-wm-config (= \${binary:Version})"
for wm in i3 sway; do
  if sed -n "/^Package: regolith-$wm-root-config\$/,/^\$/p" debian/control \
      | grep -qF "$same_version"; then
    pass "regolith-$wm-root-config depends on regolith-wm-config of its version"
  else
    fail "regolith-$wm-root-config lacks $same_version"
  fi
done

work=$(mktemp -d)
trap 'chmod -R u+rwx "$work"; rm -rf "$work"' EXIT

PYTHONDONTWRITEBYTECODE=1 python3 - "$HELPER" "$work" <<'PY' || status=1
import importlib.machinery, importlib.util, io, os, stat, subprocess, sys
loader = importlib.machinery.SourceFileLoader("wm_partials", sys.argv[1])
spec = importlib.util.spec_from_loader("wm_partials", loader)
p = importlib.util.module_from_spec(spec)
loader.exec_module(p)
work = sys.argv[2]
bad = 0
def check(desc, got, want):
    global bad
    if got == want:
        print("ok: " + desc)
    else:
        print("FAIL: %s: got %r, want %r" % (desc, got, want))
        bad = 1

dirs = {}
for layer in ("common", "wm", "user-common", "user-wm"):
    dirs[layer] = os.path.join(work, layer)
    os.mkdir(dirs[layer])
def put(layer, name, data=None):
    path = os.path.join(dirs[layer], name)
    with open(path, "wb") as handle:
        handle.write(name.encode() + b"\n" if data is None else data)
    return path
def link(layer, name, target):
    os.symlink(target, os.path.join(dirs[layer], name))
def loaded(user=True):
    shipped = [os.fsencode(dirs["common"]), os.fsencode(dirs["wm"])]
    users = [os.fsencode(dirs["user-common"]), os.fsencode(dirs["user-wm"])] if user else [None, None]
    return [c.decode().strip() for _path, c in p.effective_partials(shipped, users)]

for name in ("10_a", "20_b", "30_c", "40_d", "60_f", "70_g", "80_h"):
    put("common", name)
for name in ("20_b", "50_e", "55 space", "56_é"):
    put("wm", name)
put("common", "90_x~")
put("wm", ".hidden")
os.mkdir(os.path.join(dirs["wm"], "57_folder"))
os.mkfifo(os.path.join(dirs["wm"], "58_pipe"))
check("without user partials, shipped partials load in folder order",
      loaded(user=False),
      ["10_a", "20_b", "30_c", "40_d", "60_f", "70_g", "80_h", "20_b", "50_e", "55 space", "56_é"])
shipped_dirs = [os.fsencode(dirs["common"]), os.fsencode(dirs["wm"])]
check("the fallback lists the same shipped partials, in the same order",
      [os.path.basename(path).decode() for path in p.shipped_paths(shipped_dirs)],
      ["10_a", "20_b", "30_c", "40_d", "60_f", "70_g", "80_h", "20_b", "50_e", "55 space", "56_é"])
check("each partial comes under its source and ends with a newline",
      [p.render(b"/a/10_x", b"set $x 1"), p.render(b"/b/20_y", b"set $y 2\n")],
      [b"# /a/10_x\nset $x 1\n", b"# /b/20_y\nset $y 2\n"])

put("user-common", "20_b", b"user 20_b\n")       # replaces both shipped 20_b, once
put("user-common", "30_c", b"")                   # switches off
link("user-common", "40_d", "/dev/null")          # switches off
put("user-common", "50_e", b"common 50_e\n")
put("user-wm", "50_e", b"wm 50_e\n")              # session folder wins
put("user-common", "05_new", b"new common\n")
put("user-wm", "01_new", b"new wm\n")
put("user-common", "08_both", b"common 08\n")
put("user-wm", "08_both", b"")                    # session switch-off hides the common one
put("user-wm", "55 space", b"user space\n")
put("user-common", "56_é", b"user unicode\n")
target = put("user-wm", ".target", b"through links\n")
link("user-wm", ".middle", target)
link("user-wm", "70_g", os.path.join(dirs["user-wm"], ".middle"))
empty = put("user-wm", ".empty", b"")
link("user-wm", "80_h", empty)                    # a link to an empty file is nothing
link("user-common", "10_a", "missing")            # dangling: passed over
os.mkdir(os.path.join(dirs["user-wm"], "60_f"))   # folder: passed over
put("user-common", "60_f", b"common 60_f\n")      # ... so the common one is used
os.mkfifo(os.path.join(dirs["user-common"], "90_pipe"))
link("user-common", "91_loop", "91_loop")
link("user-common", "93_device", "/dev/zero")
for name in ("20_b.dpkg-old", "20_b.rpmnew", "20_b.rpmsave", "20_b.bak", "#20_b#", ".20_b", "20_b.swp"):
    put("user-common", name, b"junk\n")
check("user partials replace, switch off and follow the shipped ones",
      loaded(),
      ["10_a", "user 20_b", "common 60_f", "through links", "80_h", "wm 50_e",
       "user space", "user unicode", "new common", "new wm"])

# rwm drop-ins follow their partials: only a switch-off counts, and only for
# a shipped partial that has a drop-in of the same name.
check("the shipped partials switched off",
      p.switched_off([os.fsencode(dirs["common"]), os.fsencode(dirs["wm"])],
                     [os.fsencode(dirs["user-common"]), os.fsencode(dirs["user-wm"])]),
      [b"30_c", b"40_d"])
os.mkdir(os.path.join(work, "other"))
for name in ("20_b", "61_other"):     # 20_b is shipped here too: it stays on
    open(os.path.join(work, "other", name), "wb").close()
check("the other session's partials are off too, unless this session ships them",
      p.switched_off([os.fsencode(dirs["common"]), os.fsencode(dirs["wm"])],
                     [None, None], [os.fsencode(os.path.join(work, "other"))]),
      [b"61_other"])
rwm_shipped = os.path.join(work, "rwm-shipped")
os.mkdir(rwm_shipped)
for name in ("20_b.toml", "30_c.toml", "40_d.toml", "99_z.toml"):
    open(os.path.join(rwm_shipped, name), "wb").close()
base = os.fsencode(os.path.join(work, "rwm-run"))
os.mkdir(base, 0o700)
session = os.path.join(base, b"regolith/rwm/i3/conf.d")
def sync(names):
    p.sync_rwm_switches(b"i3", names, base, os.fsencode(rwm_shipped))
    return sorted(os.listdir(session)) if os.path.isdir(session) else None
check("nothing is switched off, nothing is written", sync([]), None)
check("a switched-off partial switches its drop-in off",
      sync([b"30_c", b"40_d", b"50_e"]), [b"30_c.toml", b"40_d.toml"])
check("the files are empty and private",
      [(os.path.getsize(os.path.join(session, n)), stat.S_IMODE(os.stat(os.path.join(session, n)).st_mode) & 0o077)
       for n in sorted(os.listdir(session))], [(0, 0), (0, 0)])
with open(os.path.join(session, b"50_mine.toml"), "wb") as handle:
    handle.write(b"[focus]\nenabled = true\n")
check("a partial back in force gets its drop-in back; other files stay",
      sync([b"40_d"]), [b"40_d.toml", b"50_mine.toml"])
check("the other session's folder is not touched",
      os.path.exists(os.path.join(base, b"regolith/rwm/sway")), False)
outside = os.path.join(work, "outside.toml")
with open(outside, "wb") as handle:
    handle.write(b"keep\n")
os.symlink(outside, os.path.join(os.fsdecode(session), "20_b.toml"))
sync([b"20_b", b"40_d"])
check("a link left in the session folder is replaced, never written through",
      (open(outside, "rb").read(), os.path.islink(os.path.join(session, b"20_b.toml")),
       os.path.getsize(os.path.join(session, b"20_b.toml"))), (b"keep\n", False, 0))

env = {"PATH": os.environ.get("PATH", "/usr/bin:/bin"),
       "HOME": os.path.join(work, "home"), "XDG_RUNTIME_DIR": os.path.join(work, "run")}
os.mkdir(env["XDG_RUNTIME_DIR"], 0o700)
def run(**over):
    e = dict(env)
    e.update(over)
    e = {k: v for k, v in e.items() if v is not None}
    return subprocess.run([sys.argv[1], "sway"], env=e, capture_output=True, text=True)
base = os.path.join(env["XDG_RUNTIME_DIR"], "regolith3", "wm-partials")
os.makedirs(base, 0o700)
with open(os.path.join(base, "sway"), "w") as handle:   # what earlier versions wrote
    handle.write("old\n")
first = run()
out = first.stdout.split()
# Each file ends with a newline, also for a partial that doesn't (sway's 35_gaps)
want = [(c if c.endswith(b"\n") else c + b"\n").decode() for _path, c in p.effective_partials(
    [b"/usr/share/regolith/common/config.d", b"/usr/share/regolith/sway/config.d"],
    [os.fsencode(os.path.join(env["HOME"], ".config/regolith3", layer, "config.d")) for layer in ("common-wm", "sway")])]
check("the helper prints one file per partial, in one folder in the runtime folder",
      (len(out), len({os.path.dirname(path) for path in out}), os.path.dirname(os.path.dirname(out[0])) if out else None),
      (max(len(want), 1), 1, base))
check("each file holds one partial under its source",
      [open(path, "rb").read().split(b"\n", 1)[1].decode() for path in out] if want else [""], want or [""])
check("the folder and the files are private",
      [stat.S_IMODE(os.stat(path).st_mode) & 0o077 for path in [os.path.dirname(out[0])] + out],
      [0] * (len(out) + 1))
check("the link sway points at the folder, replacing the file earlier versions wrote",
      (os.path.islink(os.path.join(base, "sway")), os.path.realpath(os.path.join(base, "sway"))),
      (True, os.path.realpath(os.path.dirname(out[0]))))
folders = [os.path.dirname(run().stdout.split()[0]) for _ in range(3)]
check("every load writes a folder of its own", len(set(folders + [os.path.dirname(out[0])])), 4)
check("the folder of the load before is kept, older ones are removed",
      sorted(os.listdir(base)), sorted([os.path.basename(f) for f in folders[-2:]] + ["sway"]))
check("the link follows the newest folder", os.path.realpath(os.path.join(base, "sway")),
      os.path.realpath(folders[-1]))
os.makedirs(os.path.join(env["HOME"], ".config/regolith3/sway/config.d"), exist_ok=True)
tiny = os.path.join(env["HOME"], ".config/regolith3/sway/config.d", "99_mine")
with open(tiny, "w") as handle:
    handle.write("set $mine 1")
mine = run().stdout.split()
check("a user partial gets a file of its own, last",
      open(mine[-1], "rb").read(), ("# %s\nset $mine 1\n" % tiny).encode())
os.unlink(tiny)
check("an unknown session is refused",
      subprocess.run([sys.argv[1], "x"], capture_output=True).returncode, 2)
os.makedirs(env["HOME"], 0o700, exist_ok=True)
check("without a runtime folder the files go under the home",
      os.path.dirname(os.path.dirname(run(XDG_RUNTIME_DIR=None).stdout.split()[0])),
      os.path.join(env["HOME"], ".cache", "regolith3", "wm-partials"))
fallback = run(XDG_RUNTIME_DIR=None, HOME=None)
check("with nowhere to write, the shipped partials are printed",
      fallback.stdout.split(), [os.fsdecode(path) for path in p.shipped_paths(
          [b"/usr/share/regolith/common/config.d", b"/usr/share/regolith/sway/config.d"])])

# A home that is not valid UTF-8 gets its partials too
odd_home = os.path.join(os.fsencode(work), b"h\xff")
os.mkdir(odd_home, 0o700)
odd = subprocess.run([sys.argv[1], "i3"], capture_output=True,
                     env={b"PATH": b"/usr/bin:/bin", b"LANG": b"C.UTF-8", b"HOME": odd_home})
check("a home that isn't UTF-8 works",
      (odd.returncode, os.path.dirname(os.path.dirname(odd.stdout.split()[0])) if odd.stdout.split() else None),
      (0, os.path.join(odd_home, b".cache/regolith3/wm-partials")))


# Any error while gathering the partials falls back to the shipped ones
def broken(*_args):
    raise ValueError("broken")


saved = p.effective_partials, sys.stdout, sys.stderr
p.effective_partials = broken
sys.stdout, sys.stderr = io.TextIOWrapper(io.BytesIO()), io.StringIO()
try:
    status_code = p.main(["regolith-wm-partials", "i3"])
    sys.stdout.flush()
    printed, warned = sys.stdout.buffer.getvalue(), sys.stderr.getvalue()
finally:
    p.effective_partials, sys.stdout, sys.stderr = saved
check("an error while gathering is reported", "regolith-wm-partials: broken" in warned, True)
check("an error while gathering falls back to the shipped partials",
      (status_code, printed.split()), (0, p.shipped_paths(
          [b"/usr/share/regolith/common/config.d", b"/usr/share/regolith/i3/config.d"])))
sys.exit(bad)
PY

exit $status
