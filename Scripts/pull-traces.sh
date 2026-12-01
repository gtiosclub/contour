#!/bin/bash
#
# pull-traces.sh — copy the traces a debug build kept on an iPhone to this Mac.
#
# Debug builds write a line of JSON for every change in a run: scans, what was
# heard, plans, each key's guidance and why it ended, everything said, and a
# summary of the frames once a second while guiding. One file per launch, in
# the app's Documents/Traces (ContourApp/ContourApp/Debug/DebugTrace.swift).
# This copies them into one folder, with the phone's crash reports for the app,
# and shows the end of the newest.
#
# A trace that just stops, with no app.terminate or app.exception at the end,
# crashed (look for a ContourApp .ips from that time), was stopped by iOS, or
# was swiped away.
#
# USAGE
#   Scripts/pull-traces.sh [bundle-id] [device] [destination]
#
#   bundle-id    The app's bundle id. Default: the one app named ContourApp on
#                the phone. Pass "" to keep the default and give a device.
#   device       UDID or name, as `xcrun devicectl list devices` shows them.
#                Default: the one iPhone on a cable, else the only one reachable.
#   destination  Default: ~/Downloads/Contour traces <date and time>.
#
# The phone has to be unlocked. The app keeps its 30 newest traces.
#
# To watch a run live instead, open Console, pick the iPhone, turn on
# Action > Include Info Messages, and search for category:Trace.

set -euo pipefail

bundle=${1:-}
device=${2:-}
destination=${3:-"$HOME/Downloads/Contour traces $(date +%Y-%m-%d-%H%M)"}
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

# devicectl's JSON is the stable output; the tables can change between Xcodes.
value() { plutil -extract "$1" raw -o - "$2"; }

# Xcode's own way to the same files, for when devicectl can't copy them.
use_xcode() {
    cat >&2 <<EOF

Copy them with Xcode instead: Window > Devices and Simulators, pick the iPhone,
select ContourApp under Installed Apps, then Download Container from its menu.
The traces are inside the downloaded container, in AppData/Documents/Traces.
EOF
    exit 1
}

if [[ -z $device ]]; then
    phones="properties.hardware.reality = 'physical' AND properties.hardware.platform = 'iOS'"
    for filter in "$phones AND properties.connection.transportType = 'wired'" \
                  "$phones AND properties.connection.transportType != nil"; do
        xcrun devicectl list devices --filter "$filter" --quiet --json-output "$work/devices.json"
        count=$(value result.devices "$work/devices.json")
        if [[ $count == 1 ]]; then
            device=$(value result.devices.0.properties.hardware.udid "$work/devices.json")
            break
        elif (( count > 1 )); then
            echo "More than one iPhone is connected. Pass the one to use as the second argument:" >&2
            xcrun devicectl list devices --filter "$filter" >&2
            exit 1
        fi
    done
    if [[ -z $device ]]; then
        echo "No iPhone found. Plug it in, unlock it and try again." >&2
        exit 1
    fi
fi

if [[ -z $bundle ]]; then
    xcrun devicectl device info apps --device "$device" --filter "name = 'ContourApp'" \
        --quiet --json-output "$work/apps.json"
    count=$(value result.apps "$work/apps.json")
    if [[ $count != 1 ]]; then
        echo "Found $count apps named ContourApp on $device. Pass the bundle id as the first argument:" >&2
        xcrun devicectl device info apps --device "$device" --filter "name = 'ContourApp'" >&2
        exit 1
    fi
    bundle=$(value result.apps.0.bundleIdentifier "$work/apps.json")
fi

# The user on an iPhone is always "mobile". Copies from an app's container
# have been reported to need it.
copy() {
    xcrun devicectl device copy from --device "$device" --user mobile --domain-type appDataContainer \
        --domain-identifier "$bundle" --quiet "$@"
}

mkdir -p "$work/copy"
echo "Copying Documents/Traces of $bundle from $device..."
if ! copy --source Documents/Traces --destination "$work/copy/Traces" --timeout 300; then
    # Copying a whole folder has been reported to time out, while single files
    # copy fine.
    echo "Copying the folder failed. Copying one file at a time instead..." >&2
    rm -rf "$work/copy" && mkdir -p "$work/copy"
    xcrun devicectl device info files --device "$device" --username mobile --domain-type appDataContainer \
        --domain-identifier "$bundle" --subdirectory Documents/Traces --quiet \
        --json-output "$work/files.json" || use_xcode
    # Only the names are needed, so this doesn't depend on how the listing is laid out.
    names=$(grep -oE '[0-9]{4}-[0-9]{2}-[0-9]{2}-[0-9]{6}\.jsonl' "$work/files.json" | sort -u || true)
    if [[ -z $names ]]; then
        echo "No traces on the phone. Has a debug build of the app run on it?" >&2
        exit 1
    fi
    for name in $names; do
        copy --source "Documents/Traces/$name" --destination "$work/copy/$name" --timeout 60 \
            || echo "Couldn't copy $name." >&2
    done
fi

# Wherever devicectl put them, they go side by side in one folder.
mkdir -p "$destination"
traces=0
while IFS= read -r -d '' trace; do
    mv -f "$trace" "$destination/"
    traces=$((traces + 1))
done < <(find "$work/copy" -type f -name '*.jsonl' -print0)

if [[ $traces == 0 ]]; then
    rmdir "$destination" 2>/dev/null || true
    echo "No traces came off the phone. Has a debug build of the app run on it?" >&2
    exit 1
fi

# iOS keeps crash reports outside the app, named for the process and the time.
# Getting them is a bonus: failing here never fails the copy of the traces.
reports=0
if xcrun devicectl device info files --device "$device" --domain-type systemCrashLogs --no-recurse \
        --quiet --json-output "$work/crashes.json" 2>/dev/null; then
    for name in $(grep -oE '[^"/]*ContourApp[^"/]*\.ips' "$work/crashes.json" | sort -u || true); do
        if xcrun devicectl device copy from --device "$device" --domain-type systemCrashLogs \
                --source "$name" --destination "$destination/$name" --quiet --timeout 60; then
            reports=$((reports + 1))
        else
            echo "Couldn't copy the crash report $name." >&2
        fi
    done
else
    echo "Couldn't list the phone's crash reports." >&2
fi

# Names are the launch's local time, so the last one is the newest.
newest=$(find "$destination" -maxdepth 1 -name '*.jsonl' -exec basename {} \; | sort | tail -n 1)
echo "$traces traces and $reports ContourApp crash reports in $destination"
echo
echo "Newest: $newest. Its last 20 lines:"
tail -n 20 "$destination/$newest"
