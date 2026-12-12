#!/bin/bash
# Check regolith-wm-brightness:
# - both sessions start the brightness service with the step and opt-out
#   resources and bind the brightness keys to regolith-brightness, sway with
#   --locked;
# - the install file ships the i3 partial and both programs;
# - regolith-brightness writes a press into the service's pipe;
# - the service takes presses in the order of their processes, its steps
#   and levels round as documented, and it reads "ddcutil detect --brief"
#   and "getvcp --brief" output as ddcutil 2.2.5 (and 1.x) prints it;
# - the built-in panel goes through logind when brightnessctl may not write
#   it;
# - a press steps only the screen with the focus: the panel's backlight, or
#   that external screen over DDC/CI, found through a stand-in
#   /sys/class/drm by output name (sway, X11 drivers) or EDID (xrandr), and
#   nothing at all on a screen with neither; ddcutil runs only for external
#   screens.
# Run from the top of the source tree (debian/rules runs it at build time).
set -eu

CLIENT=$PWD/scripts/regolith-brightness
SERVICE=$PWD/scripts/regolith-brightnessd
I3=$PWD/usr/share/regolith/i3/config.d/65_brightness_keybindings
SWAY=$PWD/usr/share/regolith/sway/config.d/65_media_keybindings
INSTALL=$PWD/debian/regolith-wm-brightness.install
status=0
fail() { echo "FAIL: $*"; status=1; }
pass() { echo "ok: $*"; }

expect() {  # file, description, exact line
  grep -qxF "$3" "$1" && pass "$2" || fail "${1##*/} lacks: $3"
}

expect "$I3" "i3 reads the step" \
  'set_from_resource $wm.media.brightness.step wm.media.brightness.step 5'
expect "$I3" "i3 reads the opt-out list" \
  'set_from_resource $wm.media.brightness.ddc.exclude wm.media.brightness.ddc.exclude'
expect "$I3" "i3 starts the service" \
  "exec --no-startup-id \"regolith-brightnessd --step \$wm.media.brightness.step --exclude '\$wm.media.brightness.ddc.exclude'\""
expect "$SWAY" "sway reads the step" \
  'set_from_resource $wm.media.brightness.step wm.media.brightness.step 5'
# sway needs a fallback, and keeps its quotes: "" in "..." is empty for sh
expect "$SWAY" "sway reads the opt-out list" \
  'set_from_resource $wm.media.brightness.ddc.exclude wm.media.brightness.ddc.exclude ""'
expect "$SWAY" "sway starts the service" \
  'exec regolith-brightnessd --step $wm.media.brightness.step --exclude "$wm.media.brightness.ddc.exclude"'
for key in Up:up Down:down; do
  expect "$I3" "i3 binds XF86MonBrightness${key%:*}" \
    "bindsym XF86MonBrightness${key%:*} exec --no-startup-id regolith-brightness ${key#*:}"
  expect "$SWAY" "sway binds XF86MonBrightness${key%:*}" \
    "bindsym --locked XF86MonBrightness${key%:*} exec regolith-brightness ${key#*:}"
done
if grep -q 'lightctl' "$SWAY"; then
  fail "$SWAY still runs lightctl"
else
  pass "sway no longer runs lightctl"
fi

grep -qxF "usr/share/regolith/i3/config.d/65_brightness_keybindings" "$INSTALL" \
  && pass "the i3 partial is installed" || fail "$INSTALL lacks the i3 partial"
for program in regolith-brightness regolith-brightnessd; do
  grep -qxF "scripts/$program usr/bin" "$INSTALL" \
    && pass "$program is installed" || fail "$INSTALL lacks $program"
  [ -x "scripts/$program" ] && pass "$program is executable" \
    || fail "scripts/$program is not executable"
done

RUNTIME=$(mktemp -d)
trap 'rm -rf "$RUNTIME"' EXIT
mkdir -m 0700 "$RUNTIME/regolith-brightness"
mkfifo "$RUNTIME/regolith-brightness/presses"
exec 3<>"$RUNTIME/regolith-brightness/presses"
XDG_RUNTIME_DIR=$RUNTIME sh "$CLIENT" down
read -r parent pid command <&3
if [ "$parent" = $$ ] && [ "$pid" -gt 0 ] && [ "$command" = down ]; then
  pass "regolith-brightness hands the press to the service"
else
  fail "regolith-brightness wrote '$parent $pid $command'"
fi
exec 3<&-
sh "$CLIENT" sideways 2>/dev/null && rc=0 || rc=$?
[ "$rc" = 2 ] && pass "regolith-brightness refuses unknown commands" \
  || fail "regolith-brightness sideways exited with $rc"

PYTHONDONTWRITEBYTECODE=1 python3 - "$SERVICE" <<'PY' || status=1
import importlib.machinery, importlib.util, sys
def load(name, path):
    loader = importlib.machinery.SourceFileLoader(name, path)
    module = importlib.util.module_from_spec(
        importlib.util.spec_from_loader(name, loader))
    loader.exec_module(module)
    return module
b = load("brightnessd", sys.argv[1])
bad = 0
def check(desc, got, want):
    global bad
    if got == want:
        print("ok: " + desc)
    else:
        print("FAIL: %s: got %r, want %r" % (desc, got, want))
        bad = 1
check("5% of 100 is 5", b.raw_step(5, 100), 5)
check("5% of 50 (2.5) rounds up to 3", b.raw_step(5, 50), 3)
check("5% of 45 (2.25) rounds down to 2", b.raw_step(5, 45), 2)
check("a step is at least 1", b.raw_step(5, 3), 1)
check("100% is the whole range", b.raw_step(100, 255), 255)
check("65 of 200 is shown as 33%", b.percent(65, 200), 33)
check("67 of 200 (33.5%) is shown as 34%", b.percent(67, 200), 34)
check("113 of 255 is shown as 44%", b.percent(113, 255), 44)
check("33% shows the low icon", b.avizo_image(33), "brightness_low")
check("34% shows the medium icon", b.avizo_image(34), "brightness_medium")
check("67% shows the high icon", b.avizo_image(67), "brightness_high")
check("blanks around opt-out entries are dropped",
      b.parse_exclude(" DELL U2415 , ,7MT0186 "), ("DELL U2415", "7MT0186"))
detect = """Display 2
   I2C bus:          /dev/i2c-6
   DRM connector:    card1-HDMI-A-1
   drm_connector_id: 102
   Monitor:          GSM:LG HDR 4K:205NTAB1C123

Invalid display
   I2C bus:          /dev/i2c-2
   DRM connector:    card1-eDP-1
   drm_connector_id: 92
   Monitor:          BOE:NV140FHM-N4A:LAPTOP0001

Display 1
   I2C bus:          /dev/i2c-4
   DRM connector:    card1-DP-1
   drm_connector_id: 101
   Monitor:          DEL:DELL U2415:7MT0186

"""
check("detect output gives the valid displays",
      [d.key() for d in b.parse_detect(detect)],
      [(2, 6, "LG HDR 4K", "205NTAB1C123", "card1-HDMI-A-1"),
       (1, 4, "DELL U2415", "7MT0186", "card1-DP-1")])
check("getvcp output gives the value and the maximum",
      b.parse_getvcp("VCP 10 C 40 100\n"), (40, 100))
check("an unsupported feature gives no value", b.parse_getvcp("VCP 10 ERR\n"), None)
check("the service refuses unknown arguments",
      b.main(["regolith-brightnessd", "--step", "10", "up"]), 2)
arrivals = b.Arrivals()
arrivals.put((30, 31), 1)
arrivals.put((20, 21), -1)
check("presses are taken in the order of their processes",
      [arrivals.get(), arrivals.get()], [-1, 1])
check("a key process is recognised",
      [bool(b.KEY_COMMAND.search(c)) for c in
       (b"/bin/sh /usr/bin/regolith-brightness up",
        b"sh -c regolith-brightness down",
        b"/usr/bin/python3 /usr/bin/regolith-brightnessd --step 5")],
      [True, True, False])
check("brightnessctl -m output gives the device and the level",
      b.parse_panel("intel_backlight,backlight,515,55%,937\n"),
      ("intel_backlight", "backlight", 515, 55))
# The panel: brightnessctl, or logind with brightnessctl's value when the
# backlight isn't writable; nothing without a backlight device.
def panel_step(backlight, writable, direction=1):
    commands, logind = [], []
    def run(argv, timeout):
        commands.append(argv)
        if not backlight:
            return 1, "", "Device '' not found.\n"
        if not writable and "--pretend" not in argv:
            return 1, "", "Can't modify brightness: Permission denied\n"
        return 0, "intel_backlight,backlight,515,55%,937\n", ""
    b.run = run
    panel = b.Panel()
    panel.set_through_logind = lambda *args: logind.append(args) or True
    level = panel.step(b.Press(direction, 5), device)
    return level, [argv[1:] for argv in commands], logind
real_run = b.run
# brightnessctl is "installed" for these checks (it isn't a build dependency)
import types
b.shutil = types.SimpleNamespace(which=lambda name: "/usr/bin/" + name)
device = None
check("a writable backlight is stepped by brightnessctl",
      panel_step(True, True),
      (55, [["-m", "--class=backlight", "set", "5%+"]], []))
check("an unwritable backlight is stepped through logind",
      panel_step(True, False, -1),
      (55, [["-m", "--class=backlight", "set", "5%-"],
            ["-m", "--pretend", "--class=backlight", "set", "5%-"]],
       [("intel_backlight", "backlight", 515)]))
check("without a backlight nothing is set",
      panel_step(False, False)[::2], (None, []))
device = "intel_backlight"
check("the panel's own backlight device is named",
      panel_step(True, True)[1],
      [["-m", "--class=backlight", "--device=intel_backlight", "set", "5%+"]])
b.shutil = types.SimpleNamespace(which=lambda name: None)
check("without brightnessctl the panel is left alone",
      panel_step(True, True), (None, [], []))
b.shutil = types.SimpleNamespace(which=lambda name: "/usr/bin/" + name)
b.run = real_run

# ------------------------------------------------ which screen a press steps
import json, os, shutil, tempfile, threading, time

def edid(maker, model, serial):
    """A 128-byte EDID with the maker, model and serial descriptors."""
    data = bytearray(128)
    data[:8] = b"\0\xff\xff\xff\xff\xff\xff\0"
    code = 0
    for letter in maker:
        code = code << 5 | (ord(letter) - 64)
    data[8:10] = code.to_bytes(2, "big")
    for offset, tag, text in ((72, 0xFC, model), (90, 0xFF, serial)):
        data[offset + 3] = tag
        data[offset + 5:offset + 18] = (text + "\n").encode().ljust(13, b" ")[:13]
    return bytes(data)

PANEL_EDID = edid("BOE", "NV140FHM-N4A", "LAPTOP0001")
DELL_EDID = edid("DEL", "DELL U2415", "7MT0186")
LG_EDID = edid("GSM", "LG HDR 4K", "205NTAB1C123")
ACME_EDID = edid("ACM", "ACME 24", "NODDC1")
check("an EDID gives the maker, model and serial",
      b.parse_edid(DELL_EDID), ("DEL", "DELL U2415", "7MT0186"))
check("a short EDID gives nothing", b.parse_edid(b"\0" * 20), None)

# /sys/class/drm and /sys/class/backlight of a laptop with three screens
sysfs = tempfile.mkdtemp()
drm, backlights = sysfs + "/drm", sysfs + "/backlight"
os.makedirs(backlights + "/intel_backlight")
os.makedirs(sysfs + "/devices/i2c-4")
def connector(name, data, children=(), ddc=None):
    os.makedirs("%s/%s" % (drm, name))
    with open("%s/%s/edid" % (drm, name), "wb") as fh:
        fh.write(data)
    for child in children:
        os.makedirs("%s/%s/%s" % (drm, name, child))
    if ddc:
        os.symlink(sysfs + "/devices/" + ddc, "%s/%s/ddc" % (drm, name))
connector("card1-eDP-1", PANEL_EDID, ["intel_backlight", "i2c-2"])
connector("card1-DP-1", DELL_EDID, ddc="i2c-4")           # DDC link
connector("card1-HDMI-A-1", LG_EDID, ["i2c-6"])           # DP AUX style
connector("card1-DP-2", ACME_EDID, ["i2c-8"])             # no DDC/CI
os.makedirs(drm + "/card1")                               # the card itself
os.makedirs(drm + "/renderD128")
connectors = b.read_connectors(drm, backlights)
check("the connectors are read from /sys/class/drm",
      [(c.name, sorted(c.buses), c.backlight, c.panel()) for c in connectors],
      [("card1-DP-1", [4], None, False), ("card1-DP-2", [8], None, False),
       ("card1-HDMI-A-1", [6], None, False),
       ("card1-eDP-1", [2], "intel_backlight", True)])
check("a missing /sys/class/drm gives no connectors",
      b.read_connectors(sysfs + "/nothing", backlights), [])

def named(name, model=None, serial=None):
    return {"name": name, "model": model, "serial": serial}
check("sway output names are the connectors' names",
      [b.connector_for(named(n), connectors).name
       for n in ("eDP-1", "DP-1", "HDMI-A-1")],
      ["card1-eDP-1", "card1-DP-1", "card1-HDMI-A-1"])
check("X11 modesetting and intel names find the connectors (no EDID)",
      [b.connector_for(named(n), connectors).name
       for n in ("HDMI-1", "eDP1", "DP1")],
      ["card1-HDMI-A-1", "card1-eDP-1", "card1-DP-1"])
check("an X11 output's EDID finds its connector whatever its name",
      b.connector_for(b.with_x_edid(named("DisplayPort-0"), DELL_EDID),
                      connectors).name,
      "card1-DP-1")
check("an X11 output's EDID gives its model and serial",
      b.with_x_edid(named("DP-0"), LG_EDID),
      dict(named("DP-0", "LG HDR 4K", "205NTAB1C123"), edid=LG_EDID))
check("an X11 output with an EDID no connector has isn't matched by name",
      b.connector_for(b.with_x_edid(named("DP-1"), ACME_EDID[:127] + b"x"),
                      connectors), None)
check("an unknown output has no connector",
      b.connector_for(named("HEADLESS-1"), connectors), None)
twin = connectors + [b.Connector("card2-DP-1", LG_EDID)]
check("model and serial pick between cards with the same connector name",
      b.connector_for(named("DP-1", "LG HDR 4K", "205NTAB1C123"),
                      twin).name, "card2-DP-1")
check("without them, two connectors of one name give none",
      b.connector_for(named("DP-1", "Unknown", "Unknown"), twin), None)
check("xrandr --prop gives each output's EDID",
      b.parse_xrandr_edids(
          "Screen 0: minimum 8 x 8, current 3840 x 1080\n"
          "eDP-1 connected primary 1920x1080+0+0 (normal) 309mm x 174mm\n"
          "\tEDID: \n\t\t" + PANEL_EDID[:64].hex() + "\n\t\t" +
          PANEL_EDID[64:].hex() + "\n"
          "\tCONNECTOR_ID: 92 \n\t\tsupported: 92\n"
          "  1920x1080     60.00*+\n"
          "HDMI-1 disconnected (normal left inverted right x axis y axis)\n"
          "\tCONNECTOR_ID: 95 \n"),
      {"eDP-1": PANEL_EDID})

# i3: the focused workspace names the output; sway marks it
i3_outputs = json.dumps([{"name": "xroot-0", "active": False},
                         {"name": "eDP-1", "active": True},
                         {"name": "DP-1", "active": True}])
i3_workspaces = json.dumps([{"name": "1", "output": "eDP-1", "focused": False},
                            {"name": "2", "output": "DP-1", "focused": True}])
check("i3: the focused workspace's output has the focus",
      b.focus_from_ipc(False, i3_outputs, i3_workspaces),
      (named("DP-1"), frozenset({"eDP-1", "DP-1"})))
sway_outputs = json.dumps([
    {"name": "eDP-1", "active": True, "focused": False, "model": "x"},
    {"name": "HDMI-A-1", "active": True, "focused": True,
     "make": "Goldstar Company Ltd", "model": "LG HDR 4K",
     "serial": "205NTAB1C123"},
    {"name": "DP-2", "active": False, "focused": False}])
check("sway: the focused output has the focus",
      b.focus_from_ipc(True, sway_outputs),
      (named("HDMI-A-1", "LG HDR 4K", "205NTAB1C123"),
       frozenset({"eDP-1", "HDMI-A-1"})))

# The service, with ddcutil and brightnessctl stand-ins that log every call
DETECT = detect + """Display 3
   I2C bus:          /dev/i2c-9
   DRM connector:    card1-DP-3
   Monitor:          SAM:Odyssey G7:HNAT400123
"""
DETECT_1X = "\n".join(line for line in DETECT.splitlines()
                      if "DRM connector" not in line and
                      "drm_connector_id" not in line) + "\n"
class World:
    def __init__(self, detect_text=DETECT, exclude=()):
        self.calls, self.values = [], {4: (40, 100), 6: (128, 255), 9: (10, 50)}
        self.detect_text = detect_text
        self.lock = threading.Lock()
        b.run = self.run
        b.read_connectors = lambda: real_read(drm, backlights)
        os.environ["SWAYSOCK"] = "/nonexistent"
        self.service = b.Service(5, exclude)
    def run(self, argv, timeout):
        with self.lock:
            self.calls.append(argv)
        if argv[0] == "brightnessctl":
            return 0, "intel_backlight,backlight,515,55%,937\n", ""
        if argv[:2] == ["ddcutil", "detect"]:
            return 0, self.detect_text, ""
        if argv[0] == "ddcutil" and argv[3:5] == ["getvcp", "10"]:
            bus = int(argv[2])
            return 0, "VCP 10 C %d %d\n" % self.values[bus], ""
        if argv[0] == "ddcutil" and argv[3:5] == ["setvcp", "10"]:
            bus = int(argv[2])
            with self.lock:
                self.values[bus] = (int(argv[5]), self.values[bus][1])
            return 0, "", ""
        return 1, "", "unexpected"
    def press(self, name, direction=1, model=None, serial=None,
              outputs=("eDP-1", "DP-1", "HDMI-A-1", "DP-2")):
        """Press with name focused; (what was stepped, level shown, the
        ddcutil and brightnessctl commands it ran)."""
        start = len(self.calls)
        press = b.Press(direction, 5, named(name, model, serial),
                        frozenset(outputs))
        kind, target = self.service.target(press)
        if kind == "panel":
            press.report(self.service.panel.step(press, target))
            what = "panel %s" % target
        elif kind == "screen":
            target.press(press)
            what = "screen on bus %d" % target.bus
        else:
            press.report(None)
            what = "nothing"
        level = press.level()
        deadline = time.monotonic() + 10
        while kind == "screen" and time.monotonic() < deadline and \
                (target._waiting or target._target is not None):
            time.sleep(0.01)    # the screen's write
        with self.lock:
            ran = [" ".join(argv) for argv in self.calls[start:]
                   if argv[0] in ("ddcutil", "brightnessctl")]
        return what, level, ran
real_read = b.read_connectors
PANEL_SET = ("brightnessctl -m --class=backlight --device=intel_backlight "
             "set 5%")

w = World()
check("focused panel: only its backlight changes, ddcutil is not run",
      w.press("eDP-1"), ("panel intel_backlight", 55, [PANEL_SET + "+"]))
check("focused external screen: only it changes, after one detect",
      w.press("DP-1"),
      ("screen on bus 4", 45,
       ["ddcutil detect --brief", "ddcutil --bus 4 getvcp 10 --brief",
        "ddcutil --bus 4 setvcp 10 45"]))
check("two external screens: focus on the other one changes only that one",
      w.press("HDMI-A-1", -1),
      ("screen on bus 6", 45,
       ["ddcutil --bus 6 getvcp 10 --brief", "ddcutil --bus 6 setvcp 10 115"]))
check("and back on the first, only the first changes",
      w.press("DP-1"),
      ("screen on bus 4", 50,
       ["ddcutil --bus 4 getvcp 10 --brief", "ddcutil --bus 4 setvcp 10 50"]))
check("the screens kept their own levels",
      {bus: w.values[bus] for bus in (4, 6, 9)},
      {4: (50, 100), 6: (115, 255), 9: (10, 50)})
check("a screen without backlight or DDC/CI: nothing changes or shows",
      w.press("DP-2"), ("nothing", None, []))
check("the panel after an external press: still no ddcutil",
      w.press("eDP-1", -1)[2], [PANEL_SET + "-"])
check("a new set of outputs looks again; a connector only ddcutil names "
      "is found by name",
      w.press("DP-3", outputs=("eDP-1", "DP-3")),
      ("screen on bus 9", 26,
       ["ddcutil detect --brief", "ddcutil --bus 9 getvcp 10 --brief",
        "ddcutil --bus 9 setvcp 10 13"]))
check("an unknown output named like a panel steps the first backlight",
      w.press("eDP", outputs=("eDP",)),
      ("panel None", 55, ["brightnessctl -m --class=backlight set 5%+"]))
check("no focused output: nothing changes",
      w.service.target(b.Press(1, 5, None, None)), (None, None))

w = World(DETECT_1X)
check("ddcutil 1.x (no DRM connector line): the I2C bus finds the screen",
      [w.press(name)[0] for name in ("DP-1", "HDMI-A-1")],
      ["screen on bus 4", "screen on bus 6"])
w = World(exclude=("DELL U2415",))
check("an excluded screen is left alone",
      w.press("DP-1"), ("nothing", None, ["ddcutil detect --brief"]))
check("the screen of an unknown output is found by model and serial",
      World().press("X11-2", model="LG HDR 4K", serial="205NTAB1C123")[:2],
      ("screen on bus 6", 55))
# i3 with nvidia's X driver: outputs DP-0 (the Dell) and DP-1 (the LG), while
# the kernel names the Dell's connector DP-1. The EDIDs decide.
w = World()
w.service.sway = False
w.service.read_x_edids = lambda: {"DP-0": DELL_EDID, "DP-1": LG_EDID,
                                  "eDP-1-1": PANEL_EDID}
check("i3: an X11 output is found by its EDID, not by a name another "
      "screen's connector has",
      [w.press(name)[:2] for name in ("DP-1", "DP-0", "eDP-1-1")],
      [("screen on bus 6", 55), ("screen on bus 4", 45),
       ("panel intel_backlight", 55)])
w = World(DETECT_1X)
w.service.sway = False
w.service.read_x_edids = lambda: {"DP-1": LG_EDID}
b.read_connectors = lambda: []
check("i3 without /sys/class/drm: the EDID's model and serial find the "
      "screen in ddcutil's list",
      w.press("DP-1")[:2], ("screen on bus 6", 55))
b.read_connectors = real_read
b.run = real_run
shutil.rmtree(sysfs)
sys.exit(bad)
PY

exit $status
