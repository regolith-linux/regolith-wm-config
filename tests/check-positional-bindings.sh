#!/bin/bash
# Check regolith-wm-positional-bindings, the one-time conversion that keeps
# the shortcuts on their US key positions:
# - regolith-wm-config ships it, and the root configs don't run it;
# - a bindsym on a key that types a character becomes a bindcode on its US
#   key, the way each session reads bindsym; everything else stays as it is;
# - only shipped partials with such bindings get a copy, under their own
#   name, in the user session folder; the user's own partials are left alone;
# - running it again rewrites its copies and drops the ones no longer needed;
#   --remove deletes only its own files;
# - the copies of the real partials convert every such binding and change
#   nothing else.
# Run from the top of the source tree (debian/rules runs it at build time).
set -eu

HELPER=$PWD/scripts/regolith-wm-positional-bindings
status=0
fail() { echo "FAIL: $*"; status=1; }
pass() { echo "ok: $*"; }

if grep -qxF "scripts/regolith-wm-positional-bindings /usr/bin" debian/install; then
  pass "regolith-wm-config installs the conversion"
else
  fail "debian/install lacks the conversion"
fi
if [ -x "$HELPER" ]; then pass "the conversion is executable"; else fail "$HELPER is not executable"; fi
if grep -q positional etc/regolith/i3/config etc/regolith/sway/config; then
  fail "a root config runs the conversion: it is meant to run only when the user asks"
else
  pass "the root configs don't run the conversion"
fi

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
# Stand-ins for xrdb -query (i3) and trawldb --query (sway).
mkdir "$work/bin"
for tool in xrdb trawldb; do
  printf '#!/bin/sh\ncat "%s/resources"\n' "$work" > "$work/bin/$tool"
  chmod +x "$work/bin/$tool"
done
printf 'wm.binding.fullscreen: g\n' > "$work/resources"

PATH=$work/bin:$PATH HOME=$work/home PYTHONDONTWRITEBYTECODE=1 \
  python3 - "$HELPER" "$work" "$PWD" <<'PY' || status=1
import contextlib, importlib.machinery, importlib.util, io, os, sys
loader = importlib.machinery.SourceFileLoader("positional", sys.argv[1])
spec = importlib.util.spec_from_loader("positional", loader)
p = importlib.util.module_from_spec(spec)
loader.exec_module(p)
work, source = sys.argv[2], sys.argv[3]
bad = 0
def check(desc, got, want):
    global bad
    if got == want:
        print("ok: " + desc)
    else:
        print("FAIL: %s: got %r, want %r" % (desc, got, want))
        bad = 1
def put(path, text):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w") as handle:
        handle.write(text)
def run(*argv):
    out = io.StringIO()
    with contextlib.redirect_stdout(out):
        p.main(list(argv))
    return out.getvalue()
def body(path):  # a copy without its three header lines and the blank after them
    return "".join(open(path).readlines()[4:])

# --- a small tree ------------------------------------------------------------
p.SHIPPED = os.path.join(work, "shipped")
p.ROOT_CONFIG = os.path.join(work, "root-{}")
home = os.path.join(work, "home", ".config", "regolith3")
for wm in ("i3", "sway"):
    put(p.ROOT_CONFIG.format(wm),
        "set_from_resource $mod wm.mod Mod4\n"
        "set_from_resource $wm.binding.fullscreen wm.binding.fullscreen f\n"
        "set_from_resource $wm.binding.move_down wm.binding.move_down Shift+j\n")
keys = """## Navigate // Relative Window // <> k ##
bindsym $mod+k focus up
bindsym $mod+$wm.binding.fullscreen fullscreen toggle
bindsym $mod+$wm.binding.move_down move down
bindsym $mod+Shift+q kill
bindsym $mod+Return exec terminal
bindsym $mod+eacute exec no-us-key
bindsym --release $mod+1 workspace number 1
bindcode $mod+38 exec keycode
bindsym button3 floating toggle
bindsym Group1+$mod+j focus down
exec long \\
bindsym $mod+x is part of the exec above
mode "resize" {
    bindsym h resize shrink width 6 px
    bindsym Escape mode "default"
}
"""
put(os.path.join(p.SHIPPED, "common/config.d/30_keys"), keys)
put(os.path.join(p.SHIPPED, "common/config.d/10_plain"), "exec true\n")
put(os.path.join(p.SHIPPED, "common/config.d/40_both"), "bindsym $mod+a focus parent\n")
put(os.path.join(p.SHIPPED, "i3/config.d/40_both"), "bindsym $mod+z focus child\n")
put(os.path.join(p.SHIPPED, "sway/config.d/40_both"), "bindsym $mod+z focus child\n")
shifted = ("bindsym $mod+question exec help\n"
           "bindsym $mod+Shift+question exec other\n"
           "bindsym $mod+Q exec upper\n")
put(os.path.join(p.SHIPPED, "i3/config.d/50_shifted"), shifted)
put(os.path.join(p.SHIPPED, "sway/config.d/50_shifted"),
    shifted + "bindsym --locked --to-code $mod+t exec to-code\n")
put(os.path.join(p.SHIPPED, "common/config.d/60_mine"), "bindsym $mod+m exec shipped\n")
put(os.path.join(p.SHIPPED, "common/config.d/61_off"), "bindsym $mod+n exec shipped\n")
put(os.path.join(p.SHIPPED, "common/config.d/62_common"), "bindsym $mod+o exec shipped\n")
put(os.path.join(home, "sway/config.d/60_mine"), "bindsym $mod+m exec mine\n")
os.makedirs(os.path.join(home, "i3/config.d"), exist_ok=True)
os.symlink("/dev/null", os.path.join(home, "i3/config.d/61_off"))
put(os.path.join(home, "common-wm/config.d/62_common"), "bindsym $mod+o exec mine\n")
put(os.path.join(home, "common-wm/config.d/70_user"), "bindsym $mod+u exec user\n")

out = run()
for wm in ("i3", "sway"):
    folder = os.path.join(home, wm, "config.d")
    copy = os.path.join(folder, "30_keys")
    check(wm + ": the copy names the partial it replaces and how to undo it",
          open(copy).readlines()[0].startswith(p.MARKER + " from " + p.SHIPPED)
          and "--remove" in open(copy).readlines()[2], True)
    check(wm + ": character keys move to their US key codes, the rest stays", body(copy), keys
          .replace("bindsym $mod+k", "bindcode $mod+45")
          .replace("bindsym $mod+$wm.binding.fullscreen", "bindcode $mod+42")
          .replace("bindsym $mod+$wm.binding.move_down", "bindcode $mod+Shift+44")
          .replace("bindsym $mod+Shift+q", "bindcode $mod+Shift+24")
          .replace("bindsym --release $mod+1", "bindcode --release $mod+10")
          .replace("bindsym Group1+$mod+j", "bindcode Group1+$mod+44")
          .replace("bindsym h", "bindcode 43"))
    check(wm + ": partials of the same name become one copy, common first",
          body(os.path.join(folder, "40_both")),
          "bindcode $mod+38 focus parent\nbindcode $mod+52 focus child\n")
    check(wm + ": no copy of a partial without key bindings to move",
          os.path.exists(os.path.join(folder, "10_plain")), False)
    check(wm + ": no copy where the user's common folder has a partial of that name",
          os.path.exists(os.path.join(folder, "62_common")), False)
    check(wm + ": user partials with their own names are not copied",
          os.path.exists(os.path.join(folder, "70_user")), False)
check("i3: a Shift character is its key, modifiers as written",
      body(os.path.join(home, "i3/config.d/50_shifted")),
      "bindcode $mod+61 exec help\nbindcode $mod+Shift+61 exec other\n"
      "bindcode $mod+24 exec upper\n")
check("sway: a Shift character is its key with Shift; with Shift written, nothing runs it",
      body(os.path.join(home, "sway/config.d/50_shifted")),
      "bindcode $mod+Shift+61 exec help\n"
      "# No US key runs this: bindsym $mod+Shift+question exec other\n"
      "bindcode $mod+24 exec upper\nbindcode --locked $mod+28 exec to-code\n")
check("the user's own partial with a shipped name is left alone",
      open(os.path.join(home, "sway/config.d/60_mine")).read(), "bindsym $mod+m exec mine\n")
check("the user's switched-off partial is left alone",
      os.readlink(os.path.join(home, "i3/config.d/61_off")), "/dev/null")
check("the user's own partials are reported",
      sorted(line for line in out.splitlines() if "left as it is" in line),
      ["i3: left as it is, your own partial: " + os.path.join(home, "common-wm/config.d/62_common"),
       "i3: left as it is, your own partial: " + os.path.join(home, "i3/config.d/61_off"),
       "sway: left as it is, your own partial: " + os.path.join(home, "common-wm/config.d/62_common"),
       "sway: left as it is, your own partial: " + os.path.join(home, "sway/config.d/60_mine")])
check("the copy of a shipped partial the user doesn't replace in sway is made in i3",
      body(os.path.join(home, "i3/config.d/60_mine")), "bindcode $mod+58 exec shipped\n")

# --- running it again, and undoing it ----------------------------------------
def snapshot():
    found = {}
    for root, _dirs, files in os.walk(home):
        for name in files:
            path = os.path.join(root, name)
            found[path] = os.readlink(path) if os.path.islink(path) else open(path).read()
    return found
before = snapshot()
run()
check("running it again gives the same files", snapshot(), before)
os.unlink(os.path.join(p.SHIPPED, "common/config.d/40_both"))
os.unlink(os.path.join(p.SHIPPED, "i3/config.d/40_both"))
run()
check("a copy whose shipped partial is gone is removed on the next run",
      os.path.exists(os.path.join(home, "i3/config.d/40_both")), False)
check("the other session's copy follows what is still shipped",
      body(os.path.join(home, "sway/config.d/40_both")), "bindcode $mod+52 focus child\n")
run("--remove")
left = sorted(os.path.relpath(path, home) for path in snapshot())
check("--remove deletes its copies and nothing else", left,
      ["common-wm/config.d/62_common", "common-wm/config.d/70_user", "i3/config.d/61_off",
       "sway/config.d/60_mine"])
os.unlink(p.ROOT_CONFIG.format("sway"))
run()
check("a session that isn't installed gets no copies",
      os.listdir(os.path.join(home, "sway/config.d")), ["60_mine"])

# --- the real partials -------------------------------------------------------
p.SHIPPED = os.path.join(source, "usr/share/regolith")
p.ROOT_CONFIG = os.path.join(source, "etc/regolith/{}/config")
run("--remove")
run()
for wm in ("i3", "sway"):
    folder = os.path.join(home, wm, "config.d")
    copies = sorted(os.listdir(folder))
    check(wm + ": the real partials with character keys get copies", len(copies) > 10, True)
    variables = p.read_variables([p.ROOT_CONFIG.format(wm)] + [
        os.path.join(p.SHIPPED, layer, "config.d", name) for layer in ("common", wm)
        for name in p.partial_names(os.path.join(p.SHIPPED, layer, "config.d"))], {})
    left, other = [], []
    for name in copies:
        shipped = [os.path.join(p.SHIPPED, layer, "config.d", name) for layer in ("common", wm)]
        original = "".join(open(path).read().rstrip("\n") + "\n"
                           for path in shipped if os.path.exists(path)).splitlines()
        copy = body(os.path.join(folder, name))
        if p.convert(wm, copy, variables) != copy:
            left.append(name)
        for was, now in zip(original, copy.splitlines()):
            if was != now and not (was.lstrip().startswith("bindsym")
                                   and now.lstrip().startswith("bindcode")):
                other.append((name, was, now))
        if len(original) != len(copy.splitlines()):
            other.append((name, "line count", ""))
    check(wm + ": every binding on a character key is converted", left, [])
    check(wm + ": the copies change nothing but those bindings", other, [])
    check(wm + ": with the US layout every shipped binding has a US key",
          [name for name in copies if "No US key" in open(os.path.join(folder, name)).read()], [])
sys.exit(bad)
PY

exit $status
