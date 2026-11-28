# House TV — Apple TV

Native tvOS port of House TV (this repo's Android app). Design and phases:
CodyLab `docs/superpowers/specs/2026-11-28-house-tv-tvos-design.md`.

```
apple/
  IMDKit/           Swift package, no UI: models, Xtream + M3U sources, stream links (login placeholders,
                    Kodi |headers), XMLTV parser, SQLite catalogue store. Ports of app/…/data.
  HouseChannelKit/  verbatim copy of housechannel apple/HouseChannelKit (feat/movies) — keep identical
  HouseTV/          the tvOS app (SwiftUI)
  project.yml       XcodeGen spec → HouseTV.xcodeproj (generated, not committed)
  scripts/install-tv.sh
```

## Build, test, install

Build from a local copy, not the SMB checkout:

```sh
L=$TMPDIR/housetv-apple; rsync -a --delete --exclude .build --exclude '*.xcodeproj' apple/ $L/
(cd $L/IMDKit && swift test --scratch-path $TMPDIR/imdkit-build)
(cd $L/HouseChannelKit && swift test --scratch-path $TMPDIR/hckit-housetv)
cd $L && xcodegen generate && xcodebuild -project HouseTV.xcodeproj -scheme HouseTV -sdk appletvsimulator build CODE_SIGNING_ALLOWED=NO
sh apple/scripts/install-tv.sh     # paired Apple TV; HTV_ATV=<name|id> to pick one
```

Developer provisioning (no typing on the TV): launch with `-provision <base64 JSON>`,
`{"name","type":"xtream"|"m3u","server","username","password","url","format":"hls"|"ts"}`.

## tvOS differences

- No guaranteed local storage: the catalogue DB lives in Caches (purgeable, a resync rebuilds it);
  playlists in UserDefaults, logins in the Keychain. Saved links keep `~iptvu~`/`~iptvp~`.
- Player is AVPlayer for now: Xtream live defaults to HLS (m3u8). Raw TS / MKV / DTS need the
  mpv engine (phase 2).
- No start on boot, no self-update, no recordings.
