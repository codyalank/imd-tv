#!/usr/bin/env bash
# Publish a House TV release to the House Channel relay: every House TV picks it up (OTA, one OK on the remote),
# the same way the House Channel app updates.
#   sh scripts/publish-house.sh            bump the house build, test, build release, upload, flip latest.json
#   NO_BUMP=1 sh scripts/publish-house.sh  republish the current build
# Needs the release key: ~/.android/housetv-release.jks + ~/.config/housetv/keystore.properties (0600). Lose it and
# every TV needs an uninstall + reinstall (its playlists and logins go with it).
set -euo pipefail
cd "$(dirname "$0")/.."
REPO=$(pwd)

export JAVA_HOME="${JAVA_HOME:-/opt/homebrew/opt/openjdk@17/libexec/openjdk.jdk/Contents/Home}"
SDK="${ANDROID_HOME:-$HOME/Library/Android/sdk}"
BT="$(ls -d "$SDK"/build-tools/* | sort -V | tail -1)"
APKSIGNER="$BT/apksigner"; AAPT2="$BT/aapt2"
CT=129
REMOTE_DIR=/opt/housechannel/updates/housetv
RELAY=http://10.0.0.129:8000
# SHA-256 of the House TV signing certificate. A different key can never update installed TVs.
CERT_SHA256=dd3df6cecaac893774d3a846d498cfa1a6c8b0633240a1100a61ec3b7034935c

if [[ "${NO_BUMP:-0}" != "1" ]]; then
  python3 - <<'PY'
import re, pathlib
p = pathlib.Path("house.properties"); s = p.read_text()
n = int(re.search(r"^build=(\d+)", s, re.M)[1]) + 1
p.write_text(re.sub(r"^build=\d+", f"build={n}", s, flags=re.M))
PY
fi

# ~/Projects is SMB: Gradle there hangs on file locks, so build from a local copy.
BUILD="${TMPDIR:-/tmp}/housetv-release"
mkdir -p "$BUILD"
rsync -a --delete --exclude build --exclude .gradle --exclude '*/build' --exclude .git "$REPO/" "$BUILD/"
cd "$BUILD"
chmod +x gradlew
./gradlew -q --console=plain :housesync:test :app:assembleRelease
APK=app/build/outputs/apk/release/app-release.apk

badging=$("$AAPT2" dump badging "$APK" 2>/dev/null | head -1 || true)
CODE=$(sed -E "s/.*versionCode='([0-9]+)'.*/\1/" <<<"$badging")
NAME=$(sed -E "s/.*versionName='([^']+)'.*/\1/" <<<"$badging")
[[ "$badging" == *"name='net.codylab.housetv'"* && "$CODE" =~ ^[0-9]+$ ]] || { echo "refusing: unexpected APK ($badging)" >&2; exit 1; }
echo "== built $NAME ($CODE)"
cert=$("$APKSIGNER" verify --print-certs "$APK" | awk -F': ' '/Signer #1 certificate SHA-256 digest/{print $2}')
[[ "$cert" == "$CERT_SHA256" ]] || { echo "refusing: APK not signed with the House TV key ($cert)" >&2; exit 1; }

FILE="house-tv-$CODE.apk"
SHA=$(shasum -a 256 "$APK" | cut -d' ' -f1)
SIZE=$(stat -f %z "$APK")
python3 -c "import json; json.dump({'version_code': $CODE, 'version_name': '$NAME', 'sha256': '$SHA',
  'size': $SIZE, 'file': '$FILE'}, open('/tmp/housetv-latest.json', 'w'), indent=2)"

# Upload the APK first, then swap the manifest atomically, then keep the last 3 builds.
cat "$APK" | ssh proxmox "cat > /tmp/$FILE"
cat /tmp/housetv-latest.json | ssh proxmox "cat > /tmp/housetv-latest.json"
ssh proxmox "pct exec $CT -- mkdir -p $REMOTE_DIR \
  && pct push $CT /tmp/$FILE $REMOTE_DIR/$FILE \
  && pct push $CT /tmp/housetv-latest.json $REMOTE_DIR/latest.json.tmp \
  && pct exec $CT -- sh -c 'mv $REMOTE_DIR/latest.json.tmp $REMOTE_DIR/latest.json \
       && ls -t $REMOTE_DIR/house-tv-*.apk | tail -n +4 | xargs -r rm --' \
  && rm -f /tmp/$FILE /tmp/housetv-latest.json"
cp "$APK" "${TMPDIR:-/tmp}/$FILE"

served=$(curl -sf "$RELAY/api/update/housetv")
echo "   relay now offers: $served"
[[ "$served" == *"\"version_code\":$CODE"* ]] || { echo "publish FAILED: relay doesn't offer $CODE" >&2; exit 1; }
curl -sf "$RELAY/update/housetv/$FILE" | shasum -a 256 | grep -q "^$SHA" \
  || { echo "publish FAILED: served APK checksum mismatch" >&2; exit 1; }
echo "published $NAME. House TVs check when the app comes to the front (at most hourly), or Settings › About › Version."
echo "APK also at ${TMPDIR:-/tmp}/$FILE (for adb install -r)."
