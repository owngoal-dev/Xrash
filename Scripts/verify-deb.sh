#!/usr/bin/env bash
# Verify a packaged Xrash .deb: control fields, payload layout, and the
# install prefix baked into the LaunchDaemon plist and maintainer scripts.

set -Eeuo pipefail

if [[ "$#" -ne 5 ]]; then
    echo "usage: $0 <deb> <package-id> <version> <architecture> <install-prefix>" >&2
    exit 64
fi

deb="$1"
package_id="$2"
version="$3"
architecture="$4"
install_prefix="$5"

[[ -f "$deb" ]] || { echo "error: missing package: $deb" >&2; exit 66; }

expect() {
    local label="$1" actual="$2" wanted="$3"
    [[ "$actual" == "$wanted" ]] || {
        echo "error: $label is '$actual', expected '$wanted'" >&2
        exit 65
    }
}

expect "Package" "$(dpkg-deb -f "$deb" Package)" "$package_id"
expect "Version" "$(dpkg-deb -f "$deb" Version)" "$version"
expect "Architecture" "$(dpkg-deb -f "$deb" Architecture)" "$architecture"

contents="$(dpkg-deb --contents "$deb")"
for payload in \
    "/Applications/Xrash.app/Xrash" \
    "/Applications/Xrash.app/Info.plist" \
    "/Applications/Xrash.app/Licenses.json" \
    "/usr/libexec/xrashd" \
    "/Library/LaunchDaemons/wiki.qaq.xrashd.plist"
do
    grep -F ".$install_prefix$payload" <<<"$contents" >/dev/null || {
        echo "error: package is missing $install_prefix$payload" >&2
        exit 65
    }
done

# Nothing may ship outside the prefix: on rootless every path lives under
# /var/jb, and a stray rootful path would install onto the sealed system.
if [[ -n "$install_prefix" ]]; then
    while IFS= read -r path; do
        [[ -n "$path" ]] || continue
        [[ "$path" == ".$install_prefix/"* ]] && continue
        # What is left may only be a directory on the way to the prefix. The
        # trailing slash is what makes this a component match: without it
        # './var/j' would pass as a prefix of './var/jb/'.
        [[ "$path" == */ && ".$install_prefix/" == "$path"* ]] || {
            echo "error: package ships '$path' outside $install_prefix" >&2
            exit 65
        }
    done < <(awk '{print $6}' <<<"$contents")
fi

payload_root="$(mktemp -d "${TMPDIR:-/tmp}/xrash-verify.XXXXXX")"
trap 'rm -rf "$payload_root"' EXIT
dpkg-deb -x "$deb" "$payload_root"
installed_plist="$payload_root$install_prefix/Library/LaunchDaemons/wiki.qaq.xrashd.plist"
expect "LaunchDaemon label" "$(/usr/libexec/PlistBuddy -c 'Print :Label' "$installed_plist")" "wiki.qaq.xrashd"
expect "LaunchDaemon program" \
    "$(/usr/libexec/PlistBuddy -c 'Print :ProgramArguments:0' "$installed_plist")" \
    "$install_prefix/usr/libexec/xrashd"
expect "LaunchDaemon user" \
    "$(/usr/libexec/PlistBuddy -c 'Print :UserName' "$installed_plist")" \
    "root"
# Roothide's launchctl moves every watched path into the bootstrap unless it
# is spelled under /rootfs/; rootless leaves them alone.
rootfs_prefix=/rootfs
[[ -z "$install_prefix" ]] || rootfs_prefix=
expect "LaunchDaemon watched report directory" \
    "$(/usr/libexec/PlistBuddy -c 'Print :WatchPaths:0' "$installed_plist")" \
    "$rootfs_prefix/private/var/mobile/Library/Logs/CrashReporter"
if grep -F '@ROOTFS@' "$installed_plist" >/dev/null; then
    echo "error: LaunchDaemon plist kept an unsubstituted rootfs prefix" >&2
    exit 65
fi
# On-demand is the contract: no KeepAlive, no RunAtLoad.
for key in KeepAlive RunAtLoad; do
    if /usr/libexec/PlistBuddy -c "Print :$key" "$installed_plist" >/dev/null 2>&1; then
        echo "error: LaunchDaemon plist sets $key" >&2
        exit 65
    fi
done

# The app icon has to survive into the bundle; without the key the app
# installs with a blank icon and nothing warns.
app_info="$payload_root$install_prefix/Applications/Xrash.app/Info.plist"
/usr/libexec/PlistBuddy -c 'Print :CFBundleIcons' "$app_info" >/dev/null 2>&1 || {
    echo "error: app Info.plist carries no CFBundleIcons" >&2
    exit 65
}

for script in postinst prerm postrm; do
    body="$(dpkg-deb -I "$deb" "$script")"
    if grep -F '@PREFIX@' <<<"$body" >/dev/null; then
        echo "error: $script kept an unsubstituted install prefix" >&2
        exit 65
    fi
    # `<id>2>/dev/null` is valid sh with the wrong launchctl label.
    if grep -E '[A-Za-z0-9_@]2>' <<<"$body" >/dev/null; then
        echo "error: $script has a word glued to a redirect" >&2
        exit 65
    fi
    # dpkg runs maintainer scripts as root; `mkdir -p` leaves intermediate
    # directories owned by root instead of mobile (501:501).
    if sed 's/#.*//' <<<"$body" | grep -E '(^|[[:space:];&|(])mkdir[[:space:]]+([^;&|]*[[:space:]])?(-[A-Za-z]*p[A-Za-z]*|--parents)([[:space:];&|)]|$)' >/dev/null; then
        echo "error: $script must not run mkdir -p as root; create each directory level individually and chown to mobile" >&2
        exit 65
    fi
    expect "$script daemon label" "$(grep -c '^label=wiki.qaq.xrashd$' <<<"$body")" "1"
done

dpkg-deb -I "$deb" postinst \
    | grep -F "launch_plist=\"$install_prefix/Library/LaunchDaemons/\$label.plist\"" >/dev/null || {
    echo "error: postinst does not bootstrap the installed LaunchDaemon plist" >&2
    exit 65
}

echo "Verified $(basename "$deb") ($architecture, prefix '${install_prefix:-/}')"
