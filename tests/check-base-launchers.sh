#!/bin/bash
# Check the terminal that Super+Enter runs (common/config.d/15_base_launchers).
# debian/rules picks it when the package is built, from the release in
# debian/changelog: xdg-terminal-exec, or x-terminal-emulator for Debian
# bookworm and Ubuntu jammy, which have no xdg-terminal-exec package, and for
# Ubuntu noble, whose 2023 xdg-terminal-exec snapshot falls back to xterm
# instead of the default terminal. For each
# release, write the terminal into a copy of the partial as the package build
# does, then run the Super+Enter command line as i3 and sway do (/bin/sh -c)
# against a stand-in systemd-run. Run from the top of the source tree
# (debian/rules runs it at build time).
set -eu

PARTIAL=$PWD/usr/share/regolith/common/config.d/15_base_launchers
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
status=0

fail() {
    echo "FAIL $*"
    status=1
}

resource='^set_from_resource \$wm\.program\.terminal wm\.program\.terminal '
binding=$(sed -n 's/^bindsym \$mod+\$wm\.binding\.terminal exec --no-startup-id //p' "$PARTIAL")
default=$(sed -n "s/${resource}//p" "$PARTIAL")
if [ -z "$binding" ] || [ -z "$default" ]; then
    echo "FAIL the terminal resource or binding is missing from $PARTIAL"
    exit 1
fi

# The partial as it is in the source tree is what builds outside debian/rules
# (Fedora, Arch) install.
if [ "$default" = /usr/bin/xdg-terminal-exec ]; then
    echo "ok   source tree: wm.program.terminal defaults to /usr/bin/xdg-terminal-exec"
else
    fail "source tree: wm.program.terminal defaults to '$default', expected /usr/bin/xdg-terminal-exec"
fi

mkdir "$WORK/bin"
printf '#!/bin/sh\necho "[systemd-run $*]"\n' > "$WORK/bin/systemd-run"
chmod +x "$WORK/bin/systemd-run"

# check <release> <terminal the build for that release must pick>
check() {
    local release=$1 terminal=$2
    local copy=$WORK/$1 got cmd
    cp "$PARTIAL" "$copy"
    if ! make -s -f debian/rules set-terminal DEB_DISTRIBUTION="$release" \
        PARTIAL="$copy" > "$WORK/make.log" 2>&1; then
        fail "$release: debian/rules set-terminal failed:"
        cat "$WORK/make.log"
        return
    fi
    got=$(sed -n "s/${resource}//p" "$copy")
    if [ "$got" != "/usr/bin/$terminal" ]; then
        fail "$release: wm.program.terminal defaults to '$got', expected /usr/bin/$terminal"
        return
    fi
    if ! diff <(grep -v "$resource" "$PARTIAL") <(grep -v "$resource" "$copy") > /dev/null; then
        fail "$release: the build changed more than the wm.program.terminal default"
        return
    fi
    cmd=${binding//\$wm.program.terminal/$got}
    got=$(PATH="$WORK/bin" /bin/sh -c "$cmd" 2>&1) || true
    if [ "$got" != "[systemd-run --user --scope /usr/bin/$terminal]" ]; then
        fail "$release: Super+Enter ran: $got"
        return
    fi
    echo "ok   $release: Super+Enter runs /usr/bin/$terminal"
}

check bookworm x-terminal-emulator
check jammy x-terminal-emulator
check trixie xdg-terminal-exec
check testing xdg-terminal-exec
check noble x-terminal-emulator
check questing xdg-terminal-exec
check resolute xdg-terminal-exec

exit $status
