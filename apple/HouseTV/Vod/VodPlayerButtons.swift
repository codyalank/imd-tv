import SwiftUI
import IMDKit

/// Skip intro and Next episode over the movie player, bottom right (#71, ui/PlayerScreen.kt). Next episode counts down
/// with a lighter shade sweeping across when it will start by itself; with Auto-play off there's nothing to count down to.
/// Keys: `VodModel.playerKey`.
struct VodPlayerButtons: View {
    @ObservedObject var vm = VodModel.shared
    @ObservedObject var player = MediaPlayer.shared

    var body: some View {
        let offer = vm.playerOffer(url: player.playingUrl, positionMs: player.positionMs, durationMs: player.durationMs, failed: player.error != nil)
        ZStack {
            switch offer {
            case .skipIntro?: chip(S.s("vod_skip_intro"), countdown: false, shade: 0)
            case .next(let countdown, let shade)?: chip(S.s("vod_next_episode"), countdown: countdown, shade: shade)
            case nil: EmptyView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
        .padding(.trailing, 48.dp).padding(.bottom, 110.dp)
    }

    private func chip(_ text: String, countdown: Bool, shade: Double) -> some View {
        Text(text).font(.inter(15)).foregroundStyle(.black)
            .padding(.horizontal, 18.dp).padding(.vertical, 9.dp)
            .background(GeometryReader { g in
                ZStack(alignment: .leading) {
                    Rectangle().fill(countdown ? Color(argb: 0xFFA6ACB8) : .white)
                    // The position moves every half second: the sweep is eased over that step.
                    if countdown { Rectangle().fill(Color.white).frame(width: g.size.width * shade).animation(.linear(duration: 0.5), value: shade) }
                }
            })
            .clipShape(RoundedRectangle(cornerRadius: 8.dp, style: .continuous))
    }
}
