#!/bin/sh
# Installs Pacezy, the usage of your Claude subscription at a glance: https://pacezy.net/
#
#   curl -fsSL https://pacezy.net/install.sh | sh
#   curl -fsSL https://pacezy.net/install.sh | sh -s -- --dry-run
#
# Options:
#   --dry-run       say what would change, change nothing
#   --uninstall     remove Pacezy; your settings stay, and it says where
#   --user          Linux: install for you only, in ~/.local, without administrator rights
#   --dir <folder>  Mac: put the app in this folder
#   --no-open       Mac: do not open Pacezy at the end
#   --help          show this text
#
# Exit codes: 0 done or already current, 1 failed (Pacezy is as it was; apt or Flatpak may have done part of their own
# work), 2 wrong option, 3 system not supported.
# It asks no question (sudo may ask for your password in a terminal), and sends nothing about you.
# Everything is inside braces: a download cut in the middle runs nothing.
{
set -eu

RELEASES="${PACEZY_RELEASES:-https://github.com/elaverdiere/pacezy/releases}"
TEAM=656995P55H
APP_ID=com.digitaltango.Pacezy
DRY=0; REMOVE=0; USER_ONLY=0; OPEN=1; DIR=""; TMP=""; SUDO=""; STAGED=0

say() { printf '%s\n' "$*"; }
fail() { printf 'pacezy: %s\n' "$*" >&2; exit 1; }
unsupported() { printf 'pacezy: %s\n' "$*" >&2; exit 3; }
wrong() { printf 'pacezy: %s (see --help)\n' "$*" >&2; exit 2; }
has() { command -v "$1" >/dev/null 2>&1; }
clean() {
    if [ -n "$TMP" ]; then rm -rf "$TMP"; fi
    if [ "$STAGED" = 1 ]; then rm -f "$PLACE.new" "$DESKTOP.new" "$ICON.new" "$DESKTOP.old" "$ICON.old"; fi
}

usage() {
    cat <<'TEXT'
Installs Pacezy: curl -fsSL https://pacezy.net/install.sh | sh -s -- [options]
  --dry-run       say what would change, change nothing
  --uninstall     remove Pacezy; your settings stay, and it says where
  --user          Linux: install for you only, in ~/.local, without administrator rights
  --dir <folder>  Mac: put the app in this folder
  --no-open       Mac: do not open Pacezy at the end
Exit codes: 0 done or already current, 1 failed (Pacezy is as it was; apt or Flatpak may have done part of their
own work), 2 wrong option, 3 system not supported.
TEXT
}

# --- Downloads ---------------------------------------------------------------------------------------------------

# An https address never falls back to plain http, not even through a redirect.
get() {
    if has curl; then
        case "$1" in
            https://*) curl -fsSL --proto '=https' --retry 2 -o "$2" "$1" ;;
            *) curl -fsSL -o "$2" "$1" ;;
        esac
    else
        case "$1" in
            https://*) wget_https "$1" "$2" ;;
            *) wget -q -O "$2" "$1" ;;
        esac
    fi
}

# wget would follow a redirect to plain http: each one is read and followed here.
wget_https() {
    address=$1
    hops=0
    while [ "$hops" -le 10 ]; do
        if answer=$(wget -S --max-redirect=0 -O "$2" "$address" 2>&1); then
            return 0
        fi
        next=$(printf '%s\n' "$answer" | sed -n 's/^ *[Ll]ocation: *\([^ ]*\).*$/\1/p' | head -n 1 | tr -d '\r')
        case "$next" in
            https://*) address=$next ;;
            "") return 1 ;;
            *) fail "$address leads to $next: refuses to leave https" ;;
        esac
        hops=$((hops + 1))
    done
    return 1
}

# The version is where <releases>/latest leads: <releases>/tag/<version>.
latest_version() {
    if has curl; then
        target=$(curl -fsS -o /dev/null -w '%{redirect_url}' "$RELEASES/latest") || target=""
    else
        case "$RELEASES" in
            https://*) set -- --max-redirect=0 ;;
            *) set -- ;;
        esac
        target=$(wget -S "$@" -O /dev/null "$RELEASES/latest" 2>&1 | sed -n 's/^.*[Ll]ocation: *\([^ ]*\).*$/\1/p' | head -n 1) || target=""
    fi
    VERSION=$(printf '%s' "${target##*/}" | tr -d '\r')
    case "$VERSION" in
        ""|*[!0-9.]*|.*|*.) fail "cannot read the latest version at $RELEASES" ;;
    esac
}

download() {
    TMP=$(mktemp -d "${TMPDIR:-/tmp}/pacezy.XXXXXX")
    chmod 755 "$TMP"    # apt reads the package as another user
    FILE="$TMP/$1"
    say "Downloading $1"
    get "$RELEASES/download/$VERSION/$1" "$FILE" || fail "cannot download $RELEASES/download/$VERSION/$1"
}

check_sum() {
    get "$RELEASES/download/$VERSION/$1.sha256" "$FILE.sha256" || fail "cannot download the SHA-256 of $1"
    want=$(awk '{ print $1; exit }' "$FILE.sha256")
    if has sha256sum; then got=$(sha256sum "$FILE"); else got=$(shasum -a 256 "$FILE"); fi
    got=${got%% *}
    [ "${#want}" = 64 ] && [ "$want" = "$got" ] || fail "the SHA-256 of $1 is not the published one: nothing installed"
}

# Whether version $1 is $2 or later, number by number.
at_least() {
    awk -v a="$1" -v b="$2" 'BEGIN {
        n = split(a, x, "."); m = split(b, y, "."); if (m > n) n = m
        for (i = 1; i <= n; i++) { if (x[i] + 0 > y[i] + 0) exit 0; if (x[i] + 0 < y[i] + 0) exit 1 }
        exit 0 }'
}

# Ends the run when the copy at $2, version $1, is already current.
stop_if_current() {
    if [ -n "$1" ] && at_least "$1" "$VERSION"; then
        say "pacezy $1 already installed: $2"
        exit 0
    fi
}

# --- Mac ---------------------------------------------------------------------------------------------------------

mac_find() {
    APP=""
    if [ -n "$DIR" ]; then
        if [ -d "$DIR/Pacezy.app" ]; then APP="$DIR/Pacezy.app"; fi
    else
        for folder in /Applications "$HOME/Applications"; do
            if [ -d "$folder/Pacezy.app" ]; then APP="$folder/Pacezy.app"; break; fi
        done
    fi
}

mac_folder() {
    if [ -n "$DIR" ]; then FOLDER=$DIR
    elif [ -n "$APP" ]; then FOLDER=${APP%/Pacezy.app}
    elif [ -w /Applications ]; then FOLDER=/Applications
    else FOLDER=$HOME/Applications
    fi
}

# The whole address of the program inside the app $1.
mac_program() {
    case "$1" in /*) ;; *) printf '%s/' "$PWD" ;; esac
    printf '%s\n' "$1/Contents/MacOS/Pacezy"
}

# LINK is the command in a terminal, a link to that program; empty when something else has its place.
mac_link() {
    LINK=$HOME/.local/bin/pacezy
    if [ -L "$LINK" ]; then
        case "$(readlink "$LINK")" in */Pacezy.app/Contents/MacOS/Pacezy) ;; *) LINK="" ;; esac
    elif [ -e "$LINK" ]; then LINK=""
    fi
}

mac_quit() {
    for pid in $(pgrep -x Pacezy || true); do
        if [ "$(ps -o comm= -p "$pid" 2>/dev/null)" = "$1/Contents/MacOS/Pacezy" ]; then kill "$pid" || true; fi
    done
}

mac_install() {
    major=$(sw_vers -productVersion | cut -d. -f1)
    [ "$major" -ge 14 ] || unsupported "Pacezy needs macOS 14 or later"
    latest_version
    mac_find
    if [ -n "$APP" ]; then
        old=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist" 2>/dev/null) || old=""
        stop_if_current "$old" "$APP"
    fi
    mac_folder
    target=$FOLDER/Pacezy.app
    mac_link
    if [ "$DRY" = 1 ]; then
        say "Would download $RELEASES/download/$VERSION/Pacezy-$VERSION.zip"
        say "Would check that Digital Tango (team $TEAM) signed the app"
        if [ -n "$APP" ]; then say "Would replace $target"; else say "Would put the app in $target"; fi
        if [ -n "$LINK" ]; then say "Would link $LINK"; fi
        if [ "$OPEN" = 1 ]; then say "Would open Pacezy"; fi
        exit 0
    fi
    download "Pacezy-$VERSION.zip"
    ditto -x -k "$FILE" "$TMP/new" 2>/dev/null || fail "the download is damaged: nothing installed"
    codesign --verify --deep --strict \
        -R="anchor apple generic and certificate leaf[subject.OU] = \"$TEAM\"" "$TMP/new/Pacezy.app" 2>/dev/null \
        || fail "the signature of the app is not Digital Tango's: nothing installed"
    mkdir -p "$FOLDER" || fail "cannot create $FOLDER"
    # Copied beside its place first: the exchange is two renames, and the old copy comes back if the second one fails.
    next=$FOLDER/.Pacezy-$$.new; previous=$FOLDER/.Pacezy-$$.old
    ditto "$TMP/new/Pacezy.app" "$next" || { rm -rf "$next"; fail "cannot write in $FOLDER"; }
    if [ -n "$APP" ]; then
        mv "$target" "$previous" || { rm -rf "$next"; fail "cannot replace $target"; }
    fi
    if ! mv "$next" "$target"; then
        if [ -n "$APP" ]; then mv "$previous" "$target"; fi
        rm -rf "$next"
        fail "cannot write $target"
    fi
    if [ -n "$APP" ]; then rm -rf "$previous"; fi
    if [ -n "$LINK" ]; then
        # Without the link only the short name is missing: no reason to fail.
        { mkdir -p "${LINK%/*}" && ln -sf "$(mac_program "$target")" "$LINK"; } 2>/dev/null || LINK=""
    fi
    if [ "$OPEN" = 1 ]; then
        mac_quit "$target"
        open "$target" || say "Open Pacezy from your applications."
    fi
    say "Its icon is in the menu bar: click it, then choose \"Sign in with Claude\"."
    if [ -n "$LINK" ]; then say "In a terminal: $LINK status"; fi
    say "pacezy $VERSION installed: $target"
}

mac_uninstall() {
    mac_find
    if [ -z "$APP" ]; then say "pacezy is not installed"; exit 0; fi
    link=""
    if [ "$(readlink "$HOME/.local/bin/pacezy")" = "$(mac_program "$APP")" ]; then link=$HOME/.local/bin/pacezy; fi
    if [ "$DRY" = 1 ]; then
        say "Would remove $APP"
        if [ -n "$link" ]; then say "Would remove $link"; fi
        exit 0
    fi
    mac_quit "$APP"
    rm -rf "$APP" || fail "cannot remove $APP"
    if [ -n "$link" ]; then rm -f "$link"; fi
    say "Your settings stay in $HOME/Library/Preferences/com.digitaltango.pacezy.plist, and your sign-in in the Keychain."
    say "pacezy removed: $APP"
}

# --- Linux -------------------------------------------------------------------------------------------------------

# How to become administrator: root, sudo without a password, or sudo that can ask in a terminal.
find_rights() {
    if [ "$(id -u)" = 0 ]; then return 0; fi
    has sudo || return 1
    if sudo -n true 2>/dev/null || { [ -t 1 ] && [ -r /dev/tty ]; }; then SUDO=sudo; return 0; fi
    return 1
}

# Sets WAY (package, home or flatpak), PLACE and OLD (the version there now, empty when none).
linux_find() {
    WAY=""; OLD=""
    if [ "$USER_ONLY" = 0 ] && has dpkg-query; then
        OLD=$(dpkg-query -W -f='${db:Status-Abbrev}${Version}' pacezy 2>/dev/null | sed -n 's/^ii *//p') || OLD=""
        if [ -n "$OLD" ]; then WAY=package; PLACE=/usr/bin/pacezy; return 0; fi
    fi
    if [ -x "$HOME/.local/bin/pacezy" ]; then
        WAY=home; PLACE=$HOME/.local/bin/pacezy
        OLD=$("$PLACE" --version 2>/dev/null | sed -n 's/^Pacezy //p') || OLD=""
        return 0
    fi
    # Asked anything, Flatpak creates its folders in the home: look for the app's folder first. And Flatpak does not know
    # the version of the bundle: the program says it.
    if has flatpak && [ -d "${XDG_DATA_HOME:-$HOME/.local/share}/flatpak/app/$APP_ID" ]; then
        WAY=flatpak; PLACE="$APP_ID (Flatpak)"
        OLD=$(flatpak run --user "$APP_ID" --version 2>/dev/null </dev/null | sed -n 's/^Pacezy //p') || OLD=""
    fi
}

linux_choose() {
    if [ "$USER_ONLY" = 0 ] && has apt-get && has dpkg-query && find_rights; then WAY=package; PLACE=/usr/bin/pacezy
    elif has dpkg-deb || has ar; then WAY=home; PLACE=$HOME/.local/bin/pacezy
    elif has flatpak; then WAY=flatpak; PLACE="$APP_ID (Flatpak)"
    else unsupported "nothing here can open the package: install dpkg, binutils or flatpak, then run this again"
    fi
}

# Called before `||`, where set -e does not act: each step is chained to the next.
unpack_deb() {
    mkdir "$TMP/files" || return 1
    if has dpkg-deb; then dpkg-deb -x "$FILE" "$TMP/files"; return; fi
    member=$(ar t "$FILE" | grep '^data\.tar') && ar p "$FILE" "$member" > "$TMP/$member" \
        && tar -xf "$TMP/$member" -C "$TMP/files"
}

home_files() {
    DESKTOP=$HOME/.local/share/applications/$APP_ID.desktop
    ICON=$HOME/.local/share/icons/hicolor/scalable/apps/$APP_ID.svg
}

linux_install_home() {
    unpack_deb || fail "the package is damaged: nothing installed"
    home_files
    mkdir -p "$HOME/.local/bin" "${DESKTOP%/*}" "${ICON%/*}" || fail "cannot write in $HOME/.local"
    # All three are written beside their places first: a failure leaves what was there.
    STAGED=1
    # The menu may not have ~/.local/bin in its path: the entry names the whole address.
    { sed "s|^Exec=pacezy|Exec=\"$PLACE\"|" "$TMP/files/usr/share/applications/$APP_ID.desktop" > "$DESKTOP.new" \
        && cp "$TMP/files/usr/share/icons/hicolor/scalable/apps/$APP_ID.svg" "$ICON.new" \
        && cp "$TMP/files/usr/bin/pacezy" "$PLACE.new" && chmod 755 "$PLACE.new" \
        && keep "$DESKTOP" && keep "$ICON"; } || fail "cannot write in $HOME/.local: nothing installed"
    # A program that runs cannot be written over, but it can be renamed over. It goes last: when a rename fails, only
    # the entry and the icon have to be put back.
    if ! { mv -f "$DESKTOP.new" "$DESKTOP" && mv -f "$ICON.new" "$ICON" && mv -f "$PLACE.new" "$PLACE"; }; then
        put_back "$DESKTOP"; put_back "$ICON"
        fail "cannot write $PLACE: nothing installed"
    fi
}

# A copy of the file $1, when there is one, and the way back to it.
keep() { rm -f "$1.old" && { [ ! -e "$1" ] || cp -p "$1" "$1.old"; }; }
put_back() { if [ -e "$1.old" ]; then mv -f "$1.old" "$1" || true; else rm -f "$1" || true; fi; }

# The processes of Pacezy: the person's own, or everyone's for root.
linux_running() {
    has pgrep || return 0
    if [ "$(id -u)" = 0 ]; then pgrep -x pacezy || true; else pgrep -u "$(id -u)" -x pacezy || true; fi
}

# A copy that still runs is the old one, and it would keep the new one from opening.
linux_stop() {
    if ! has pgrep; then say "If Pacezy is running, quit it."; return 0; fi
    pids=$(linux_running)
    if [ -z "$pids" ]; then return 0; fi
    for pid in $pids; do kill "$pid" 2>/dev/null || true; done
    say "Pacezy was running and has been stopped."
}

linux_install() {
    latest_version
    linux_find
    stop_if_current "$OLD" "${PLACE:-}"
    if [ -z "$WAY" ]; then linux_choose
    elif [ "$WAY" = package ]; then find_rights || fail "updating the package needs administrator rights: sudo apt upgrade pacezy"
    fi
    case "$WAY" in
        flatpak) name="pacezy-$VERSION-$FLATPAK_ARCH.flatpak" ;;
        *) name="pacezy_${VERSION}_$DEB_ARCH.deb" ;;
    esac
    if [ "$DRY" = 1 ]; then
        say "Would download $RELEASES/download/$VERSION/$name"
        say "Would check its SHA-256"
        case "$WAY" in
            package) say "Would install it with apt${SUDO:+, through sudo}, and add the signed repository https://pacezy.net/apt for updates" ;;
            home) home_files; say "Would write $PLACE"; say "Would write $DESKTOP"; say "Would write $ICON" ;;
            flatpak) say "Would install it with Flatpak, for you only, and its runtime from Flathub" ;;
        esac
        if [ -n "$OLD" ] && [ -n "$(linux_running)" ]; then say "Would stop the running Pacezy"; fi
        exit 0
    fi
    download "$name"
    check_sum "$name"
    case "$WAY" in
        package)
            $SUDO env DEBIAN_FRONTEND=noninteractive apt-get install -y -q "$FILE" </dev/null >"$TMP/log" 2>&1 \
                || { tail -n 5 "$TMP/log" >&2; fail "apt refused the package"; } ;;
        home) linux_install_home ;;
        flatpak)
            { flatpak remote-add --user --if-not-exists flathub https://dl.flathub.org/repo/flathub.flatpakrepo \
                && flatpak install --user -y --noninteractive "$FILE"; } </dev/null >"$TMP/log" 2>&1 \
                || { tail -n 5 "$TMP/log" >&2; fail "Flatpak refused the package"; } ;;
    esac
    if [ -n "$OLD" ]; then linux_stop; fi
    say "Open Pacezy from your applications: its icon sits beside the clock. Click it, then \"Sign in with Claude\"."
    say "pacezy $VERSION installed: $PLACE"
}

linux_uninstall() {
    linux_find
    if [ -z "$WAY" ]; then say "pacezy is not installed"; exit 0; fi
    config=${XDG_CONFIG_HOME:-$HOME/.config}
    autostart=$config/autostart/$APP_ID.desktop
    if [ "$DRY" = 1 ]; then
        case "$WAY" in
            package)
                dpkg-query -L pacezy | while IFS= read -r file; do
                    if [ -f "$file" ]; then say "Would remove $file"; fi
                done ;;
            home)
                home_files
                say "Would remove $PLACE"
                for file in "$DESKTOP" "$ICON"; do if [ -e "$file" ]; then say "Would remove $file"; fi; done ;;
            flatpak) say "Would remove $PLACE" ;;
        esac
        if [ -e "$autostart" ]; then say "Would remove $autostart"; fi
        if [ -n "$(linux_running)" ]; then say "Would stop the running Pacezy"; fi
        exit 0
    fi
    case "$WAY" in
        package)
            find_rights || fail "removing the package needs administrator rights: sudo apt purge pacezy"
            $SUDO env DEBIAN_FRONTEND=noninteractive apt-get purge -y -q pacezy </dev/null >/dev/null 2>&1 \
                || fail "apt could not remove pacezy" ;;
        home) home_files; rm -f "$PLACE" "$DESKTOP" "$ICON" ;;
        flatpak) flatpak uninstall --user -y --noninteractive "$APP_ID" </dev/null >/dev/null || fail "Flatpak could not remove Pacezy" ;;
    esac
    linux_stop
    rm -f "$autostart"    # it would open a program that is gone
    say "Your settings and your sign-in stay in $config/pacezy: delete that folder to forget them."
    say "pacezy removed: $PLACE"
}

# --- Start -------------------------------------------------------------------------------------------------------

main() {
    while [ $# -gt 0 ]; do
        case "$1" in
            --dry-run) DRY=1 ;;
            --uninstall) REMOVE=1 ;;
            --user) USER_ONLY=1 ;;
            --no-open) OPEN=0 ;;
            --dir) [ $# -ge 2 ] && [ -n "$2" ] || wrong "--dir needs a folder"; DIR=${2%/}; shift ;;
            --help|-h) usage; exit 0 ;;
            *) wrong "unknown option $1" ;;
        esac
        shift
    done
    system=$(uname -s); machine=$(uname -m)
    case "$machine" in
        x86_64|amd64) DEB_ARCH=amd64; FLATPAK_ARCH=x86_64 ;;
        arm64|aarch64) DEB_ARCH=arm64; FLATPAK_ARCH=aarch64 ;;
        *) unsupported "Pacezy does not run on this processor ($system $machine)" ;;
    esac
    case "$system" in
        Darwin) kind=mac ;;
        Linux) kind=linux ;;
        *) unsupported "Pacezy does not run on $system: Mac and Linux only" ;;
    esac
    case "$kind" in
        mac) [ "$USER_ONLY" = 0 ] || wrong "--user is for Linux only" ;;
        linux)
            [ -z "$DIR" ] || wrong "--dir is for the Mac only"
            if [ "$OPEN" = 0 ]; then say "--no-open is for the Mac: on Linux nothing is opened."; fi ;;
    esac
    if [ "$REMOVE" = 0 ]; then has curl || has wget || fail "curl or wget is needed"; fi
    trap clean EXIT
    trap 'exit 1' HUP INT TERM
    if [ "$REMOVE" = 1 ]; then "${kind}_uninstall"; else "${kind}_install"; fi
}

main "$@"
}
