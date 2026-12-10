#!/bin/bash
# Run regolith-sway-gtklock and regolith-sway-clamshell against stand-ins
# for trawlcat, the lock screens and the other programs they call, and check
# the arguments the lock screen gets. Run from the top of the source tree (debian/rules
# runs it at build time).
set -eu

SCRIPTS=$PWD/scripts
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
status=0

mkdir -p "$WORK/bin" "$WORK/home" "$WORK/my pictures" "$WORK/no-gtklock"
: > "$WORK/my pictures/lock screen.png"
: > "$WORK/home/lock.png"

# trawlcat <key> [default]: print the value from $STUB_RESOURCES
cat > "$WORK/bin/trawlcat" <<'STUB'
#!/bin/sh
value=$(sed -n "s/^$1:[[:space:]]*//p" "$STUB_RESOURCES" | tail -n 1)
if [ -n "$value" ]; then printf '%s\n' "$value"; elif [ "$#" -ge 2 ]; then printf '%s\n' "$2"; else exit 1; fi
STUB

# gtklock: log each argument on its own line, then a separator, and copy
# the stylesheet it gets to $STUB_LOG.css
cat > "$WORK/bin/gtklock" <<'STUB'
#!/bin/sh
for arg in "$@"; do printf '[%s]\n' "$arg"; done >> "$STUB_LOG"
echo -- >> "$STUB_LOG"
while [ "$#" -ge 2 ]; do
    if [ "$1" = --style ]; then cat "$2" > "$STUB_LOG.css"; fi
    shift
done
# The system suspends and resumes with the lid open while the lock starts
if [ -n "${STUB_LID_OPENS_ON_LOCK:-}" ]; then echo 'LidClosed b false' > "$STUB_LOGIND"; fi
STUB
# swaylock, another lock application: the same, after its name
cat > "$WORK/bin/swaylock" <<'STUB'
#!/bin/sh
echo swaylock >> "$STUB_LOG"
for arg in "$@"; do printf '[%s]\n' "$arg"; done >> "$STUB_LOG"
echo -- >> "$STUB_LOG"
STUB

# The lid close script also asks sway, logind and the power supply. sway's
# outputs are $STUB_OUTPUTS (a laptop panel alone by default), all on once
# an output was enabled; other commands are logged. With $STUB_SWAY_STALL
# ("<first> <last>"), the calls with these numbers, counted from 1 in each
# run, get no response and are lost, as while sway is busy; with
# $STUB_LID_CLOSES_ON_STALL the lid is closed during them.
cat > "$WORK/bin/swaymsg" <<'STUB'
#!/bin/sh
if [ -n "${STUB_SWAY_STALL:-}" ]; then
    echo call >> "$STUB_LOG.calls"
    call=$(wc -l < "$STUB_LOG.calls")
    if [ "$call" -ge "${STUB_SWAY_STALL% *}" ] && [ "$call" -le "${STUB_SWAY_STALL#* }" ]; then
        if [ -n "${STUB_LID_CLOSES_ON_STALL:-}" ]; then echo 'LidClosed b true' > "$STUB_LOGIND"; fi
        echo "Unable to receive IPC response" >&2
        exit 1
    fi
fi
if [ "$1" = -t ] && [ "$2" = get_outputs ]; then
    # (a "}" inside ${STUB_OUTPUTS:-...} would end the expansion)
    panel='[{"name":"eDP-1"}]'
    on=false
    if grep -q '^\[swaymsg output .* enable' "$STUB_LOG"; then on=true; fi
    echo "${STUB_OUTPUTS:-$panel}" | sed "s/}/,\"active\":$on,\"dpms\":$on}/g"
    exit 0
fi
echo "[swaymsg $*]" >> "$STUB_LOG"
STUB
# busctl get-property <service> <object> <interface> <property>: print the
# property's line in $STUB_LOGIND ("LidClosed b true"), or nothing, as when
# logind can't be asked
# Besides, logind's HandleLidSwitchDocked is $STUB_DOCKED when that is set,
# and its inhibitors are $STUB_INHIBITORS (ListInhibitors' a(ssssuu), as JSON)
cat > "$WORK/bin/busctl" <<'STUB'
#!/bin/sh
if [ "$1" = get-property ] && [ "$5" = HandleLidSwitchDocked ] && [ -n "${STUB_DOCKED:-}" ]; then
    echo "s \"$STUB_DOCKED\""
elif [ "$1" = --json=short ] && [ "$6" = ListInhibitors ]; then
    echo "{\"type\":\"a(ssssuu)\",\"data\":[[${STUB_INHIBITORS:-}]]}"
fi
if [ -f "$STUB_LOGIND" ]; then sed -n "s/^$5 //p" "$STUB_LOGIND"; fi
STUB
# systemd-ac-power --verbose: "yes" (status 0) on AC, "no" (status 1) on battery when $STUB_BATTERY is set
# shellcheck disable=SC2016 # expanded by the stand-in, not here
printf '#!/bin/sh\nif [ -n "${STUB_BATTERY:-}" ]; then echo no; exit 1; fi\necho yes\n' > "$WORK/bin/systemd-ac-power"
# shellcheck disable=SC2016 # expanded by the stand-in, not here
printf '#!/bin/sh\necho "[systemctl $*]" >> "$STUB_LOG"\n' > "$WORK/bin/systemctl"
# shellcheck disable=SC2016 # expanded by the stand-in, not here
printf '#!/bin/sh\necho "[gnome-session-quit $*]" >> "$STUB_LOG"\n' > "$WORK/bin/gnome-session-quit"
chmod +x "$WORK/bin/"*

# A few lines in the format of /usr/share/X11/rgb.txt
cat > "$WORK/rgb.txt" <<'EOF'
! $Xorg: rgb.txt,v 1.3 2000/08/17 19:54:00 cpqbld Exp $
 70 130 180		steel blue
 70 130 180		SteelBlue
EOF

# gsettings: with $STUB_CLOCK ("<clock-format> <clock-show-seconds>
# <clock-show-date> <clock-show-weekday>", or fewer words), list those keys
# of org.gnome.desktop.interface; without it, fail as gsettings does
# without the schema
cat > "$WORK/bin/gsettings" <<'STUB'
#!/bin/sh
if [ "$*" != "list-recursively org.gnome.desktop.interface" ] || [ -z "${STUB_CLOCK:-}" ]; then
    echo "No such schema" >&2
    exit 1
fi
set -- $STUB_CLOCK
i=org.gnome.desktop.interface
[ -n "${1:-}" ] && echo "$i clock-format '$1'"
echo "$i clock-show-date-extra false"
[ -n "${2:-}" ] && echo "$i clock-show-seconds $2"
[ -n "${3:-}" ] && echo "$i clock-show-date $3"
[ -n "${4:-}" ] && echo "$i clock-show-weekday $4"
echo "$i cursor-theme 'Yaru'"
STUB
chmod +x "$WORK/bin/gsettings"
# No system-wide gtklock config, and no clock settings unless a check sets
# them
export XDG_CONFIG_DIRS=$WORK/xdg
unset STUB_CLOCK

mkdir -p "$WORK/run"
export STUB_RESOURCES=$WORK/resources STUB_LOG=$WORK/log HOME=$WORK/home
export STUB_LOGIND=$WORK/logind
export REGOLITH_RGB_TXT=$WORK/rgb.txt XDG_RUNTIME_DIR=$WORK/run
unset XDG_CONFIG_HOME
# The stylesheet regolith-sway-gtklock writes for gtklock
CSS=$WORK/run/regolith-sway-gtklock.css
# The lid close script without regolith-sway-gtklock (the package isn't
# installed)
ln -s "$SCRIPTS/regolith-sway-clamshell" "$WORK/no-gtklock/"
export PATH="$SCRIPTS:$WORK/bin:$PATH"

# run <command> <resources...>: run the command with these resources
run() {
    local cmd=$1; shift
    printf '%s\n' "$@" > "$STUB_RESOURCES"
    : > "$STUB_LOG"
    rm -f "$STUB_LOG.css" "$STUB_LOG.calls" "$CSS"
    sh -c "$cmd" > /dev/null 2> "$WORK/err" || echo "exit status $?" >> "$WORK/err"
}

# expect <description> <line>...: the log is exactly these lines
expect() {
    local desc=$1; shift
    if [ "$(cat "$STUB_LOG")" = "$(printf '%s\n' "$@")" ]; then
        echo "ok   $desc"
    else
        echo "FAIL $desc: expected:" >&2
        printf '       %s\n' "$@" >&2
        echo "     got:" >&2
        sed 's/^/       /' "$STUB_LOG" >&2
        status=1
    fi
}

# expect_css <description> <line>...: gtklock got a stylesheet of exactly
# these lines
expect_css() {
    local desc=$1; shift
    if [ -f "$STUB_LOG.css" ] && [ "$(cat "$STUB_LOG.css")" = "$(printf '%s\n' "$@")" ]; then
        echo "ok   $desc"
    else
        echo "FAIL $desc: expected the stylesheet:" >&2
        printf '       %s\n' "$@" >&2
        echo "     got:" >&2
        sed 's/^/       /' "$STUB_LOG.css" >&2 2> /dev/null || echo "       (none)" >&2
        status=1
    fi
}

# expect_warning <description> <text>: a warning with this text was printed
expect_warning() {
    if grep -qF -- "$2" "$WORK/err"; then
        echo "ok   $1"
    else
        echo "FAIL $1: no '$2' on stderr:" >&2
        sed 's/^/       /' "$WORK/err" >&2
        status=1
    fi
}

SPACE="$WORK/my pictures/lock screen.png"

# The lock key: the default of wm.program.lock_sway. gtklock gets the image
# with --background, and its placement in the stylesheet (zoom when unset).
ZOOM=('window {' '  background-size: cover;' '  background-repeat: no-repeat;' '  background-position: center;' '}')
# The panel behind the clock and the password prompt, after the background
PANEL=('#window-box {' '  background-color: @theme_bg_color;' '  border-radius: 10px;' '  padding: 24px 36px;' '}')
run regolith-sway-gtklock "regolith.lockscreen.wallpaper.file: $SPACE"
expect 'path with spaces: one argument' '[--style]' "[$CSS]" '[--background]' "[$SPACE]" --
expect_css 'image: zoomed by default' "${ZOOM[@]}" "${PANEL[@]}"
run regolith-sway-gtklock 'regolith.lockscreen.wallpaper.file: ~/lock.png'
expect 'path under ~: expanded' '[--style]' "[$CSS]" '[--background]' "[$WORK/home/lock.png]" --
run regolith-sway-gtklock 'regolith.lockscreen.wallpaper.file: /nonexistent/lock.png'
expect 'missing file: locks without an image' --
expect_warning 'missing file: warning' "no such file: '/nonexistent/lock.png'"
run regolith-sway-gtklock 'regolith.lockscreen.wallpaper.file: ~/missing.png'
expect 'missing file under ~: locks without an image' --
run regolith-sway-gtklock 'regolith.lockscreen.wallpaper.file:'
expect 'no wallpaper: locks without an image' --
run 'regolith-sway-gtklock -d' "regolith.lockscreen.wallpaper.file: $SPACE"
expect 'arguments go to gtklock' '[-d]' '[--style]' "[$CSS]" '[--background]' "[$SPACE]" --

# regolith.lockscreen.wallpaper.options: GNOME's picture-options
for case in 'wallpaper:auto:repeat:left top' 'centered:auto:no-repeat:center' \
            'scaled:contain:no-repeat:center' 'stretched:100% 100%:no-repeat:center' \
            'zoom:cover:no-repeat:center' 'spanned:cover:no-repeat:center'; do
    IFS=: read -r option size repeat position <<< "$case"
    run regolith-sway-gtklock 'regolith.lockscreen.wallpaper.file: ~/lock.png' \
        "regolith.lockscreen.wallpaper.options: $option"
    expect_css "options $option" 'window {' "  background-size: $size;" \
        "  background-repeat: $repeat;" "  background-position: $position;" '}' "${PANEL[@]}"
done
run regolith-sway-gtklock 'regolith.lockscreen.wallpaper.file: ~/lock.png' \
    'regolith.lockscreen.wallpaper.options: none' 'regolith.lockscreen.wallpaper.color.primary: #323A4C'
expect 'options none: no image' '[--style]' "[$CSS]" --
expect_css 'options none: the colour' 'window {' '  background-color: #323a4c;' \
    '  background-image: none;' '}' "${PANEL[@]}"
run regolith-sway-gtklock 'regolith.lockscreen.wallpaper.file: ~/lock.png' \
    'regolith.lockscreen.wallpaper.options: centered' 'regolith.lockscreen.wallpaper.color.primary: #323A4C'
expect_css 'image and colour: the colour around it' 'window {' '  background-color: #323a4c;' \
    '  background-size: auto;' '  background-repeat: no-repeat;' '  background-position: center;' '}' "${PANEL[@]}"

# The colours, when there is no image
run regolith-sway-gtklock 'regolith.lockscreen.wallpaper.color.primary: #323A4C'
expect "the default look's colour" '[--style]' "[$CSS]" --
expect_css "the default look's colour: drawn" 'window {' '  background-color: #323a4c;' \
    '  background-image: none;' '}' "${PANEL[@]}"
for case in '#abc:#aabbcc' '#000011112222:#001122' 'rgb(255, 0, 50%):#ff0080' \
            'Steel Blue:#4682b4'; do
    color=${case%:*} hex=${case##*:}
    run regolith-sway-gtklock "regolith.lockscreen.wallpaper.color.primary: $color"
    expect_css "colour $color" 'window {' "  background-color: $hex;" '  background-image: none;' '}' "${PANEL[@]}"
done
run regolith-sway-gtklock 'regolith.lockscreen.wallpaper.color.primary: #000044' \
    'regolith.lockscreen.wallpaper.color.secondary: #4040ff' \
    'regolith.lockscreen.wallpaper.color.shading.type: vertical'
expect_css 'vertical gradient' 'window {' '  background-color: #000044;' \
    '  background-image: linear-gradient(to bottom, #000044, #4040ff);' '}' "${PANEL[@]}"
run regolith-sway-gtklock 'regolith.lockscreen.wallpaper.color.primary: #000044' \
    'regolith.lockscreen.wallpaper.color.secondary: rgb(64, 64, 255)' \
    'regolith.lockscreen.wallpaper.color.shading.type: horizontal'
expect_css 'horizontal gradient' 'window {' '  background-color: #000044;' \
    '  background-image: linear-gradient(to right, #000044, #4040ff);' '}' "${PANEL[@]}"
run regolith-sway-gtklock 'regolith.lockscreen.wallpaper.color.primary: #000044' \
    'regolith.lockscreen.wallpaper.color.secondary: #4040ff' \
    'regolith.lockscreen.wallpaper.color.shading.type: solid'
expect_css 'solid shading: the primary colour' 'window {' '  background-color: #000044;' \
    '  background-image: none;' '}' "${PANEL[@]}"
run regolith-sway-gtklock 'regolith.lockscreen.wallpaper.color.primary: #000044' \
    'regolith.lockscreen.wallpaper.color.secondary: no-such-colour' \
    'regolith.lockscreen.wallpaper.color.shading.type: vertical'
expect_css 'bad secondary colour: the primary colour' 'window {' '  background-color: #000044;' \
    '  background-image: none;' '}' "${PANEL[@]}"
expect_warning 'bad secondary colour: warning' "not a colour: 'no-such-colour'"
run regolith-sway-gtklock 'regolith.lockscreen.wallpaper.color.primary: #12345'
expect 'bad colour: locks without it' --
expect_warning 'bad colour: warning' "not a colour: '#12345'"
run regolith-sway-gtklock 'regolith.lockscreen.wallpaper.file: /nonexistent/lock.png' \
    'regolith.lockscreen.wallpaper.color.primary: #323A4C'
expect 'missing file: the colour instead' '[--style]' "[$CSS]" --

# The look's gtklock stylesheet, imported after the background so that its
# rules win, unless the user has one of their own
: > "$WORK/my pictures/look style.css"
STYLE="$WORK/my pictures/look style.css"
run regolith-sway-gtklock "gtklock.stylesheet: $STYLE" "regolith.lockscreen.wallpaper.file: $SPACE"
expect 'look stylesheet' '[--style]' "[$CSS]" '[--background]' "[$SPACE]" --
expect_css 'look stylesheet: imported after the image placement' "${ZOOM[@]}" "${PANEL[@]}" "@import url(\"$STYLE\");"
run regolith-sway-gtklock "gtklock.stylesheet: $STYLE" 'regolith.lockscreen.wallpaper.color.primary: #323A4C'
expect_css 'look stylesheet: imported after the colour' 'window {' '  background-color: #323a4c;' \
    '  background-image: none;' '}' "${PANEL[@]}" "@import url(\"$STYLE\");"
: > "$WORK/my pictures/say \"cheese\" \\ style.css"
run regolith-sway-gtklock "gtklock.stylesheet: $WORK/my pictures/say \"cheese\" \\ style.css" \
    'regolith.lockscreen.wallpaper.color.primary: #323A4C'
expect_css 'look stylesheet: quotes and backslashes escaped' 'window {' '  background-color: #323a4c;' \
    '  background-image: none;' '}' "${PANEL[@]}" "@import url(\"$WORK/my pictures/say \\\"cheese\\\" \\\\ style.css\");"
run 'regolith-sway-gtklock -d' "gtklock.stylesheet: $STYLE"
expect 'look stylesheet alone: passed as it is' '[-d]' '[--style]' "[$STYLE]" --
run regolith-sway-gtklock 'gtklock.stylesheet: /nonexistent/style.css'
expect 'missing stylesheet: locks without it' --
expect_warning 'missing stylesheet: warning' "no such file: '/nonexistent/style.css'"
mkdir -p "$WORK/home/.config/gtklock"
printf '[main]\nstyle = /tmp/mine.css\n' > "$WORK/home/.config/gtklock/config.ini"
run regolith-sway-gtklock "gtklock.stylesheet: $STYLE" 'regolith.lockscreen.wallpaper.color.primary: #323A4C'
expect "user's config.ini style: look stylesheet and colours not used" --
rm "$WORK/home/.config/gtklock/config.ini"
: > "$WORK/home/.config/gtklock/style.css"
run regolith-sway-gtklock "gtklock.stylesheet: $STYLE" 'regolith.lockscreen.wallpaper.color.primary: #323A4C'
expect "user's style.css: look stylesheet and colours not used" --
run regolith-sway-gtklock "gtklock.stylesheet: $STYLE" "regolith.lockscreen.wallpaper.file: $SPACE"
expect "user's style.css: the image still shown" '[--background]' "[$SPACE]" --
rm -r "$WORK/home/.config/gtklock"

# The stylesheet can't be written: the session still locks, with the look's
# stylesheet and the image
run "XDG_RUNTIME_DIR=$WORK/nonexistent regolith-sway-gtklock" "gtklock.stylesheet: $STYLE" \
    "regolith.lockscreen.wallpaper.file: $SPACE"
expect "stylesheet not written: look stylesheet and image" '[--style]' "[$STYLE]" '[--background]' "[$SPACE]" --
expect_warning "stylesheet not written: warning" "can't write the stylesheet"

# Lid close, one display, on AC: lock, and lock before suspending
run 'regolith-sway-clamshell LID_CLOSE' 'wm.lidclose.action.power: LOCK' \
    "regolith.lockscreen.wallpaper.file: $SPACE"
expect 'lid close, LOCK: path with spaces' '[--style]' "[$CSS]" '[--background]' "[$SPACE]" --
run 'regolith-sway-clamshell LID_CLOSE' 'wm.lidclose.action.power: LOCK' \
    'regolith.lockscreen.wallpaper.file: ~/lock.png'
expect 'lid close, LOCK: path under ~' '[--style]' "[$CSS]" '[--background]' "[$WORK/home/lock.png]" --
run 'regolith-sway-clamshell LID_CLOSE' 'wm.lidclose.action.power: LOCK' \
    'regolith.lockscreen.wallpaper.file: /nonexistent/lock.png'
expect 'lid close, LOCK: missing file' --
run 'regolith-sway-clamshell LID_CLOSE' 'wm.lidclose.action.power: LOCK' \
    'regolith.lockscreen.wallpaper.color.primary: #323A4C'
expect 'lid close, LOCK: the colour' '[--style]' "[$CSS]" --
run 'regolith-sway-clamshell LID_CLOSE' 'wm.lidclose.action.power: SLEEP' \
    "regolith.lockscreen.wallpaper.file: $SPACE"
expect 'lid close, SLEEP: locks first' '[-d]' '[--style]' "[$CSS]" '[--background]' "[$SPACE]" -- '[systemctl suspend]'

# The clock and the date follow Settings > Date & Time: gtklock gets the time
# and date formats of GNOME's wall clock, before the other arguments
for case in '24h false false false|%R|' '24h true false false|%R:%S|' \
            '24h false true false|%R|%b %-e' '24h false true true|%R|%a %b %-e' \
            '24h false false true|%R|%a' '24h true true true|%R:%S|%a %b %-e' \
            '12h false false false|%-l:%M %p|' '12h true false false|%-l:%M:%S %p|' \
            '12h false true false|%-l:%M %p|%b %-e' '12h true true true|%-l:%M:%S %p|%a %b %-e' \
            '12h false false true|%-l:%M %p|%a'; do
    IFS='|' read -r keys time day <<< "$case"
    export STUB_CLOCK=$keys
    run regolith-sway-gtklock
    expect "clock $keys: -t '$time' -D '$day'" '[-t]' "[$time]" '[-D]' "[$day]" --
done
export STUB_CLOCK='12h false true false'
run regolith-sway-gtklock "regolith.lockscreen.wallpaper.file: $SPACE"
expect 'clock: before the stylesheet and the image' '[-t]' '[%-l:%M %p]' '[-D]' '[%b %-e]' \
    '[--style]' "[$CSS]" '[--background]' "[$SPACE]" --
run 'regolith-sway-gtklock -d -t %H:%M'
expect "clock: the caller's arguments after it, so their -t wins" '[-t]' '[%-l:%M %p]' '[-D]' '[%b %-e]' \
    '[-d]' '[-t]' '[%H:%M]' --
run 'regolith-sway-clamshell LID_CLOSE' 'wm.lidclose.action.power: SLEEP'
expect 'clock: lid close, SLEEP' '[-t]' '[%-l:%M %p]' '[-D]' '[%b %-e]' '[-d]' -- '[systemctl suspend]'
# A format set in the config.ini gtklock reads is left to gtklock: the
# user's, or else the first one in the system config folders
mkdir -p "$WORK/home/.config/gtklock" "$WORK/xdg/gtklock"
printf '[main]\ntime-format = %%I:%%M\n' > "$WORK/home/.config/gtklock/config.ini"
run regolith-sway-gtklock
expect "clock: user's config.ini time-format" '[-D]' '[%b %-e]' --
printf '[main]\n  date-format=%%A\ntime-format = %%I:%%M\n' > "$WORK/home/.config/gtklock/config.ini"
run regolith-sway-gtklock
expect "clock: user's config.ini time-format and date-format" --
printf '[main]\ndate-format = %%A\n' > "$WORK/xdg/gtklock/config.ini"
printf '[main]\nidle-hide = true\n' > "$WORK/home/.config/gtklock/config.ini"
run regolith-sway-gtklock
expect "clock: the user's config.ini, not the system one" '[-t]' '[%-l:%M %p]' '[-D]' '[%b %-e]' --
rm "$WORK/home/.config/gtklock/config.ini"
run regolith-sway-gtklock
expect "clock: system config.ini date-format" '[-t]' '[%-l:%M %p]' --
rm -r "$WORK/home/.config/gtklock" "$WORK/xdg/gtklock"
# Keys gsettings can't read: both left to gtklock
export STUB_CLOCK='24h false'
run regolith-sway-gtklock
expect 'clock: keys missing, no formats' --
unset STUB_CLOCK

# wm.program.lock_sway still replaces the default
run 'regolith-sway-clamshell LID_CLOSE' 'wm.lidclose.action.power: LOCK' \
    'wm.program.lock_sway: gtklock --idle-hide' "regolith.lockscreen.wallpaper.file: $SPACE"
expect 'lid close: wm.program.lock_sway' '[--idle-hide]' --
run 'regolith-sway-clamshell LID_CLOSE' 'wm.lidclose.action.power: SLEEP' \
    'wm.program.lock_sway: swaylock -f' "regolith.lockscreen.wallpaper.file: $SPACE"
expect 'lid close, SLEEP: wm.program.lock_sway, another locker' swaylock '[-f]' -- '[systemctl suspend]'

# The commands run through sh -c, as sway runs them: quoting and ~ work
run 'regolith-sway-clamshell LID_CLOSE' 'wm.lidclose.action.power: LOCK' \
    "wm.program.lock_sway: swaylock -i '$SPACE'"
expect 'lid close, LOCK: quoted path in wm.program.lock_sway' swaylock '[-i]' "[$SPACE]" --
run 'regolith-sway-clamshell LID_CLOSE' 'wm.lidclose.action.power: SLEEP' \
    'wm.program.lock_sway: swaylock -i ~/lock.png'
expect 'lid close, SLEEP: path under ~ in wm.program.lock_sway' swaylock '[-i]' "[$WORK/home/lock.png]" -- '[systemctl suspend]'
run 'regolith-sway-clamshell LID_CLOSE' 'wm.lidclose.action.power: SLEEP' \
    'wm.program.sleep: systemctl suspend && systemctl "hibernate"'
expect 'lid close, SLEEP: commands chained in wm.program.sleep' '[-d]' -- '[systemctl suspend]' '[systemctl hibernate]'

# logind's spellings of the lid close actions, in any case
run 'regolith-sway-clamshell LID_CLOSE' 'wm.lidclose.action.power: suspend'
expect "lid close, logind's suspend: locks and suspends" '[-d]' -- '[systemctl suspend]'
run 'regolith-sway-clamshell LID_CLOSE' 'wm.lidclose.action.power: Hybrid-Sleep '
expect 'lid close, Hybrid-Sleep: locks and hybrid-sleeps' '[-d]' -- '[systemctl hybrid-sleep]'
run 'regolith-sway-clamshell LID_CLOSE' 'wm.lidclose.action.power: BOGUS'
expect 'lid close, unknown action: what logind does' '[-d]' -- '[systemctl suspend]'
expect_warning 'lid close, unknown action: warning' "wm.lidclose.action.power: 'BOGUS'"
run 'regolith-sway-clamshell LID_CLOSE' 'wm.lidclose.action.power: reboot'
expect "lid close, logind's reboot: restarts" '[gnome-session-quit --reboot --no-prompt]'
run 'regolith-sway-clamshell LID_CLOSE' 'wm.lidclose.action.power: ignore'
expect "lid close, logind's ignore: does nothing"
# On battery, only wm.lidclose.action.battery counts
run 'STUB_BATTERY=1 regolith-sway-clamshell LID_CLOSE' 'wm.lidclose.action.power: BOGUS' \
    'wm.lidclose.action.battery: lock'
expect "lid close on battery, logind's lock: locks" --
run 'STUB_BATTERY=1 regolith-sway-clamshell LID_CLOSE' 'wm.lidclose.action.battery: Hibernat'
expect 'lid close on battery, unknown action: what logind does' '[-d]' -- '[systemctl suspend]'
expect_warning 'lid close on battery, unknown action: warning' "wm.lidclose.action.battery: 'Hibernat'"

# Another program holding logind off the lid holds the lid close off too;
# regolith-powerd's own inhibitor and sleep inhibitors don't
LID_HOLD='["sleep:handle-lid-switch","Presentation \"mode\"","Keep the lid closed","block",1000,42]'
POWERD_HOLD='["handle-power-key:handle-lid-switch","regolith-powerd","","block",1000,7]'
SLEEP_HOLD='["sleep","NetworkManager","NetworkManager needs to turn off networks","delay",0,9]'
run "STUB_INHIBITORS='$LID_HOLD,$POWERD_HOLD' regolith-sway-clamshell LID_CLOSE" 'wm.lidclose.action.power: SLEEP'
expect 'lid switch inhibited: does nothing'
run "STUB_INHIBITORS='$POWERD_HOLD,$SLEEP_HOLD' regolith-sway-clamshell LID_CLOSE" 'wm.lidclose.action.power: SLEEP'
expect "regolith-powerd's and a sleep inhibitor: locks and suspends" '[-d]' -- '[systemctl suspend]'

# One lid close at a time: none while another one holds the lid close lock,
# but a locker left running does not hold off the next one
LID_LOCK=$XDG_RUNTIME_DIR/regolith-sway-clamshell-$(id -u).lock
run "flock '$LID_LOCK' regolith-sway-clamshell LID_CLOSE" 'wm.lidclose.action.power: SLEEP'
expect 'lid close in progress: does nothing'
run 'regolith-sway-clamshell LID_CLOSE & sleep 1; regolith-sway-clamshell LID_CLOSE; wait' \
    'wm.lidclose.action.power: LOCK' 'wm.program.lock_sway: swaylock -f; sleep 3'
expect 'locker still running: the next lid close locks again' swaylock '[-f]' -- swaylock '[-f]' --

# Without regolith-sway-gtklock, another locker set in wm.program.lock_sway
# still locks, and with none the lid close still suspends
run "PATH=$WORK/no-gtklock:$WORK/bin:/usr/bin:/bin regolith-sway-clamshell LID_CLOSE" \
    'wm.lidclose.action.power: LOCK' 'wm.program.lock_sway: swaylock -f'
expect 'no regolith-sway-gtklock, LOCK: wm.program.lock_sway' swaylock '[-f]' --
run "PATH=$WORK/no-gtklock:$WORK/bin:/usr/bin:/bin regolith-sway-clamshell LID_CLOSE" \
    'wm.lidclose.action.power: SLEEP' 'wm.program.lock_sway: swaylock -f'
expect 'no regolith-sway-gtklock, SLEEP: wm.program.lock_sway' swaylock '[-f]' -- '[systemctl suspend]'
run "PATH=$WORK/no-gtklock:$WORK/bin:/usr/bin:/bin regolith-sway-clamshell LID_CLOSE" \
    'wm.lidclose.action.power: SLEEP'
expect 'no regolith-sway-gtklock, no locker set, SLEEP: still suspends' '[systemctl suspend]'

# Lid close with an external monitor: the laptop panel is turned off, whether
# it is an eDP, LVDS or DSI output
for panel in eDP-1 LVDS-1 DSI-1; do
    export STUB_OUTPUTS="[{\"name\":\"HDMI-A-1\"},{\"name\":\"$panel\"}]"
    run 'regolith-sway-clamshell LID_CLOSE' 'wm.lidclose.action.power: SLEEP'
    expect "clamshell, $panel: panel turned off" "[swaymsg output $panel disable]"
    run 'regolith-sway-clamshell LID_OPEN'
    expect "clamshell, $panel: panel turned on" "[swaymsg output $panel enable dpms on]"
done
# Two monitors and no laptop panel: docked, logind's HandleLidSwitchDocked
# decides, "ignore" when unset, whatever wm.lidclose.action.power says
export STUB_OUTPUTS='[{"name":"Virtual-1"},{"name":"HDMI-A-1"}]'
run 'regolith-sway-clamshell LID_CLOSE' 'wm.lidclose.action.power: SLEEP'
expect 'two monitors, no panel, docked action unset: does nothing'
run 'STUB_DOCKED=lock regolith-sway-clamshell LID_CLOSE' 'wm.lidclose.action.power: SLEEP'
expect 'two monitors, no panel, docked lock: locks' --
run 'STUB_DOCKED=suspend regolith-sway-clamshell LID_CLOSE' 'wm.lidclose.action.power: LOCK'
expect 'two monitors, no panel, docked suspend: locks and suspends' '[-d]' -- '[systemctl suspend]'
run 'regolith-sway-clamshell LID_OPEN'
expect 'two monitors, no panel: lid open changes nothing'
# ... unless wm.clamshell.display names the panel
run 'regolith-sway-clamshell LID_CLOSE' 'wm.lidclose.action.power: SLEEP' 'wm.clamshell.display: Virtual-1'
expect 'wm.clamshell.display: that output turned off' '[swaymsg output Virtual-1 disable]'
# ... and only when it is connected
run 'regolith-sway-clamshell LID_CLOSE' 'wm.clamshell.display: eDP-1'
expect 'wm.clamshell.display not connected: docked, does nothing'
# wm.clamshell.enabled in any case; anything else is reported and taken as true
export STUB_OUTPUTS='[{"name":"eDP-1"},{"name":"HDMI-A-1"}]'
run 'regolith-sway-clamshell LID_CLOSE' 'wm.clamshell.enabled:  False '
expect 'wm.clamshell.enabled False: docked, does nothing'
run 'STUB_DOCKED=lock regolith-sway-clamshell LID_CLOSE' 'wm.clamshell.enabled: false' \
    'wm.lidclose.action.power: DO_NOTHING'
expect 'wm.clamshell.enabled false, docked lock: locks' --
run 'regolith-sway-clamshell LID_CLOSE' 'wm.clamshell.enabled: ture'
expect 'wm.clamshell.enabled misspelt: panel turned off' '[swaymsg output eDP-1 disable]'
expect_warning 'wm.clamshell.enabled misspelt: warning' "wm.clamshell.enabled: 'ture'"
unset STUB_OUTPUTS

# A lid close event that races with a suspend started another way (the sleep
# keybinding). logind's answers come from $STUB_LOGIND; without it, as in the
# tests above, the lid close action runs.
logind() { printf '%s\n' "$@" > "$STUB_LOGIND"; }
# Closed after the session was frozen: sway gets the event on resume, with
# the lid open again
logind 'LidClosed b false' 'PreparingForSleep b false'
run 'regolith-sway-clamshell LID_CLOSE' 'wm.lidclose.action.battery: SLEEP'
expect 'lid open again, SLEEP: nothing done'
run 'regolith-sway-clamshell LID_CLOSE' 'wm.lidclose.action.power: LOCK'
expect 'lid open again, LOCK: nothing done'
export STUB_OUTPUTS='[{"name":"HDMI-A-1"},{"name":"eDP-1"}]'
run 'regolith-sway-clamshell LID_CLOSE' 'wm.lidclose.action.power: SLEEP'
expect 'lid open again, clamshell: panel left on'
unset STUB_OUTPUTS
run 'regolith-sway-clamshell LID_OPEN'
expect 'lid open: panel turned on' '[swaymsg output eDP-1 enable dpms on]'
# sway doesn't respond for a while after resume, as when the external monitor
# was unplugged during the suspend: the panel is still turned on
run 'STUB_SWAY_STALL="1 2" regolith-sway-clamshell LID_OPEN'
expect 'lid open, sway busy at first: panel turned on' '[swaymsg output eDP-1 enable dpms on]'
run 'STUB_SWAY_STALL="2 5" regolith-sway-clamshell LID_OPEN'
expect 'lid open, sway busy when the panel is enabled: panel turned on' '[swaymsg output eDP-1 enable dpms on]'
export STUB_OUTPUTS='[{"name":"HDMI-A-1"},{"name":"eDP-1"}]'
run 'STUB_SWAY_STALL="2 5" regolith-sway-clamshell LID_OPEN'
expect 'lid open, clamshell, sway busy: panel turned on' '[swaymsg output eDP-1 enable dpms on]'
unset STUB_OUTPUTS
run 'STUB_SWAY_STALL="2 3" STUB_LID_CLOSES_ON_STALL=1 regolith-sway-clamshell LID_OPEN'
expect 'lid closed again while sway is busy: panel left off'
logind 'LidClosed b false' 'PreparingForSleep b false'
run 'regolith-sway-clamshell LID_OPEN' 'wm.clamshell.display: eDP-2'
expect 'lid open, wm.clamshell.display not connected: tried once' '[swaymsg output eDP-2 enable dpms on]'
# sway never responds: a lid close still locks and suspends
logind 'LidClosed b true' 'PreparingForSleep b false'
sed 's/^SWAY_RETRY_SECONDS=.*/SWAY_RETRY_SECONDS=1/' "$SCRIPTS/regolith-sway-clamshell" > "$WORK/clamshell-impatient"
run "STUB_SWAY_STALL='1 999' bash '$WORK/clamshell-impatient' LID_CLOSE" 'wm.lidclose.action.power: SLEEP'
expect 'lid close, no response from sway: locks and suspends' '[-d]' -- '[systemctl suspend]'
# Closed before the session was frozen: the system is already going to sleep
logind 'LidClosed b true' 'PreparingForSleep b true'
run 'regolith-sway-clamshell LID_CLOSE' 'wm.lidclose.action.power: SLEEP'
expect 'going to sleep, SLEEP: no second suspend'
export STUB_OUTPUTS='[{"name":"HDMI-A-1"},{"name":"eDP-1"}]'
run 'regolith-sway-clamshell LID_CLOSE' 'wm.lidclose.action.power: SLEEP'
expect 'going to sleep, clamshell: panel still turned off' '[swaymsg output eDP-1 disable]'
unset STUB_OUTPUTS
# Not going to sleep: the lid close action runs
logind 'LidClosed b true' 'PreparingForSleep b false'
run 'regolith-sway-clamshell LID_CLOSE' 'wm.lidclose.action.power: SLEEP'
expect 'lid closed, SLEEP: locks and suspends' '[-d]' -- '[systemctl suspend]'
# The system suspends and resumes with the lid open while the lock starts
run 'STUB_LID_OPENS_ON_LOCK=1 regolith-sway-clamshell LID_CLOSE' 'wm.lidclose.action.power: SLEEP'
expect 'lid opened during the lock, SLEEP: locks, no suspend' '[-d]' --
rm -f "$STUB_LOGIND"

exit $status
