import HouseChannelKit
import SwiftUI
import UIKit

// House dialogs as the app's D-pad menus (the HC app used UIAlertControllers, which need the focus engine; the app
// has one key surface). Same choices as the Android fork's HouseScreen dialogs and the HC ticker settings screen.

extension HouseHost {
    /// First visit: which room is this TV in? Back leaves House (the room stays unnamed and offline).
    func askRoomName() {
        let presets = ["Living Room", "Kitchen", "Basement", "Bedroom"]
        var items = presets.map { name in MenuSpec.Item(label: name) { [weak self] in self?.named(name) } }
        items.append(.init(label: "Custom…", more: true) { [weak self] in
            Task { @MainActor in
                guard let t = await Remote.shared.editText("", title: "Room name") else { return }
                let v = t.trimmingCharacters(in: .whitespaces)
                self?.named(v.isEmpty ? "Apple TV" : String(v.prefix(40)))
            }
        })
        Menus.shared.show(MenuSpec(title: "Which room is this TV in?", items: items, onDismiss: { [weak self] in self?.leave() }))
    }

    private func named(_ name: String) {
        room.prefs.roomName = name
        Menus.shared.close()
        room.active = true
    }

    // MARK: House settings (▼ with the info panel open)

    func showSettings() { Menus.shared.show(settingsSpec()) }

    private func settingsSpec() -> MenuSpec {
        let p = room.prefs
        return MenuSpec(title: "House settings", items: [
            .init(label: "Room name: \(p.roomName ?? "?")", more: true) { [weak self] in
                Task { @MainActor in
                    guard let self, let t = await Remote.shared.editText(p.roomName ?? "", title: "Room name") else { return }
                    self.room.rename(String(t.trimmingCharacters(in: .whitespaces).prefix(40)))
                    self.refresh(self.settingsSpec())
                }
            },
            .init(label: "Server: \(p.serverOverride ?? "automatic")", more: true) { [weak self] in
                Task { @MainActor in
                    guard let self, let t = await Remote.shared.editText(p.serverOverride ?? "",
                        title: "Server, e.g. http://10.0.0.129:8000 (blank = \(HousePrefs.defaultServer))", keyboard: .URL) else { return }
                    self.room.changeServer(t)
                    self.refresh(self.settingsSpec())
                }
            },
            .init(label: "Open House when the app starts: \(p.openOnStart ? "On" : "Off")") { [weak self] in
                p.openOnStart.toggle()
                self?.refresh(self?.settingsSpec())
            },
            .init(label: "Sports ticker", more: true) { [weak self] in
                guard let self else { return }
                Menus.shared.push(self.tickerSpec())
            },
            .init(label: "Done") { Menus.shared.close() },
        ])
    }

    /// Redraws the top menu in place, keeping the cursor.
    private func refresh(_ spec: MenuSpec?) {
        guard var spec, let last = Menus.shared.stack.indices.last else { return }
        spec.focus = min(Menus.shared.stack[last].focus, spec.items.count - 1)
        Menus.shared.stack[last] = spec
    }

    // MARK: sports ticker (HC TickerSettingsController)

    /// Holiday theme choices, in the order a click cycles through them.
    private static let themes: [(Int, String)] = [(-1, "Auto"), (TickerPrefs.thanksgiving, "Thanksgiving"),
                                                  (TickerPrefs.christmas, "Christmas"), (TickerPrefs.neutral, "Neutral")]

    private func tickerSpec() -> MenuSpec {
        let t = room.tickerPrefs
        func onOff(_ v: Bool) -> String { v ? "On" : "Off" }
        func change(_ f: @escaping () -> Void) -> () -> Void {
            { [weak self] in
                guard let self else { return }
                f()
                self.room.tickerChanged()
                self.refresh(self.tickerSpec())
            }
        }
        return MenuSpec(title: "Sports ticker", items: [
            .init(label: "Show scores and lines: \(onOff(t.enabled))", action: change { t.enabled.toggle() }),
            .init(label: "Leagues", more: true) { [weak self] in
                guard let self else { return }
                Menus.shared.push(self.leaguesSpec())
            },
            .init(label: "Favorite teams: \(t.favsRaw.isEmpty ? "None" : t.favsRaw)", more: true) { [weak self] in
                Task { @MainActor in
                    guard let self, let v = await Remote.shared.editText(t.favsRaw, title: "Favorite teams, e.g. KC, DAL, LAL") else { return }
                    t.favsRaw = v.trimmingCharacters(in: .whitespaces).uppercased()
                    self.room.tickerChanged()
                    self.refresh(self.tickerSpec())
                }
            },
            .init(label: "Only show favorite teams: \(onOff(t.favOnly))", action: change { t.favOnly.toggle() }),
            .init(label: "Hide finished games: \(onOff(t.hideFinal))", action: change { t.hideFinal.toggle() }),
            .init(label: "Betting lines row: \(onOff(t.lines))", action: change { t.lines.toggle() }),
            .init(label: "Look: \(["Vegas LED", "Vegas lines only", "Classic"][max(0, min(2, t.style))])",
                  action: change { t.style = (t.style + 1) % 3 }),
            .init(label: "Size: \(["Small", "Medium", "Large"][max(0, min(2, t.size))])", action: change { t.size = (t.size + 1) % 3 }),
            .init(label: "Speed: \(["Slow", "Medium", "Fast"][max(0, min(2, t.speed))])", action: change { t.speed = (t.speed + 1) % 3 }),
            .init(label: "Holiday theme: \(Self.themes.first { $0.0 == t.themeSetting }?.1 ?? "Auto")", action: change {
                let i = Self.themes.firstIndex { $0.0 == t.themeSetting } ?? 0
                t.themeSetting = Self.themes[(i + 1) % Self.themes.count].0
            }),
        ])
    }

    private func leaguesSpec() -> MenuSpec {
        let t = room.tickerPrefs
        return MenuSpec(title: "Leagues", items: League.all.map { l in
            .init(label: (t.leagues.contains(l.key) ? "✓  " : "     ") + l.label) { [weak self] in
                guard let self else { return }
                var s = t.leagues
                if s.contains(l.key) { s.remove(l.key) } else { s.insert(l.key) }
                t.leagues = s
                self.room.tickerChanged()
                self.refresh(self.leaguesSpec())
            }
        })
    }
}

/// Watch on the whole house: the relay ingests `url` (a channel from this app's own playlists, login filled in) for
/// every room. Uses the saved server, else the default name, then the direct fallback. nil = ok, else why not.
@MainActor
func sendToHouse(name: String, url: String) async -> String? {
    guard let c = await RelayClient.resolve() else { return "can't reach the relay (House settings › server)" }
    do {
        try await c.switchHouseTo(name: name, url: url)
        return nil
    } catch {
        houseLog.error("send to house failed: \(String(describing: error), privacy: .public)")
        return "\(error)"
    }
}
