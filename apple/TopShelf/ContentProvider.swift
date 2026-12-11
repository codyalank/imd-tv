import TVServices
import IMDKit

/// The Top Shelf (#67, Android TV's home screen cards): the last channel and the movies and series of Continue watching,
/// from the snapshot the app leaves in the App Group (TopShelfWriter). Each card opens the app by its housetv:// link.
final class ContentProvider: TVTopShelfContentProvider {
    override func loadTopShelfContent() async -> TVTopShelfContent? {
        guard let data = UserDefaults(suiteName: TOP_SHELF_GROUP)?.data(forKey: TOP_SHELF_KEY),
              let snap = try? JSONDecoder().decode(TopShelfSnapshot.self, from: data), !snap.isEmpty else { return nil }
        var sections: [TVTopShelfItemCollection<TVTopShelfSectionedItem>] = []
        if !snap.live.isEmpty { sections.append(section(snap.liveTitle, snap.live)) }
        if !snap.vod.isEmpty { sections.append(section(snap.vodTitle, snap.vod)) }
        return TVTopShelfSectionedContent(sections: sections)
    }

    private func section(_ title: String, _ cards: [TopShelfCard]) -> TVTopShelfItemCollection<TVTopShelfSectionedItem> {
        let items = cards.enumerated().map { i, c -> TVTopShelfSectionedItem in
            let item = TVTopShelfSectionedItem(identifier: "\(i)-\(c.link)")
            item.title = c.title
            item.imageShape = c.square ? .square : .poster
            if let s = c.image, let u = URL(string: s) { item.setImageURL(u, for: [.screenScale1x, .screenScale2x]) }
            if c.durationMs > 0 { item.playbackProgress = min(max(Double(c.positionMs) / Double(c.durationMs), 0), 1) }
            if let u = URL(string: c.link) {
                item.displayAction = TVTopShelfAction(url: u)
                item.playAction = TVTopShelfAction(url: u)
            }
            return item
        }
        let col = TVTopShelfItemCollection(items: items)
        col.title = title
        return col
    }
}
