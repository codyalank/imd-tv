#!/bin/sh
# Build (paid team signing), install and launch House TV on a paired Apple TV.
#   sh apple/scripts/install-tv.sh            # first paired tvOS device
#   HTV_ATV=<coredevice-id|name> sh apple/scripts/install-tv.sh
# Paid team (92AT8TUNZN): profiles last a year; re-run this to renew the install.
set -eu
here=$(cd "$(dirname "$0")/.." && pwd)
dd=${HTV_DERIVED:-$HOME/Library/Developer/Xcode/DerivedData/HouseTV-cli}
json=$(mktemp)
xcrun devicectl list devices --json-output "$json" >/dev/null
pick=$(python3 - "$json" "${HTV_ATV:-}" <<'EOF'
import json, sys
want = sys.argv[2]
for d in json.load(open(sys.argv[1]))["result"]["devices"]:
    hw, props = d.get("hardwareProperties", {}), d.get("deviceProperties", {})
    if hw.get("platform") != "tvOS":
        continue
    if want and want not in (d.get("identifier"), props.get("name"), hw.get("udid")):
        continue
    print(d["identifier"], hw.get("udid", ""), props.get("name", "?").replace(" ", "_"))
    break
EOF
)
rm -f "$json"
if [ -z "$pick" ]; then
  echo "No paired Apple TV found. On the TV: Settings > Remotes and Devices > Remote App and Devices,"
  echo "then in Xcode: Window > Devices and Simulators, select it, Pair, enter the code shown on the TV."
  exit 1
fi
set -- $pick
dev=$1; udid=$2; name=$3
echo "Apple TV: $name ($udid)"

copy=${TMPDIR:-/tmp}/housetv-apple
rsync -a --delete --exclude .build --exclude "*.xcodeproj" "$here/" "$copy/"
cd "$copy"
xcodegen generate --quiet
xcodebuild -project HouseTV.xcodeproj -scheme HouseTV -configuration Release \
  -destination "id=$udid" -derivedDataPath "$dd" -allowProvisioningUpdates -allowProvisioningDeviceRegistration build -quiet
app="$dd/Build/Products/Release-appletvos/HouseTV.app"
xcrun devicectl device install app --device "$dev" "$app"
xcrun devicectl device process launch --terminate-existing --device "$dev" net.codylab.housetv
echo "Installed and launched on $name. Profile expires:"
security cms -D -i "$app/embedded.mobileprovision" | plutil -extract ExpirationDate raw -o - -
