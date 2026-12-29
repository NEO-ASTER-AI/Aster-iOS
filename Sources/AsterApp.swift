import SwiftUI
import UniformTypeIdentifiers

@main
struct AsterApp: App {
    var body: some Scene {
        WindowGroup { ConnectionView().tint(Color(red: 0.20, green: 0.39, blue: 0.89)) }
    }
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
    @State private var link = ""
    @State private var name = ""
    @State private var pairing = false
    @State private var certificates = false
    @State private var invitation: Pairing?
    @State private var confirm = false
    @State private var fingerprint = ""
    @State private var saved = [String]()

    private func login(_ origin: String, savedKey: Bool) {
        Task {
            do {
                let bearer = savedKey ? try Devices.read(origin) : token
                let client = try RemoteHost(address: origin, token: bearer, ca: savedKey ? nil : ca,
                                            device: savedKey ? nil : device, passphrase: savedKey ? "" : passphrase)
                let _: HostStatus = try await client.call("status")
                host = client
                passphrase = ""
                token = ""
                device = nil
                ca = nil
                error = ""
                link = ""
                fingerprint = ""
            } catch { self.error = error.localizedDescription }
        }
    }
    private func pair() {
        guard let invite = invitation else { return }
        Task {
            do {
                let client = try RemoteHost(address: invite.origin, token: "", ca: nil, device: nil, passphrase: "")
                let key = try await client.enroll(invite, name: name)
                try Devices.save(invite.origin, token: key.token)
                saved = Devices.list()
                pairing = false
                fingerprint = key.fingerprint
                invitation = nil
                link = ""
                error = ""
            } catch { self.error = error.localizedDescription }
        }
    }
    var body: some View {
        NavigationStack {
            if let host {
                SessionsView(host: host).toolbar {
                    Button("断开") { self.host = nil }
                }
            } else {
                Form {
                    Section {
                        VStack(alignment: .leading, spacing: 22) {
                            HStack(spacing: 16) {
                                Image("AsterMark").renderingMode(.original).resizable().frame(width: 56, height: 56)
                                    .accessibilityHidden(true)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text("Aster").font(.title.bold())
                                    Text("连接远程工作区").font(.subheadline).foregroundStyle(.secondary)
                                }
                            }
                            Picker("连接方式", selection: $pairing) {
                                Text("令牌登录").tag(false)
                                Text("邀请配对").tag(true)
                            }
                            .pickerStyle(.segmented)
                            .onChange(of: pairing) { _, _ in
                                link = ""
                                token = ""
                                error = ""
                            }
                        }
                        .listRowInsets(EdgeInsets(top: 4, leading: 8, bottom: 6, trailing: 8))
                    }.listRowBackground(Color.clear)
                    if !error.isEmpty { Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.red) }
                    if !fingerprint.isEmpty {
                        Section("请在桌面核对指纹并授权") {
                            Text(fingerprint).font(.system(.footnote, design: .monospaced)).textSelection(.enabled)
                        }
                    }
                    if !saved.isEmpty && !pairing {
                        Section("已配对主机") {
                            ForEach(saved, id: \.self) { origin in
                                Button { login(origin, savedKey: true) } label: { Label(origin, systemImage: "server.rack") }
                                    .swipeActions {
                                        Button("移除本地凭据", role: .destructive) {
                                            Devices.remove(origin)
                                            saved = Devices.list()
                                        }
                                    }
                            }
                        }
                    }
                    Section {
                        Label {
                            TextField(pairing ? "备用 HTTPS 地址（可选）" : "HTTPS 服务器或中继地址", text: $address)
                                .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                        } icon: { Image(systemName: "server.rack").foregroundStyle(.tint) }
                        if pairing {
                            SecureField("粘贴 aster://pair 邀请", text: $link)
                            TextField("设备名称", text: $name)
                            Button("申请配对") {
                                do {
                                    invitation = try Pairing(link: link, fallback: address)
                                    confirm = true
                                } catch { self.error = "请检查邀请链接" }
                            }.disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || link.isEmpty)
                        } else {
                            Label {
                                SecureField("访问令牌", text: $token)
                            } icon: { Image(systemName: "key").foregroundStyle(.tint) }
                            Button { login(address, savedKey: false) } label: {
                                Text("连接工作区").frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.borderedProminent).controlSize(.large)
                            .disabled(address.isEmpty || token.isEmpty)
                        }
                    } footer: {
                        Text(pairing ? "先在桌面生成邀请。只有邀请中缺少主机时才需要填写备用地址。" : "没有访问令牌？可以使用桌面生成的邀请配对。")
                    }
                    if !pairing {
                        Section {
                            DisclosureGroup(isExpanded: $certificates) {
                                Button(ca == nil ? "选择服务器 CA（DER）" : "更换服务器 CA") {
                                    choosingRoot = true
                                    importing = true
                                }
                                Button(device == nil ? "选择设备证书（PKCS#12）" : "更换设备证书") {
                                    choosingRoot = false
                                    importing = true
                                }
                                SecureField("证书密码", text: $passphrase)
                                if ca != nil || device != nil {
                                    Button("清除当前证书", role: .destructive) {
                                        ca = nil
                                        device = nil
                                        passphrase = ""
                                    }
                                }
                            } label: { Label("证书中继", systemImage: "lock.shield") }
                        }
                    }
                }.navigationBarTitleDisplayMode(.inline).task { saved = Devices.list() }
                .onChange(of: address) { _, _ in
                    token = ""
                    ca = nil
                    device = nil
                    passphrase = ""
                    error = ""
                }
                .alert("确认配对主机", isPresented: $confirm) {
                    Button("取消", role: .cancel) {}
                    Button("提交") { pair() }
                } message: { Text(invitation?.origin ?? "") }
                .fileImporter(isPresented: $importing, allowedContentTypes: [.data]) { result in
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
    @State private var role = "viewer"

    func reload() async {
        do {
            let status: HostStatus = try await host.call("status")
            role = status.role
            agents = status.agents
            if !agents.contains(agent) { agent = agents.first ?? "" }
            sessions = try await host.call("sessions")
            error = ""
        } catch { self.error = error.localizedDescription }
    }
    func change(_ method: String, _ params: [String: Any]) {
        Task {
            do {
                _ = try await host.send(method, params)
                if method == "create" { title = "" }
                await reload()
            } catch { self.error = error.localizedDescription }
        }
    }
    var body: some View {
        List {
            if role != "viewer" {
                Section("创建会话") {
                    Picker("Agent", selection: $agent) {
                        ForEach(agents, id: \.self) { Text($0) }
                    }
                    TextField("会话标题", text: $title)
                    Button("新建会话") { change("create", ["title": title, "agent": agent]) }
                        .disabled(title.isEmpty || agent.isEmpty)
                }
            }
            if !error.isEmpty { Text(error).foregroundStyle(.red) }
            Section("会话与归档") {
                ForEach(sessions.filter { filter.isEmpty || $0.title.localizedCaseInsensitiveContains(filter) }) { session in
                    if session.archived {
                        if role != "viewer" {
                            Button("恢复  ·  " + session.title) { change("archive", ["session":session.id,"archived":false]) }
                        }
                    } else {
                        NavigationLink {
                            ThreadView(host: host, session: session, role: role)
                        } label: {
                            VStack(alignment: .leading) {
                                Text(session.title).font(.headline)
                                Text(session.agent).font(.caption).foregroundStyle(.secondary)
                            }
                        }.swipeActions {
                            if role != "viewer" {
                                Button("归档") { change("archive", ["session": session.id,"archived":true]) }
                                Button("分支") { change("fork", ["session":session.id,"title":session.title + " · 分支"]) }
                            }
                        }
                    }
                }
            }
        }.navigationTitle("会话").searchable(text: $filter).refreshable { await reload() }.task { await reload() }
    }
}

struct ThreadView: View {
    let host: RemoteHost
    let session: Session
    let role: String
    @Environment(\.scenePhase) private var phase
    @State private var turns = [Turn]()
    @State private var approvals = [Approval]()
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
    func review(_ id: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("待审批", systemImage: "checkmark.shield").foregroundStyle(.orange)
            Text(detail).font(.system(.footnote, design: .monospaced)).textSelection(.enabled)
            HStack {
                Button("拒绝") { action("decide", ["id": id, "allow": false]) }
                Button("批准一次") { action("decide", ["id": id, "allow": true]) }.buttonStyle(.borderedProminent)
            }
        }.buttonStyle(.bordered)
    }
    var body: some View {
        List {
            ForEach(approvals) { item in
                if item.state == "pending" && !item.details.isEmpty { review(item.id, item.details) }
            }
            ForEach(turns) { item in
                VStack(alignment: .leading, spacing: 8) {
                    Text(item.prompt).bold()
                    Text(item.state).font(.caption).foregroundStyle(.secondary)
                    Text(item.output).textSelection(.enabled)
                    if let message = item.error { Text(message).foregroundStyle(.red) }
                    if role != "viewer" && ["queued", "running"].contains(item.state) {
                        Button("停止") { action("cancel", ["id": item.id]) }
                    }
                    if let id = item.approval, let detail = item.approval_details { review(id,detail) }
                }.buttonStyle(.bordered)
            }
        }.navigationTitle(session.title).toolbar {
            NavigationLink { Workspace(host: host, session: session.id, role: role) }
                label: { Label("工作区", systemImage:"folder") }
        }.safeAreaInset(edge: .bottom) {
            VStack {
                if !error.isEmpty { Text(error).foregroundStyle(.red) }
                if role != "viewer" {
                    HStack {
                        TextField("输入任务", text: $draft, axis: .vertical).textFieldStyle(.roundedBorder)
                            .onChange(of: draft) { request = UUID() }
                        Button("发送") {
                            action("submit", ["id": request.uuidString.lowercased(), "session": session.id, "prompt": draft])
                        }.disabled(draft.isEmpty).buttonStyle(.borderedProminent)
                    }
                }
            }.padding().background(.regularMaterial)
        }.task(id: phase) {
            guard phase == .active else { return }
            while !Task.isCancelled {
                do {
                    turns = try await host.call("history", ["session": session.id])
                    approvals = try await host.call("approvals", ["session":session.id])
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
