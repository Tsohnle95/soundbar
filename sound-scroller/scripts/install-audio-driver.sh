#!/bin/zsh
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
DRIVER_SOURCE="$SCRIPT_DIR/Drivers/ProxyAudioDevice.driver"
PLUGIN_DIR="/Library/Audio/Plug-Ins/HAL"
DRIVER_DESTINATION="$PLUGIN_DIR/ProxyAudioDevice.driver"
EXPECTED_BUNDLE_ID="net.briankendall.ProxyAudioDevice"

if [[ "${1:-}" != "--as-root" ]]; then
    /usr/bin/osascript \
        -e 'on run argv' \
        -e 'set scriptPath to item 1 of argv' \
        -e 'do shell script "/bin/zsh " & quoted form of scriptPath & " --as-root" with administrator privileges with prompt "Install or update Sound Scroller audio support? macOS will restart its audio service briefly."' \
        -e 'end run' \
        "$0"
    exit $?
fi

if [[ "$EUID" -ne 0 ]]; then
    echo "The installer did not receive administrator privileges." >&2
    exit 77
fi
if [[ ! -d "$DRIVER_SOURCE" ]]; then
    echo "The bundled Proxy Audio Device driver is missing: $DRIVER_SOURCE" >&2
    exit 2
fi

/usr/bin/codesign --verify --strict --deep "$DRIVER_SOURCE"
/bin/mkdir -p "$PLUGIN_DIR"

BACKUP=""
STAGED_OLD=""
if [[ -e "$DRIVER_DESTINATION" || -L "$DRIVER_DESTINATION" ]]; then
    if [[ ! -d "$DRIVER_DESTINATION" || -L "$DRIVER_DESTINATION" ]]; then
        echo "Refusing to replace a non-bundle or symlink at: $DRIVER_DESTINATION" >&2
        exit 17
    fi

    INSTALLED_BUNDLE_ID="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$DRIVER_DESTINATION/Contents/Info.plist")"
    if [[ "$INSTALLED_BUNDLE_ID" != "$EXPECTED_BUNDLE_ID" ]]; then
        echo "Refusing to replace a different audio driver ($INSTALLED_BUNDLE_ID)." >&2
        exit 17
    fi
    /usr/bin/codesign --verify --strict --deep "$DRIVER_DESTINATION"

    BACKUP="/private/tmp/SoundScroller-ProxyAudioDevice-previous-$(/bin/date +%Y%m%d-%H%M%S)-$$.driver"
    if [[ -e "$BACKUP" ]]; then
        echo "Refusing to overwrite an existing backup: $BACKUP" >&2
        exit 18
    fi
    /usr/bin/ditto "$DRIVER_DESTINATION" "$BACKUP"
    /usr/bin/codesign --verify --strict --deep "$BACKUP"
    STAGED_OLD="$PLUGIN_DIR/.SoundScroller-ProxyAudioDevice-previous-$$"
    if [[ -e "$STAGED_OLD" ]]; then
        echo "Refusing to overwrite a staging path: $STAGED_OLD" >&2
        exit 18
    fi
fi

rollback() {
    local exit_code="$1"
    trap - ERR INT TERM

    if [[ -e "$DRIVER_DESTINATION" || -L "$DRIVER_DESTINATION" ]]; then
        local failed_path="/private/tmp/SoundScroller-ProxyAudioDevice-failed-$(/bin/date +%Y%m%d-%H%M%S)-$$.driver"
        /bin/mv "$DRIVER_DESTINATION" "$failed_path" || true
    fi

    if [[ -n "$STAGED_OLD" && -e "$STAGED_OLD" ]]; then
        /bin/mv "$STAGED_OLD" "$DRIVER_DESTINATION" || true
    elif [[ -n "$BACKUP" && -d "$BACKUP" ]]; then
        /usr/bin/ditto "$BACKUP" "$DRIVER_DESTINATION" || true
    fi

    if [[ -e "$DRIVER_DESTINATION" ]]; then
        /usr/sbin/chown -R root:wheel "$DRIVER_DESTINATION" || true
    fi
    /usr/bin/killall coreaudiod || true
    echo "Driver update failed; the previous driver was restored when available." >&2
    exit "$exit_code"
}

trap 'rollback $?' ERR INT TERM

if [[ -n "$STAGED_OLD" ]]; then
    /bin/mv "$DRIVER_DESTINATION" "$STAGED_OLD"
fi
/usr/bin/ditto "$DRIVER_SOURCE" "$DRIVER_DESTINATION"
/usr/sbin/chown -R root:wheel "$DRIVER_DESTINATION"
/usr/bin/codesign --verify --strict --deep "$DRIVER_DESTINATION"
/usr/bin/killall coreaudiod

trap - ERR INT TERM
if [[ -n "$STAGED_OLD" && -e "$STAGED_OLD" ]]; then
    /bin/rm -R "$STAGED_OLD"
fi

if [[ -n "$BACKUP" ]]; then
    echo "Updated Proxy Audio Device, restarted coreaudiod, and saved the previous driver at $BACKUP."
else
    echo "Installed Proxy Audio Device and restarted coreaudiod."
fi
