import SwiftUI
import IMDKit

/// Live pause and rewind (#79) on live full screen: the badge (PlayerScreen.kt's ShiftBadge) and the info overlay's
/// Rewind / Pause / Fast-forward / LIVE buttons (LiveOverlay.kt). The Siri Remote has no rewind or fast-forward keys, so
/// those are the overlay's buttons (OK held = 2x until let go, pressed = 2x, 3x, 4x); Play/Pause pauses.
struct ShiftBadge: View {
    @ObservedObject var player = MediaPlayer.shared
    /// Behind live, the badge shows for 5 s after a key or the overlay closing, then hides; paused and scanning keep it (45151b5).
    let lastKey: Date
    @State private var recent = true

    var body: some View {
        Group {
            if let s = player.shift, LivePause.badgeShown(paused: s.paused, behindMs: s.behindMs, scanning: player.scan != 0, recent: recent) {
                Text((LivePause.scanLabel(player.scan).map { $0 + "  " } ?? (s.paused ? S.s("live_paused") + "  " : "")) + LivePause.label(s.behindMs))
                    .font(.inter(14)).foregroundStyle(.white)
                    .padding(.horizontal, 14.dp).padding(.vertical, 4.dp)
                    .background(Capsule().fill(Color(argb: 0x99000000)))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(.top, 27.dp).padding(.leading, 48.dp)
        .task(id: lastKey) {
            recent = true
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            if !Task.isCancelled { recent = false }
        }
    }
}

/// Rewind / fast-forward keys: held = 2x until let go; a press (acted on when let go) = 2x, 3x, 4x. Repeats come while
/// held, so the first press can't tell yet (ScanHold in PlayerScreen.kt).
@MainActor
final class ScanHold {
    private var holding = false
    func key(_ e: KeyEvent, dir: Int) {
        let player = MediaPlayer.shared
        if e.isDown {
            if e.repeatCount > 0 && !holding { holding = true; player.setScan(2 * dir) }
        } else if holding { holding = false; player.setScan(0) } else { player.shiftScan(dir) }
    }
}

/// The overlay's live pause buttons, after the settings cog: Rewind, Pause/Play, Fast-forward, LIVE.
struct ShiftButtons: View {
    static let count = 4
    @ObservedObject var player = MediaPlayer.shared
    @Environment(\.theme) private var theme
    /// Which of the four has the focus; nil = none.
    let focus: Int?

    var body: some View {
        let paused = player.shift?.paused ?? player.paused
        let behind = player.shift?.behindMs ?? 0
        let speed = player.scan
        scanCard(0, "backward.fill", S.s("live_shift_back"), speed < 0 ? -speed : nil)
        card(1, width: 56) { f in icon(paused ? "play.fill" : "pause.fill", S.s(paused ? "live_shift_play" : "live_shift_pause"), f, size: 26) }
        scanCard(2, "forward.fill", S.s("live_shift_forward"), speed > 0 ? speed : nil)
        card(3, width: 84) { f in
            let isLive = !paused && behind < LivePause.shiftLiveMs
            VStack(spacing: 2.dp) {
                Text(S.s("live_badge_live").trimmingCharacters(in: .whitespaces)).font(.inter(13, .semibold))
                    .foregroundStyle(isLive ? Color(argb: 0xFFFF3B3B) : f ? theme.colors.onFocus.color : .white)
                if !isLive { Text(LivePause.label(behind)).font(.inter(11)).foregroundStyle(f ? theme.colors.onFocus.color : .white) }
            }
        }
    }

    /// OK on button `i`. Rewind and fast-forward take the key's down and up (held / pressed); the others act on the up.
    @MainActor static func press(_ i: Int, _ e: KeyEvent, hold: ScanHold) {
        let player = MediaPlayer.shared
        switch i {
        case 0: hold.key(e, dir: -1)
        case 2: hold.key(e, dir: 1)
        case 1: if !e.isDown && e.repeatCount == 0 { player.shiftPause(!(player.shift?.paused ?? player.paused)) }
        default: if !e.isDown && e.repeatCount == 0 { player.shiftToLive() }
        }
    }

    private func scanCard(_ i: Int, _ symbol: String, _ label: String, _ speed: Int?) -> some View {
        card(i, width: 56) { f in
            VStack(spacing: 1.dp) {
                icon(symbol, label, f, size: speed == nil ? 26 : 20)
                if let speed { Text("\(speed)x").font(.inter(11, .semibold)).foregroundStyle(f ? theme.colors.onFocus.color : .white) }
            }
        }
    }

    private func icon(_ symbol: String, _ label: String, _ f: Bool, size: Double) -> some View {
        Image(systemName: symbol).resizable().scaledToFit().frame(width: (size * 0.8).dp, height: (size * 0.8).dp)
            .foregroundStyle(f ? theme.colors.onFocus.color : .white).accessibilityLabel(label)
    }

    private func card<C: View>(_ i: Int, width: Double, @ViewBuilder content: (Bool) -> C) -> some View {
        let f = focus == i
        return content(f).frame(width: width.dp, height: 78.dp)
            .background(RoundedRectangle(cornerRadius: 6.dp, style: .continuous).fill(f ? theme.colors.focus.color : Color(argb: 0x33FFFFFF)))
            .appleFocus(f, radius: 6, lift: .tile)
    }
}
