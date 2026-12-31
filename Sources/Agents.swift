import SwiftUI

struct AgentRuntime: Decodable {
    let revision: Int64
    let enabled: Bool
    let concurrency: Int?
    let workers, sessions, queued, cancelling, approvals: Int
    let active: [String]
    var capacity: Int { max(1, min(workers, concurrency ?? workers)) }
    var state: String {
        if cancelling > 0 { return "cancelling" }
        if !enabled { return active.isEmpty ? "paused_run" : "等待收尾" }
        if approvals > 0 { return "pending" }
        if !active.isEmpty { return "running" }
        return queued > 0 ? "queued" : "ready"
    }
}

struct AgentProfile: Decodable, Identifiable {
    let name: String
    let adapter: String
    let discovered: Bool
    let provider, model: String?
    let runtime: AgentRuntime?
    var id: String { name }
    enum CodingKeys: String, CodingKey {
        case name, discovered, provider, model, runtime
        case adapter = "protocol"
    }
    var caption: String {
        [adapter.uppercased(), adapter.isEmpty ? "" : (discovered ? "自动发现" : "配置文件"),
         provider ?? "", model ?? ""].filter { !$0.isEmpty }.joined(separator: "  ·  ")
    }
    var icon: String {
        switch adapter {
        case "acp": return "square.grid.2x2"
        case "codex": return "chevron.left.forwardslash.chevron.right"
        case "claude": return "sparkle"
        default: return "terminal"
        }
    }
}

private enum Change {
    case drain, resume, stop, restart, limit(Int?)
    var payload: [String: Any] {
        switch self {
        case .drain: return ["op": "drain"]
        case .resume: return ["op": "resume"]
        case .stop: return ["op": "stop"]
        case .restart: return ["op": "restart"]
        case .limit(let value):
            if let value { return ["op": "limit", "concurrency": value] }
            return ["op": "limit", "concurrency": NSNull()]
        }
    }
}

private struct Interrupt {
    let profile: AgentProfile
    let restart: Bool
    var title: String { restart ? "重启" : "停止" }
    var detail: String {
        let count = profile.runtime?.active.count ?? 0
        let note = count == 0 ? "" : "将中断 \(count) 个任务，已写入的文件会保留，任务不会自动重做。\n"
        return note + (restart
            ? "外部程序的续接状态将被清除。下一轮从已有历史继续，排队任务照常执行。"
            : "此 Agent 的所有会话将暂停调度，排队任务会保留。")
    }
}

struct AgentDirectory: View {
    let host: RemoteHost
    @Environment(\.scenePhase) private var phase
    @State private var info: HostStatus?
    @State private var query = ""
    @State private var revision = 0
    @State private var error = ""
    @State private var connectionError = ""
    @State private var busy = false
    @State private var interrupt: Interrupt?
    @State private var creating: AgentProfile?
    @State private var selected: Session?

    private var role: String { info?.role ?? "viewer" }
    private var canManage: Bool { role == "admin" || role == "maintainer" }
    private var profiles: [AgentProfile] {
        guard let info else { return [] }
        if let list = info.agent_details, !list.isEmpty { return list }
        return info.agents.map { AgentProfile(name: $0, adapter: "", discovered: false,
                                              provider: nil, model: nil, runtime: nil) }
    }
    private var filtered: [AgentProfile] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return profiles.filter { term.isEmpty || ($0.name + " " + $0.caption).localizedCaseInsensitiveContains(term) }
    }

    // Keep the confirmed IDs in the original value even if the stream updates
    // the card while its alert is open. The server checks this in a transaction.
    private func submit(_ change: Change, for profile: AgentProfile) {
        guard !busy, canManage, let before = profile.runtime else { return }
        let latest = profiles.first(where: { $0.id == profile.id })?.runtime
        var action = change.payload
        switch change {
        case .stop, .restart: action["active"] = before.active
        default: break
        }
        guard latest?.revision == before.revision,
              action["active"] == nil || latest?.active == before.active else {
            error = "任务或设置已变化，请核对后重试。"
            revision += 1
            return
        }
        let request: [String: Any] = ["agent": profile.name, "revision": before.revision, "action": action]
        busy = true
        error = ""
        Task {
            defer { busy = false; revision += 1 }
            do { _ = try await host.send("control_agent", request) }
            catch { self.error = error.localizedDescription }
        }
    }

    private func metric(_ value: String, _ title: String, _ tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(value).font(.system(.title3, design: .rounded).bold())
                .foregroundStyle(tint).monospacedDigit().contentTransition(.numericText())
            Text(title).font(.caption).opacity(0.8)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private var summary: some View {
        let states = profiles.compactMap(\.runtime)
        let paused = states.filter { !$0.enabled }.count
        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                Image("AsterMark").resizable().frame(width: 39, height: 39).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(host.addressLabel).font(.headline).lineLimit(1).truncationMode(.middle)
                    if info != nil {
                        Text("\(profiles.count) 个 Agent  ·  \(roleTitle(role))").font(.caption).opacity(0.85)
                    }
                }
                Spacer()
                if info == nil || busy { ProgressView().tint(.white) }
                else if paused > 0 { Text("\(paused) 个暂停").font(.caption.bold()).foregroundStyle(.orange) }
            }
            if !states.isEmpty {
                Divider().overlay(.white.opacity(0.2))
                HStack {
                    metric(String(states.reduce(0) { $0 + $1.active.count }), "执行中", .mint)
                    metric(String(states.reduce(0) { $0 + $1.queued }), "排队", .white)
                    metric(String(states.reduce(0) { $0 + $1.approvals }), "待审批", Color(red: 1, green: 0.81, blue: 0.5))
                }
            }
        }.foregroundStyle(.white).workspaceBanner()
    }

    private func controls(_ profile: AgentProfile, _ live: AgentRuntime) -> some View {
        Group {
            Button {
                submit(live.enabled ? .drain : .resume, for: profile)
            } label: {
                Label(live.enabled ? "暂停调度" : "恢复调度", systemImage: live.enabled ? "pause" : "play")
                    .frame(maxWidth: .infinity, minHeight: 28)
            }
            .accessibilityIdentifier((live.enabled ? "drain." : "resume.") + profile.name)
            Menu {
                Menu("并发上限") {
                    Button("跟随服务器（\(live.workers)）") { submit(.limit(nil), for: profile) }
                    ForEach(1...max(1, min(live.workers, 64)), id: \.self) { limit in
                        Button { submit(.limit(limit), for: profile) } label: {
                            if limit == live.concurrency { Label("\(limit) 个任务", systemImage: "checkmark") }
                            else { Text("\(limit) 个任务") }
                        }
                    }
                }
                Divider()
                Button("停止 Agent", role: .destructive) {
                    interrupt = Interrupt(profile: profile, restart: false)
                }
                Button("重启 Agent", role: .destructive) {
                    interrupt = Interrupt(profile: profile, restart: true)
                }
            } label: {
                Image(systemName: "slider.horizontal.3").frame(minWidth: 25, minHeight: 28)
            }.accessibilityLabel("管理 \(profile.name)").accessibilityIdentifier("manage." + profile.name)
        }.disabled(busy || !connectionError.isEmpty)
    }

    private func card(_ profile: AgentProfile) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 11) {
                Image(systemName: profile.icon).font(.headline).foregroundStyle(Color.aster)
                    .frame(width: 40, height: 40).background(Color.aster.opacity(0.11), in: RoundedRectangle(cornerRadius: 12))
                VStack(alignment: .leading, spacing: 3) {
                    Text(profile.name).font(.headline).lineLimit(2)
                    if !profile.caption.isEmpty {
                        Text(profile.caption).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
                Spacer()
                if let live = profile.runtime { StatusBadge(state: live.state).layoutPriority(1) }
            }
            if let live = profile.runtime {
                HStack {
                    metric("\(live.active.count) / \(live.capacity)", "并发", .aster)
                    metric(String(live.queued), "排队", .primary)
                    metric(String(live.sessions), "会话", .primary)
                }
                ProgressView(value: min(1, Double(live.active.count) / Double(live.capacity)))
                    .tint(live.enabled ? Color.aster : Color.orange)
                    .accessibilityLabel("并发占用")
            }
            if role != "viewer" {
                HStack {
                    Button { creating = profile } label: {
                        Label("新建会话", systemImage: "plus").frame(maxWidth: .infinity, minHeight: 28)
                    }.accessibilityIdentifier("createAgent." + profile.name)
                    if canManage, let live = profile.runtime { controls(profile, live) }
                }.buttonStyle(.bordered).font(.subheadline.weight(.medium))
                    .lineLimit(1).minimumScaleFactor(0.72)
            }
        }.panel()
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                summary
                Feedback(message: connectionError)
                Feedback(message: error)
                if filtered.isEmpty && info != nil {
                    ContentUnavailableView("没有匹配的 Agent", systemImage: "cpu")
                }
                ForEach(filtered) { profile in card(profile) }
            }.padding().frame(maxWidth: 760).frame(maxWidth: .infinity)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("Agent 管理")
        .searchable(text: $query, prompt: "名称、协议或模型")
        .refreshable { revision += 1 }
        .task(id: phase == .active ? revision : -1) {
            guard phase == .active else { return }
            await watchWorkspace(host, update: { snapshot in
                try Task.checkCancellation()
                info = snapshot
                connectionError = ""
            }, failed: { connectionError = $0 })
        }
        .alert((interrupt?.title ?? "") + " Agent？", isPresented: Binding(get: { interrupt != nil },
               set: { if !$0 { interrupt = nil } }), presenting: interrupt) { request in
            Button("取消", role: .cancel) {}
            Button("确认" + request.title, role: .destructive) {
                submit(request.restart ? .restart : .stop, for: request.profile)
            }
        } message: { request in Text(request.profile.name + "\n" + request.detail) }
        .sheet(item: $creating) { profile in
            SessionForm(host: host, action: SessionAction(title: "新建会话", method: "create", parent: nil),
                        agents: [profile.name], projects: info?.projects ?? []) { item in selected = item; revision += 1 }
        }
        .navigationDestination(item: $selected) { item in
            ThreadView(host: host, session: item, role: role, access: info?.workspaceAccess(item))
        }
    }
}
