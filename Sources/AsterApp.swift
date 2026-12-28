import SwiftUI
import UniformTypeIdentifiers

@main
struct AsterApp: App {
    var body: some Scene { WindowGroup { ConnectionView() } }
}

struct ConnectionView: View {
    @State private var address = ""
    @State private var token = ""
    @State private var passphrase = ""
    @State private var host: RemoteHost?
    @State private var ca: Data?
    @State private var device: Data?
    @State private var importing = false
    @State private var choosingRoot = false
    @State private var error = ""

    var body: some View {
        NavigationStack {
            if let host {
                SessionsView(host: host).toolbar {
                    Button("Disconnect") { self.host = nil }
                }
            } else {
                Form {
                    Section("Server") {
                        TextField("HTTPS origin", text: $address).keyboardType(.URL)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                        SecureField("Server token", text: $token)
                    }
                    Section("Relay identity") {
                        Button(ca == nil ? "Choose server CA (DER)" : "Change server CA") {
                            choosingRoot = true
                            importing = true
                        }
                        Button(device == nil ? "Choose identity (PKCS#12)" : "Change identity") {
                            choosingRoot = false
                            importing = true
                        }
                        SecureField("Identity passphrase", text: $passphrase)
                    }
                    Button("Connect") {
                        Task {
                            do {
                                let client = try RemoteHost(address: address, token: token, ca: ca,
                                                            device: device, passphrase: passphrase)
                                let _: HostStatus = try await client.call("status")
                                host = client
                                passphrase = ""
                                token = ""
                                device = nil
                                ca = nil
                                error = ""
                            } catch { self.error = error.localizedDescription }
                        }
                    }
                    if !error.isEmpty { Text(error).foregroundStyle(.red) }
                }.navigationTitle("Aster").fileImporter(isPresented: $importing, allowedContentTypes: [.data]) { result in
                    do {
                        let file = try result.get()
                        guard file.startAccessingSecurityScopedResource() else { throw URLError(.noPermissionsToReadFile) }
                        defer { file.stopAccessingSecurityScopedResource() }
                        let data = try Data(contentsOf: file)
                        if choosingRoot { ca = data } else { device = data }
                    } catch { self.error = error.localizedDescription }
                }
            }
        }
    }
}

struct SessionsView: View {
    let host: RemoteHost
    @State private var sessions = [Session]()
    @State private var agents = [String]()
    @State private var agent = ""
    @State private var title = ""
    @State private var error = ""
    @State private var filter = ""

    func reload() async {
        do {
            let status: HostStatus = try await host.call("status")
            agents = status.agents
            if !agents.contains(agent) { agent = agents.first ?? "" }
            sessions = try await host.call("sessions")
            error = ""
        } catch { self.error = error.localizedDescription }
    }

    var body: some View {
        List {
            Section {
                Picker("Agent", selection: $agent) {
                    ForEach(agents, id: \.self) { Text($0) }
                }
                TextField("Session title", text: $title)
                Button("New session") {
                    Task {
                        do {
                            let session: Session = try await host.call("create", ["title": title, "agent": agent])
                            title = ""
                            sessions.insert(session, at: 0)
                        } catch { self.error = error.localizedDescription }
                    }
                }.disabled(title.isEmpty || agent.isEmpty)
            }
            if !error.isEmpty { Text(error).foregroundStyle(.red) }
            ForEach(sessions.filter { !$0.archived && (filter.isEmpty || $0.title.localizedCaseInsensitiveContains(filter)) }) { session in
                NavigationLink(session.title) { ThreadView(host: host, session: session) }
            }
        }.navigationTitle("Sessions").searchable(text: $filter).refreshable { await reload() }.task { await reload() }
    }
}

struct ThreadView: View {
    let host: RemoteHost
    let session: Session
    @Environment(\.scenePhase) private var phase
    @State private var turns = [Turn]()
    @State private var draft = ""
    @State private var error = ""
    @State private var request = UUID()
    @State private var cursor: Int64 = 0

    func action(_ method: String, _ values: [String: Any]) {
        Task {
            do {
                _ = try await host.send(method, values)
                if method == "submit", draft == values["prompt"] as? String { draft = "" }
                self.error = ""
            } catch { self.error = error.localizedDescription }
        }
    }

    var body: some View {
        List {
            ForEach(turns) { item in
                VStack(alignment: .leading, spacing: 8) {
                    Text(item.prompt).bold()
                    Text(item.state).font(.caption)
                    Text(item.output).textSelection(.enabled)
                    if let message = item.error { Text(message).foregroundStyle(.red) }
                    if ["queued", "running"].contains(item.state) {
                        Button("Stop") { action("cancel", ["id": item.id]) }
                    }
                    if let id = item.approval, let detail = item.approval_details {
                        Text(detail).textSelection(.enabled)
                        HStack {
                            Button("Deny") { action("decide", ["id": id, "allow": false]) }
                            Button("Allow once") { action("decide", ["id": id, "allow": true]) }
                        }
                    }
                }.buttonStyle(.bordered)
            }
        }.navigationTitle(session.title).safeAreaInset(edge: .bottom) {
            VStack {
                if !error.isEmpty { Text(error).foregroundStyle(.red) }
                HStack {
                    TextField("Message", text: $draft, axis: .vertical).textFieldStyle(.roundedBorder)
                        .onChange(of: draft) { request = UUID() }
                    Button("Send") {
                        action("submit", ["id": request.uuidString.lowercased(), "session": session.id, "prompt": draft])
                    }.disabled(draft.isEmpty)
                }
            }.padding().background(.regularMaterial)
        }.task(id: phase) {
            guard phase == .active else { return }
            while !Task.isCancelled {
                do {
                    turns = try await host.call("history", ["session": session.id])
                    let events: [Event] = try await host.call("events", ["session": session.id, "after": cursor, "wait_ms": 20000])
                    if let last = events.last { cursor = last.seq }
                } catch {
                    if Task.isCancelled { return }
                    self.error = error.localizedDescription
                    try? await Task.sleep(for: .seconds(3))
                }
            }
        }
    }
}
