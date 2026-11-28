import SwiftUI
import IMDKit

struct SettingsView: View {
    @EnvironmentObject var model: AppModel
    @State private var adding = false

    var body: some View {
        NavigationStack {
            List {
                Section("Playlists") {
                    ForEach(model.providers) { p in
                        HStack {
                            Button { model.select(p) } label: {
                                HStack {
                                    VStack(alignment: .leading) {
                                        Text(p.name)
                                        Text(detail(p)).font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    if model.syncing.contains(p.id) { ProgressView() }
                                    else if p.id == model.current?.id { Image(systemName: "checkmark") }
                                }
                            }
                            .contextMenu {
                                Button("Update now") { Task { await model.sync(p) } }
                                Button("Remove", role: .destructive) { model.remove(p) }
                            }
                        }
                    }
                    Button("Add a playlist") { adding = true }
                }
                if let e = model.lastError { Section("Last error") { Text(e).foregroundStyle(.red) } }
                Section("About") {
                    Text("House TV \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "") for Apple TV — a fork of IMD TV (GPL-3.0)")
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Settings")
            .sheet(isPresented: $adding) { ProviderForm { p, s in adding = false; Task { await model.add(p, s) } } }
        }
    }

    func detail(_ p: Provider) -> String {
        var s = p.type == .xtream ? "Xtream · \(p.server)" : "M3U link"
        if let info = try? model.store?.lastSync(provider: p.id) {
            s += " · \(info.channels) channels · updated \(info.at.formatted(.relative(presentation: .named)))"
        }
        return s + " · hold Select for options"
    }
}

/// Add an Xtream login or an M3U link (on-TV keyboard). The phone form comes in phase 5.
struct ProviderForm: View {
    let onSave: (Provider, ProviderSecret) -> Void
    @State private var type = Provider.SourceType.xtream
    @State private var name = ""
    @State private var server = ""
    @State private var username = ""
    @State private var password = ""
    @State private var link = ""
    @State private var hls = true
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Picker("Type", selection: $type) {
                    Text("Xtream login").tag(Provider.SourceType.xtream)
                    Text("M3U link").tag(Provider.SourceType.m3u)
                }
                TextField("Name", text: $name)
                if type == .xtream {
                    TextField("Server (http://host:port)", text: $server).textContentType(.URL)
                    TextField("Username", text: $username).textContentType(.username)
                    SecureField("Password", text: $password)
                    Toggle("Live as HLS (m3u8)", isOn: $hls)
                } else {
                    TextField("Playlist link", text: $link).textContentType(.URL)
                }
                Button("Save") {
                    let n = name.isEmpty ? (type == .xtream ? (URL(string: server)?.host ?? "Playlist") : "Playlist") : name
                    if type == .xtream {
                        onSave(Provider(name: n, type: .xtream, server: server, format: hls ? .hls : .ts),
                               ProviderSecret(login: Login(username: username, password: password)))
                    } else {
                        onSave(Provider(name: n, type: .m3u), ProviderSecret(url: link))
                    }
                }
                .disabled(type == .xtream ? (server.isEmpty || username.isEmpty) : link.isEmpty)
                Button("Cancel", role: .cancel) { dismiss() }
            }
            .navigationTitle("Add a playlist")
        }
    }
}
