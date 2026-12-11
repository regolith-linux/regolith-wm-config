#!/bin/bash
# Run regolith-sway-gtklock and regolith-sway-clamshell against stand-ins
# for trawlcat, the lock screens and the other programs they call, and check
# the arguments the lock screen gets. Run from the top of the source tree (debian/rules
# runs it at build time), after the build: regolith-sway-gtklock runs with
# the gtklock config reader that is built ($GTKLOCK_CONFIG_VALUE).
set -eu

SCRIPTS=$PWD/scripts
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
status=0

# The gtklock config reader: $GTKLOCK_CONFIG_VALUE, else the one debian/rules
# builds. A packaging that runs this check without building
# src/gtklock-modules (Fedora's builds only the scripts) gets one compiled
# here from the same source. Without a C compiler and GLib to do that, the
# check is skipped rather than failed.
CONFIG_VALUE=${GTKLOCK_CONFIG_VALUE:-debian/build-gtklock-modules/gtklock-config-value}
if [ ! -x "$CONFIG_VALUE" ]; then
    if [ -n "${GTKLOCK_CONFIG_VALUE-}" ]; then
        echo "check-sway-gtklock: no gtklock config reader at $CONFIG_VALUE" >&2
        exit 1
    fi
    # shellcheck disable=SC2046 # pkg-config prints several flags
    if command -v "${CC:-cc}" > /dev/null && pkg-config --exists glib-2.0 2> /dev/null &&
        "${CC:-cc}" -o "$WORK/gtklock-config-value" -DGTKLOCK_MODULE_DIR='"/usr/lib/gtklock"' \
            src/gtklock-modules/gtklock-config-value.c $(pkg-config --cflags --libs glib-2.0); then
        CONFIG_VALUE=$WORK/gtklock-config-value
    else
        echo "check-sway-gtklock: SKIP: no gtklock config reader at $CONFIG_VALUE, and no C compiler with GLib to build one" >&2
        exit 0
    fi
fi

mkdir -p "$WORK/bin" "$WORK/home" "$WORK/my pictures" "$WORK/no-gtklock"
: > "$WORK/my pictures/lock screen.png"
: > "$WORK/home/lock.png"

# trawlcat <key> [default]: print the value from $STUB_RESOURCES
cat > "$WORK/bin/trawlcat" <<'STUB'
#!/bin/sh
value=$(sed -n "s/^$1:[[:space:]]*//p" "$STUB_RESOURCES" | tail -n 1)
if [ -n "$value" ]; then printf '%s\n' "$value"; elif [ "$#" -ge 2 ]; then printf '%s\n' "$2"; else exit 1; fi
STUB

# gtklock: log each argument on its own line, then a separator, copy the
# stylesheet it gets to $STUB_LOG.css, and end with exit status $STUB_EXIT
# (0 when unset). Given one of Regolith's modules (a
# pam-conversation-module.so or a keyboard-layout-module.so) when
# $STUB_ACCEPT isn't set, it refuses it, as gtklock refuses a module built
# for another version: it logs "refused" after the arguments and ends with
# exit status 1. $STUB_REFUSE, when set, names the modules it refuses
# instead. With --help, as when regolith-sway-gtklock asks whether gtklock
# accepts the modules, it only adds a line to $STUB_LOG.probes, and answers
# as it would lock (or ends with exit status $STUB_HELP_EXIT, when set).
# With $STUB_WAIT set, it creates that file and stays, as a lock does, until
# SIGTERM, which it logs. --version prints gtklock's version, $STUB_VERSION
# (gtklock v4.0.0 when unset).
cat > "$WORK/bin/gtklock" <<'STUB'
#!/bin/sh
if [ "$*" = --version ]; then
    printf '%s\n' "${STUB_VERSION-gtklock v4.0.0}"
    exit
fi
refuse=${STUB_REFUSE-pam-conversation-module.so keyboard-layout-module.so}
[ -z "${STUB_ACCEPT-}" ] || refuse=
# refuses <argument>...: whether the arguments name a module it refuses
refuses() {
    for arg in "$@"; do
        for name in $refuse; do
            case $arg in */"$name") return 0 ;; esac
        done
    done
    return 1
}
for arg in "$@"; do
    if [ "$arg" = --help ]; then
        echo probe >> "$STUB_LOG.probes"
        [ -z "${STUB_HELP_EXIT-}" ] || exit "$STUB_HELP_EXIT"
        if refuses "$@"; then exit 1; fi
        exit 0
    fi
done
for arg in "$@"; do printf '[%s]\n' "$arg"; done >> "$STUB_LOG"
if refuses "$@"; then
    echo refused >> "$STUB_LOG"
    exit 1
fi
echo -- >> "$STUB_LOG"
while [ "$#" -ge 2 ]; do
    if [ "$1" = --style ]; then cat "$2" > "$STUB_LOG.css"; fi
    shift
done
# The system suspends and resumes with the lid open while the lock starts
if [ -n "${STUB_LID_OPENS_ON_LOCK:-}" ]; then echo 'LidClosed b false' > "$STUB_LOGIND"; fi
if [ -n "${STUB_WAIT-}" ]; then
    sleep 30 &
    trap 'kill $!; echo "[SIGTERM]" >> "$STUB_LOG"; exit 0' TERM
    : > "$STUB_WAIT"
    wait
fi
exit "${STUB_EXIT:-0}"
STUB
# swaylock, another lock application: the same, after its name
cat > "$WORK/bin/swaylock" <<'STUB'
#!/bin/sh
echo swaylock >> "$STUB_LOG"
for arg in "$@"; do printf '[%s]\n' "$arg"; done >> "$STUB_LOG"
echo -- >> "$STUB_LOG"
STUB

# The lid close script also asks sway, logind and the power supply. sway's
# outputs are $STUB_OUTPUTS (a laptop panel alone by default); other
# commands are logged.
cat > "$WORK/bin/swaymsg" <<'STUB'
#!/bin/sh
if [ "$1" = -t ] && [ "$2" = get_outputs ]; then
    # (a "}" inside ${STUB_OUTPUTS:-...} would end the expansion)
    panel='[{"name":"eDP-1"}]'
    echo "${STUB_OUTPUTS:-$panel}"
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
# regolith-sway-gtklock as installed, with the files it ships next to it:
# the config reader and, in the checks of Regolith's gtklock modules, the
# modules
mkdir -p "$WORK/prefix/bin" "$WORK/prefix/lib/regolith/gtklock"
cp "$SCRIPTS/regolith-sway-gtklock" "$SCRIPTS/regolith-wm-colour.sh" "$WORK/prefix/bin/"
cp "$CONFIG_VALUE" "$WORK/prefix/lib/regolith/gtklock/gtklock-config-value"
export PATH="$WORK/prefix/bin:$SCRIPTS:$WORK/bin:$PATH"

# run <command> <resources...>: run the command with these resources
run() {
    local cmd=$1; shift
    printf '%s\n' "$@" > "$STUB_RESOURCES"
    : > "$STUB_LOG"
    rm -f "$STUB_LOG.css" "$STUB_LOG.probes" "$CSS"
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

# expect_probes <description> <count>: gtklock was asked that many times
# whether it accepts the PAM conversation module
expect_probes() {
    local count=0
    [ ! -f "$STUB_LOG.probes" ] || count=$(wc -l < "$STUB_LOG.probes")
    if [ "$count" -eq "$2" ]; then
        echo "ok   $1"
    else
        echo "FAIL $1: gtklock asked $count times, rather than $2" >&2
        status=1
    fi
}

# expect_stderr <description> <text>: stderr is exactly this text
expect_stderr() {
    if [ "$(cat "$WORK/err")" = "$2" ]; then
        echo "ok   $1"
    else
        echo "FAIL $1: expected '$2' on stderr, got:" >&2
        sed 's/^/       /' "$WORK/err" >&2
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
# ... and the config file chosen with -c, rather than the default one
printf '[main]\nstyle=/tmp/mine.css\n' > "$WORK/chosen.ini"
for option in -c --config; do
    run "regolith-sway-gtklock $option '$WORK/chosen.ini'" "gtklock.stylesheet: $STYLE" \
        'regolith.lockscreen.wallpaper.color.primary: #323A4C'
    expect "style in the config chosen with $option: look stylesheet and colours not used" \
        "[$option]" "[$WORK/chosen.ini]" --
done
run "regolith-sway-gtklock '--config=$WORK/chosen.ini'" "gtklock.stylesheet: $STYLE"
expect 'style in the config chosen with --config=: look stylesheet not used' "[--config=$WORK/chosen.ini]" --
# -c in a cluster of short options takes the next argument, as in gtklock
# (GOption), wherever it is in the cluster
for option in -dc -cd; do
    run "regolith-sway-gtklock $option '$WORK/chosen.ini'" "gtklock.stylesheet: $STYLE"
    expect "style in the config chosen with $option: look stylesheet not used" \
        "[$option]" "[$WORK/chosen.ini]" --
done
# gtklock finds -c even as another option's value: it reads the config
# file before it knows its other options
run "regolith-sway-gtklock -L -c '$WORK/chosen.ini'" "gtklock.stylesheet: $STYLE"
expect 'style in the config chosen with -c after -L: look stylesheet not used' \
    '[-L]' '[-c]' "[$WORK/chosen.ini]" --
printf '[other]\nstyle=/tmp/mine.css\n' > "$WORK/chosen.ini"
run "regolith-sway-gtklock -c $WORK/chosen.ini" "gtklock.stylesheet: $STYLE"
expect 'style outside the [main] group: not a style' '[-c]' "[$WORK/chosen.ini]" '[--style]' "[$STYLE]" --
# gtklock reads none of a config file GLib can't load
printf '[main]\nstyle=/tmp/mine.css\nnot a setting\n' > "$WORK/chosen.ini"
run "regolith-sway-gtklock -c $WORK/chosen.ini" "gtklock.stylesheet: $STYLE"
expect 'style in a config file gtklock cannot read: not a style' '[-c]' "[$WORK/chosen.ini]" '[--style]' "[$STYLE]" --
rm "$WORK/chosen.ini"

# The stylesheet can't be written: the session still locks, with the look's
# stylesheet and the image
run "XDG_RUNTIME_DIR=$WORK/nonexistent regolith-sway-gtklock" "gtklock.stylesheet: $STYLE" \
    "regolith.lockscreen.wallpaper.file: $SPACE"
expect "stylesheet not written: look stylesheet and image" '[--style]' "[$STYLE]" '[--background]' "[$SPACE]" --
expect_warning "stylesheet not written: warning" "can't write the stylesheet"

# The PAM conversation module, as installed next to the script: given to
# gtklock with -m when gtklock accepts it, with the modules of gtklock's
# config file, which gtklock would otherwise not load
: > "$WORK/prefix/lib/regolith/gtklock/pam-conversation-module.so"
LOCK=$WORK/prefix/bin/regolith-sway-gtklock
MODULE=$WORK/prefix/bin/../lib/regolith/gtklock/pam-conversation-module.so
export STUB_ACCEPT=1
run "$LOCK -d"
expect 'conversation module: given to gtklock' '[-m]' "[$MODULE]" '[-d]' --
expect_probes 'conversation module: gtklock not asked first, which would hold up the lock' 0
expect_stderr 'conversation module: no warning' ''
# gtklock runs as the script's child, rather than in its place: its exit
# status is the script's, and SIGTERM to the script reaches it
run "STUB_EXIT=3 $LOCK -d"
expect "conversation module: gtklock's exit status" '[-m]' "[$MODULE]" '[-d]' --
expect_probes "conversation module: gtklock's exit status 3 isn't a refusal" 0
expect_stderr "conversation module: gtklock's exit status is the script's" 'exit status 3'
run "STUB_EXIT=1 $LOCK -d"
expect 'conversation module: exit status 1, module accepted: gtklock not run again' '[-m]' "[$MODULE]" '[-d]' --
expect_probes 'conversation module: exit status 1: gtklock asked' 1
expect_stderr 'conversation module: exit status 1, module accepted: the exit status, no warning' 'exit status 1'
: > "$STUB_LOG"
STUB_WAIT=$WORK/locked "$LOCK" > /dev/null 2> "$WORK/err" &
lock_pid=$!
for _ in $(seq 100); do
    [ ! -f "$WORK/locked" ] || break
    sleep 0.1
done
kill -TERM "$lock_pid"
lock_status=0
wait "$lock_pid" || lock_status=$?
expect 'conversation module: SIGTERM to the script reaches gtklock' '[-m]' "[$MODULE]" -- '[SIGTERM]'
if [ "$lock_status" -eq 0 ]; then
    echo "ok   conversation module: after SIGTERM, gtklock's exit status"
else
    echo "FAIL conversation module: after SIGTERM, exit status $lock_status rather than gtklock's 0" >&2
    status=1
fi
rm -f "$WORK/locked"
mkdir -p "$WORK/home/.config/gtklock"
printf '# mine\n[main]\nmodules = powerbar-module.so;/opt/my module.so;\n' > "$WORK/home/.config/gtklock/config.ini"
run "$LOCK"
expect "conversation module: with the user's modules" '[-m]' '[powerbar-module.so]' '[-m]' '[/opt/my module.so]' \
    '[-m]' "[$MODULE]" --
printf '[main]\nmodules=userinfo-module.so\n' > "$WORK/chosen.ini"
run "$LOCK -c '$WORK/chosen.ini'"
expect 'conversation module: with the modules of the config chosen with -c' '[-m]' '[userinfo-module.so]' \
    '[-m]' "[$MODULE]" '[-c]' "[$WORK/chosen.ini]" --
run "$LOCK -dc '$WORK/chosen.ini'"
expect 'conversation module: with the modules of the config chosen with -dc' '[-m]' '[userinfo-module.so]' \
    '[-m]' "[$MODULE]" '[-dc]' "[$WORK/chosen.ini]" --
# gtklock takes -c's value first, before it knows -m: -mc FILE MODULE
run "$LOCK -mc '$WORK/chosen.ini' playerctl-module.so"
expect 'conversation module: -m and -c in a cluster, each with its value' '[-m]' "[$MODULE]" '[-mc]' \
    "[$WORK/chosen.ini]" '[playerctl-module.so]' --
run "$LOCK -m playerctl-module.so"
expect 'conversation module: with the modules given to the command' '[-m]' "[$MODULE]" '[-m]' '[playerctl-module.so]' --
run "$LOCK -dm playerctl-module.so"
expect 'conversation module: with the modules given in a cluster' '[-m]' "[$MODULE]" '[-dm]' '[playerctl-module.so]' --
# -m as the value of -L (the lock command) gives no modules
run "$LOCK -L -m"
expect "conversation module: -m as another option's value" '[-m]' '[powerbar-module.so]' '[-m]' '[/opt/my module.so]' \
    '[-m]' "[$MODULE]" '[-L]' '[-m]' --
printf '[main]\nmodules=%s\n' "$MODULE" > "$WORK/home/.config/gtklock/config.ini"
run "$LOCK"
expect 'conversation module: loaded once' '[-m]' "[$MODULE]" --
# Named by another path to the same file: its canonical path, through a
# symbolic link, relative to the directory gtklock starts in
printf '[main]\nmodules=%s\n' "$WORK/prefix/lib/regolith/gtklock/pam-conversation-module.so" \
    > "$WORK/home/.config/gtklock/config.ini"
run "$LOCK"
expect 'conversation module: loaded once when named by its canonical path' '[-m]' "[$MODULE]" --
ln -s prefix/lib/regolith/gtklock/pam-conversation-module.so "$WORK/conversation-link.so"
printf '[main]\nmodules=%s;powerbar-module.so\n' "$WORK/conversation-link.so" > "$WORK/home/.config/gtklock/config.ini"
run "$LOCK"
expect 'conversation module: loaded once when named through a link' '[-m]' '[powerbar-module.so]' '[-m]' "[$MODULE]" --
printf '[main]\nmodules=lib/regolith/gtklock/pam-conversation-module.so\n' > "$WORK/home/.config/gtklock/config.ini"
run "cd '$WORK/prefix' && $LOCK"
expect 'conversation module: loaded once when named relative to the directory' '[-m]' "[$MODULE]" --
# Another file of the same name is another module; so is a name without a
# /, which gtklock looks up in its own module directory
printf '[main]\nmodules=%s;pam-conversation-module.so\n' "$WORK/home/pam-conversation-module.so" \
    > "$WORK/home/.config/gtklock/config.ini"
: > "$WORK/home/pam-conversation-module.so"
run "$LOCK"
expect 'conversation module: another file of the same name is given' '[-m]' "[$WORK/home/pam-conversation-module.so]" \
    '[-m]' '[pam-conversation-module.so]' '[-m]' "[$MODULE]" --
rm "$WORK/conversation-link.so" "$WORK/home/pam-conversation-module.so"
printf '[main]\n[modules]\nmodules=powerbar-module.so\n' > "$WORK/home/.config/gtklock/config.ini"
run "$LOCK"
expect 'conversation module: modules outside the [main] group are not modules' '[-m]' "[$MODULE]" --
# The list as gtklock reads it, a GLib key file string list: \; is a ';' in
# a module's path, \s a space, \\ a backslash
printf '[main]\nmodules=/opt/power\\;bar.so;my\\smodule.so;C:\\\\m.so\n' > "$WORK/home/.config/gtklock/config.ini"
run "$LOCK"
expect 'conversation module: escapes in the modules list' '[-m]' '[/opt/power;bar.so]' '[-m]' '[my module.so]' \
    '[-m]' '[C:\m.so]' '[-m]' "[$MODULE]" --
printf '[main]\nmodules=power\\;bar.so\n' > "$WORK/chosen.ini"
run "$LOCK -c '$WORK/chosen.ini'"
expect 'conversation module: escapes in the modules list of the config chosen with -c' '[-m]' '[power;bar.so]' \
    '[-m]' "[$MODULE]" '[-c]' "[$WORK/chosen.ini]" --
printf '[main]\nmodules=powerbar-module.so\nmodules=a\\qb.so\n' > "$WORK/home/.config/gtklock/config.ini"
run "$LOCK"
expect 'conversation module: an invalid escape leaves no modules, as in gtklock' '[-m]' "[$MODULE]" --
printf '[main]\nmodules=powerbar-module.so\n[bad\n' > "$WORK/home/.config/gtklock/config.ini"
run "$LOCK"
expect 'conversation module: no modules from a config file gtklock cannot read' '[-m]' "[$MODULE]" --
rm -r "$WORK/home/.config/gtklock" "$WORK/chosen.ini"
# Without the config reader, gtklock is left to load the modules of its
# config file itself
mv "$WORK/prefix/lib/regolith/gtklock/gtklock-config-value" "$WORK/config-value"
run "$LOCK -d"
expect "no config reader: locks with gtklock's own check" '[-d]' --
expect_warning 'no config reader: warning' 'gtklock-config-value is missing'
mv "$WORK/config-value" "$WORK/prefix/lib/regolith/gtklock/gtklock-config-value"
unset STUB_ACCEPT
run "$LOCK -d"
expect "conversation module refused by gtklock: locks with gtklock's own check" '[-m]' "[$MODULE]" '[-d]' refused '[-d]' --
expect_probes 'conversation module refused by gtklock: gtklock asked' 1
expect_stderr 'conversation module refused by gtklock: warning, and the exit status of the lock without it' \
    "regolith-sway-gtklock: gtklock can't load $MODULE (probe exit status 1): the lock screen uses gtklock's own password check"
run "STUB_EXIT=4 $LOCK -d"
expect 'conversation module refused by gtklock: the lock without it' '[-m]' "[$MODULE]" '[-d]' refused '[-d]' --
expect_warning "conversation module refused by gtklock: the lock's exit status" 'exit status 4'
# No answer from gtklock is no refusal
export STUB_HELP_EXIT=124
run "$LOCK -d"
expect 'conversation module probe timed out: gtklock not run again' '[-m]' "[$MODULE]" '[-d]' refused
expect_warning 'conversation module probe timed out: warning' "(probe exit status 124, timed out)"
expect_warning "conversation module probe timed out: gtklock's exit status" 'exit status 1'
unset STUB_HELP_EXIT
# gtklock of another major version (Regolith's gtklock 2 on Ubuntu 24.04,
# whose -d returns 0 before it refuses the module): the module isn't given,
# and gtklock locks with its own check straight away
run "STUB_VERSION='gtklock v2.2.3' $LOCK -d"
expect "gtklock 2: locks with gtklock's own check" '[-d]' --
expect_probes 'gtklock 2: gtklock not asked whether it loads the module' 0
expect_stderr 'gtklock 2: warning' \
    "regolith-sway-gtklock: $MODULE is built for gtklock 4, not v2.2.3: the lock screen uses gtklock's own password check"
run "STUB_VERSION='gtklock v5.0.1' STUB_EXIT=3 $LOCK -d"
expect "gtklock 5: locks with gtklock's own check" '[-d]' --
expect_warning "gtklock 5: gtklock's exit status" 'exit status 3'
# A version gtklock doesn't tell is no other version
export STUB_ACCEPT=1
run "STUB_VERSION='' $LOCK -d"
expect 'gtklock version unknown: conversation module given' '[-m]' "[$MODULE]" '[-d]' --
expect_stderr 'gtklock version unknown: no warning' ''
unset STUB_ACCEPT
rm "$WORK/prefix/lib/regolith/gtklock/pam-conversation-module.so"
run "$LOCK -d"
expect "no conversation module: locks with gtklock's own check" '[-d]' --

# The keyboard layout indicator, as installed next to the script: given to
# gtklock as the conversation module is, alone or after it, each of them
# once
: > "$WORK/prefix/lib/regolith/gtklock/keyboard-layout-module.so"
LAYOUT=$WORK/prefix/bin/../lib/regolith/gtklock/keyboard-layout-module.so
export STUB_ACCEPT=1
run "$LOCK -d"
expect 'layout module: given to gtklock' '[-m]' "[$LAYOUT]" '[-d]' --
expect_probes 'layout module: gtklock not asked first, which would hold up the lock' 0
expect_stderr 'layout module: no warning' ''
: > "$WORK/prefix/lib/regolith/gtklock/pam-conversation-module.so"
run "$LOCK -d"
expect 'both modules: given to gtklock' '[-m]' "[$MODULE]" '[-m]' "[$LAYOUT]" '[-d]' --
expect_probes 'both modules: gtklock not asked first' 0
expect_stderr 'both modules: no warning' ''
mkdir -p "$WORK/home/.config/gtklock"
printf '[main]\nmodules=%s;powerbar-module.so;pam-conversation-module.so;%s\n' \
    "$WORK/prefix/lib/regolith/gtklock/keyboard-layout-module.so" "$MODULE" > "$WORK/home/.config/gtklock/config.ini"
run "$LOCK"
expect "both modules: loaded once each, with the user's modules" '[-m]' '[powerbar-module.so]' \
    '[-m]' '[pam-conversation-module.so]' '[-m]' "[$MODULE]" '[-m]' "[$LAYOUT]" --
run "STUB_EXIT=1 $LOCK -d"
expect 'both modules: exit status 1, both accepted: gtklock not run again' '[-m]' '[powerbar-module.so]' \
    '[-m]' '[pam-conversation-module.so]' '[-m]' "[$MODULE]" '[-m]' "[$LAYOUT]" '[-d]' --
expect_probes 'both modules: exit status 1: gtklock asked once, about both' 1
expect_stderr 'both modules: exit status 1, both accepted: the exit status, no warning' 'exit status 1'
unset STUB_ACCEPT
# gtklock refuses one of them: it locks with the other, and with the user's
# modules
run "STUB_REFUSE=keyboard-layout-module.so $LOCK -d"
expect 'layout module refused: locks with the conversation module' '[-m]' '[powerbar-module.so]' \
    '[-m]' '[pam-conversation-module.so]' '[-m]' "[$MODULE]" '[-m]' "[$LAYOUT]" '[-d]' refused \
    '[-m]' '[powerbar-module.so]' '[-m]' '[pam-conversation-module.so]' '[-m]' "[$MODULE]" '[-d]' --
expect_probes 'layout module refused: gtklock asked about both, then about each' 3
expect_stderr 'layout module refused: warning' \
    "regolith-sway-gtklock: gtklock can't load $LAYOUT (probe exit status 1): the keyboard layout isn't shown"
rm -r "$WORK/home/.config/gtklock"
run "STUB_REFUSE=pam-conversation-module.so $LOCK -d"
expect 'conversation module refused: locks with the layout module' '[-m]' "[$MODULE]" '[-m]' "[$LAYOUT]" \
    '[-d]' refused '[-m]' "[$LAYOUT]" '[-d]' --
expect_stderr 'conversation module refused: warning' \
    "regolith-sway-gtklock: gtklock can't load $MODULE (probe exit status 1): the lock screen uses gtklock's own password check"
run "$LOCK -d"
expect 'both modules refused: locks without them' '[-m]' "[$MODULE]" '[-m]' "[$LAYOUT]" '[-d]' refused '[-d]' --
expect_probes 'both modules refused: gtklock asked about both, then about each' 3
expect_stderr 'both modules refused: a warning for each' \
    "regolith-sway-gtklock: gtklock can't load $MODULE (probe exit status 1): the lock screen uses gtklock's own password check
regolith-sway-gtklock: gtklock can't load $LAYOUT (probe exit status 1): the keyboard layout isn't shown"
# No answer about both is no refusal, and no reason to wait for more
run "STUB_HELP_EXIT=124 $LOCK -d"
expect 'both modules, probe timed out: gtklock not run again' '[-m]' "[$MODULE]" '[-m]' "[$LAYOUT]" '[-d]' refused
expect_probes 'both modules, probe timed out: gtklock asked once' 1
expect_warning 'both modules, probe timed out: warning' \
    "whether it can load $MODULE $LAYOUT is unknown (probe exit status 124, timed out)"
expect_warning "both modules, probe timed out: gtklock's exit status" 'exit status 1'
# gtklock of another major version: neither is given
run "STUB_VERSION='gtklock v2.2.3' $LOCK -d"
expect 'both modules, gtklock 2: locks without them' '[-d]' --
expect_probes 'both modules, gtklock 2: gtklock not asked' 0
expect_stderr 'both modules, gtklock 2: a warning for each' \
    "regolith-sway-gtklock: $MODULE is built for gtklock 4, not v2.2.3: the lock screen uses gtklock's own password check
regolith-sway-gtklock: $LAYOUT is built for gtklock 4, not v2.2.3: the keyboard layout isn't shown"
mv "$WORK/prefix/lib/regolith/gtklock/gtklock-config-value" "$WORK/config-value"
run "$LOCK -d"
expect 'both modules, no config reader: locks without them' '[-d]' --
expect_warning 'both modules, no config reader: warning for the layout module' \
    "gtklock-config-value is missing: the keyboard layout isn't shown"
mv "$WORK/config-value" "$WORK/prefix/lib/regolith/gtklock/gtklock-config-value"
rm "$WORK/prefix/lib/regolith/gtklock/pam-conversation-module.so" \
    "$WORK/prefix/lib/regolith/gtklock/keyboard-layout-module.so"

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
    expect "clamshell, $panel: panel turned on" "[swaymsg output $panel enable]"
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
expect 'lid open: panel turned on' '[swaymsg output eDP-1 enable]'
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
