import SwiftUI
import IMDKit

/// Live: categories on the left, the chosen category's channels on the right; select plays full screen.
struct LiveView: View {
    @EnvironmentObject var model: AppModel
    @State private var categories: [IMDKit.Category] = []
    @State private var category: String?
    @State private var channels: [Channel] = []
    @State private var playing: Channel?

    var body: some View {
        Group {
            if let p = model.current {
                HStack(alignment: .top, spacing: 40) {
                    List {
                        Button { pick(nil) } label: { row("All channels", selected: category == nil) }
                        ForEach(categories, id: \.remoteId) { c in
                            Button { pick(c.remoteId) } label: { row(c.name, selected: category == c.remoteId) }
                        }
                    }
                    .frame(width: 520)
                    List(channels, id: \.remoteId) { c in
                        Button { playing = c } label: { ChannelRow(channel: c) }
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if model.syncing.contains(p.id) { ProgressView("Updating \(p.name)…").padding() }
                }
            } else {
                VStack(spacing: 24) {
                    Text("No playlist yet").font(.title2)
                    Text("Add one in Settings.").foregroundStyle(.secondary)
                }
            }
        }
        .task(id: "\(model.revision)|\(model.current?.id ?? "")") { reload() }
        .fullScreenCover(item: $playing) { c in
            if let p = model.current {
                PlayerView(request: streamRequest(c.streamUrl, userAgent: p.userAgent, login: model.login(for: p)), title: c.name)
                    .ignoresSafeArea()
            }
        }
    }

    func row(_ text: String, selected: Bool) -> some View {
        HStack { Text(text).lineLimit(1); Spacer(); if selected { Image(systemName: "checkmark") } }
    }

    func pick(_ id: String?) { category = id; loadChannels() }

    func reload() {
        guard let p = model.current, let store = model.store else { categories = []; channels = []; return }
        categories = (try? store.liveCategories(provider: p.id)) ?? []
        if let c = category, !categories.contains(where: { $0.remoteId == c }) { category = nil }
        loadChannels()
    }

    func loadChannels() {
        guard let p = model.current, let store = model.store else { return }
        do { channels = try store.channels(provider: p.id, category: category) }
        catch { NSLog("HouseTV: channels: %@", "\(error)"); channels = [] }
    }
}

struct ChannelRow: View {
    let channel: Channel
    var body: some View {
        HStack(spacing: 24) {
            AsyncImage(url: channel.logo.flatMap(URL.init(string:))) { img in
                img.resizable().scaledToFit()
            } placeholder: { Color.clear }
            .frame(width: 96, height: 54)
            if let n = channel.number { Text("\(n)").monospacedDigit().foregroundStyle(.secondary).frame(width: 80, alignment: .trailing) }
            Text(channel.name).lineLimit(1)
        }
    }
}
