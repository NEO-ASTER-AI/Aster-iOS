import SwiftUI

struct SessionCard: Identifiable, Decodable {
    let session: Session
    let preview: String
    let origin: String
    let state: String
    let queued: Int
    let pending: Int
    let turns: Int
    let paused: Bool
    let pinned: Bool?
    let questions, artifacts: Int?
    let question_run: String?
    var needsAction: Bool { pending > 0 || (questions ?? 0) > 0 }
    var id: String { session.id }
    var badge: String { pending > 0 ? "pending" : needsAction ? "question" : paused ? "paused" : state }
}

struct SessionAction: Identifiable {
    let id = UUID()
    let title: String
    let method: String
    let parent: Session?
}

struct SessionForm: View {
    let host: RemoteHost
    let action: SessionAction
    let agents: [String]
    var projects: [HostProject] = []
    var initialProject = ""
    let saved: (Session) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var agent = ""
    @State private var title = ""
    @State private var prompt = ""
    @State private var error = ""
    @State private var working = false
    @State private var project = ""
    private var branch: Bool { ["side", "handoff", "subagent"].contains(action.method) }
    private var creating: Bool { action.method == "create" }
    private var requiresAgent: Bool { branch || creating }
    private var choices: [HostProject] { projects.filter { p in p.agents.contains { agents.contains($0) } } }
    private var availableAgents: [String] {
        guard let id = branch ? action.parent?.project : (project.isEmpty ? nil : project) else {
            return agents
        }
        return projects.first { $0.id == id }?.agents.filter { agents.contains($0) } ?? []
    }
    private func apply() async {
        working = true
        defer { working = false }
        var args: [String:Any] = ["title": title.trimmingCharacters(in: .whitespacesAndNewlines)]
        if let parent = action.parent { args["session"] = parent.id }
        if requiresAgent { args["agent"] = agent }
        if creating && !project.isEmpty { args["project"] = project }
        if branch {
            args["kind"] = action.method
            if !prompt.isEmpty { args["prompt"] = prompt }
        }
        do {
            let result: Session = try await host.call(branch ? "branch" : action.method, args)
            dismiss()
            saved(result)
        } catch { self.error = error.localizedDescription }
    }
    var body: some View {
        NavigationStack {
            Form {
                Feedback(message: error)
                TextField("会话标题", text: $title).accessibilityIdentifier("sessionTitle")
                if creating && !choices.isEmpty {
                    Picker("项目", selection: $project) {
                        Text("Agent 默认目录").tag("")
                        ForEach(choices) { Text($0.title).tag($0.id) }
                    }.accessibilityIdentifier("sessionProject")
                }
                if requiresAgent {
                    Picker("Agent", selection: $agent) {
                        ForEach(availableAgents, id: \.self) { Text($0) }
                    }
                }
                if branch {
                    Section {
                        TextField("交给 Agent 的任务", text: $prompt, axis: .vertical).lineLimit(3...10)
                    } footer: {
                        Text(action.method == "subagent" ? "子代理使用独立会话。" : "新会话会复制已完成的对话，请先确认此 Agent 可以访问这些内容。")
                    }
                }
            }
            .onAppear {
                if choices.contains(where: { $0.id == initialProject }) { project = initialProject }
                let preferred = action.parent?.agent ?? ""
                agent = availableAgents.contains(preferred) ? preferred : (availableAgents.first ?? "")
                if let parent = action.parent {
                    title = action.method == "rename" ? parent.title : parent.title + " · " + action.title
                }
            }
            .onChange(of: project) {
                if !availableAgents.contains(agent) { agent = availableAgents.first ?? "" }
            }
            .navigationTitle(action.title).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("确定") { Task { await apply() } }.accessibilityIdentifier("saveSession")
                        .disabled(working || title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                                  (action.method == "subagent" && prompt.isEmpty) ||
                                  (requiresAgent && !availableAgents.contains(agent)))
                }
            }
        }
    }
}

struct SessionsView: View {
    let host: RemoteHost
    @State private var unread = 0
    @State private var revision = 0
    @State private var cards = [SessionCard]()
    @State private var trash = [Session]()
    @State private var info: HostStatus?
    @State private var filter = ""
    @State private var project = ""
    @State private var tab = 0
    @State private var action: SessionAction?
    @State private var selected: Session?
    @State private var removing: Session?
    @State private var error = ""
    @Environment(\.scenePhase) private var phase

    private var role: String { info?.role ?? "viewer" }
    private var projects: [HostProject] { info?.projects ?? [] }
    private var availableAgents: [String] {
        guard let info else { return [] }
        guard !project.isEmpty, let selected = projects.first(where: { $0.id == project }) else {
            return info.agents
        }
        return selected.agents.filter { info.agents.contains($0) }
    }
    private var active: [SessionCard] { cards.filter { !$0.session.archived && includes($0.session) } }
    private var visible: [SessionCard] {
        cards.filter {
            includes($0.session) &&
            (tab == 3 ? $0.needsAction : $0.session.archived == (tab == 1)) &&
            matches($0.session.title + " " + $0.session.agent + " " + $0.preview)
        }
    }
    private func includes(_ session: Session) -> Bool { project.isEmpty || session.project == project }
    private func matches(_ text: String) -> Bool { filter.isEmpty || text.localizedCaseInsensitiveContains(filter) }

    private func refresh(_ status: HostStatus) async throws {
        let board: [SessionCard] = try await host.call("board")
        let deleted: [Session] = try await host.call("trash")
        let inbox: [WorkspaceNotice] = try await host.call("inbox")
        try Task.checkCancellation()
        info = status
        if !projects.contains(where: { $0.id == project }) { project = "" }
        cards = board
        trash = deleted
        unread = inbox.filter { !$0.seen }.count
        error = ""
    }
    private func change(_ method: String, _ args: [String: Any]) {
        Task {
            do {
                _ = try await host.send(method, args)
                revision += 1
            } catch { self.error = error.localizedDescription }
        }
    }

    private func metric(_ number: Int, _ name: String, _ tint: Color = .white) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(number, format: .number).font(.system(.title2, design: .rounded).bold())
                .foregroundStyle(tint).contentTransition(.numericText())
            Text(name).font(.caption).foregroundStyle(.white.opacity(0.78))
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
    @ViewBuilder private var overview: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image("AsterMark").resizable().frame(width: 38, height: 38).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(host.addressLabel).font(.headline).lineLimit(1).truncationMode(.middle)
                    if let info {
                        Text("\(availableAgents.count) 个 Agent  ·  \(roleTitle(role))")
                            .font(.caption).foregroundStyle(.white.opacity(0.80))
                    }
                }
                Spacer()
                if info == nil && error.isEmpty { ProgressView().tint(.white) }
                else {
                    Image(systemName: error.isEmpty ? "network" : "exclamationmark.triangle")
                        .foregroundStyle(error.isEmpty ? Color.mint : Color.orange)
                        .accessibilityLabel(error.isEmpty ? "已连接" : "同步异常")
                }
            }
            if info != nil {
                Divider().overlay(.white.opacity(0.2))
                HStack {
                    metric(active.count, "活跃会话")
                    metric(active.filter { $0.state == "running" }.count, "执行中", .mint)
                    metric(active.filter(\.needsAction).count, "待办会话", Color(red: 1, green: 0.81, blue: 0.50))
                }
            }
        }.foregroundStyle(.white).workspaceBanner()
        HStack(spacing: 10) {
            NavigationLink {
                ActivityCenter(host: host)
            } label: {
                HStack(spacing: 6) {
                    Label("收件箱", systemImage: "tray")
                    if unread > 0 {
                        Text("\(unread)").font(.caption.bold()).foregroundStyle(.white)
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(Color.indigo, in: Capsule())
                    }
                }.frame(maxWidth: .infinity, minHeight: 46)
            }.accessibilityIdentifier("inbox")
            NavigationLink {
                AgentDirectory(host: host)
            } label: {
                Label("Agent", systemImage: "cpu")
                    .frame(maxWidth: .infinity, minHeight: 46)
            }.accessibilityIdentifier("agents").accessibilityLabel("Agent 管理")
            NavigationLink {
                UsageView(host: host, sessions: cards.map(\.session))
            } label: {
                Label("用量", systemImage: "chart.bar")
                    .frame(maxWidth: .infinity, minHeight: 46)
            }.accessibilityIdentifier("usage")
        }.font(.subheadline.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.72)
            .buttonStyle(.bordered).disabled(info == nil)
    }
    @ViewBuilder private func menu(_ item: SessionCard) -> some View {
        let s = item.session
        if !s.archived {
            Button(item.pinned == true ? "取消置顶" : "置顶会话") {
                change("pin", ["session": s.id, "pinned": item.pinned != true])
            }
            Button("重命名") { action = SessionAction(title: "重命名", method: "rename", parent: s) }
            if info?.workspaceAvailable(s) == true {
                Button("打开侧聊") { action = SessionAction(title: "侧聊", method: "side", parent: s) }
                Button("复制分支") { action = SessionAction(title: "分支", method: "fork", parent: s) }
                Button("启动子代理") { action = SessionAction(title: "子代理", method: "subagent", parent: s) }
                Button("交接给其他 Agent") { action = SessionAction(title: "交接", method: "handoff", parent: s) }
            }
            Button(item.paused ? "恢复队列" : "暂停队列") {
                change("pause_queue", ["session": s.id, "paused": !item.paused])
            }
        }
        Button(s.archived ? "恢复会话" : "归档会话") {
            change("archive", ["session": s.id, "archived": !s.archived])
        }
        if s.archived {
            Button("移入回收站", role: .destructive) { removing = s }
        }
    }

    private func card(_ item: SessionCard) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                NavigationLink {
                    thread(item.session)
                } label: {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 6) {
                            if item.pinned == true {
                                Image(systemName: "pin.fill").font(.caption).foregroundStyle(Color.aster)
                            }
                            Text(item.session.title).font(.headline).lineLimit(2)
                            Spacer(minLength: 2)
                            StatusBadge(state: item.badge).layoutPriority(1)
                        }
                        if !item.preview.isEmpty {
                            Text(item.preview).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                        }
                        HStack(spacing: 9) {
                            if let id = item.session.project {
                                Label(projects.first { $0.id == id }?.title ?? id, systemImage: "folder")
                                    .lineLimit(1)
                            }
                            Label("\(item.session.agent)  ·  \(item.turns) 轮", systemImage: "terminal")
                                .lineLimit(1).truncationMode(.middle)
                            if item.queued > 0 { Label("\(item.queued)", systemImage: "clock") }
                            if let count = item.artifacts, count > 0 {
                                Label("\(count)", systemImage: "doc.text")
                            }
                        }.font(.caption.weight(.medium)).foregroundStyle(.secondary)
                    }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                }.buttonStyle(.plain)
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel(item.session.title + "，" + item.session.agent)
                    .accessibilityValue(item.pinned == true ? "已置顶" : "")
                    .accessibilityIdentifier("openSession")
                if role != "viewer" {
                    Menu { menu(item) } label: {
                        Image(systemName: "ellipsis").frame(width: 34, height: 34)
                            .background(Color.aster.opacity(0.08), in: Circle()).frame(width: 44, height: 44)
                    }.accessibilityLabel("会话操作").accessibilityIdentifier("sessionMenu")
                }
            }
            if let id = item.question_run, (item.questions ?? 0) > 0 {
                Divider()
                NavigationLink {
                    RunInspector(host: host, runID: id, role: role)
                } label: {
                    Label("查看提问  ·  \(item.questions ?? 0)", systemImage: "questionmark.bubble")
                        .font(.subheadline.weight(.semibold)).frame(minHeight: 40)
                }.accessibilityIdentifier("openQuestion")
            }
        }.panel()
    }
    private func thread(_ session: Session) -> some View {
        ThreadView(host: host, session: session, role: role, access: info?.workspaceAccess(session))
    }
    private var contents: some View {
        LazyVStack(spacing: 14) {
            overview
            Feedback(message: error)
            if !projects.isEmpty {
                Picker("项目", selection: $project) {
                    Text("所有项目").tag("")
                    ForEach(projects) { Text($0.title).tag($0.id) }
                }.pickerStyle(.menu).frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("projectFilter")
            }
            Picker("筛选会话", selection: $tab) {
                Text("会话").tag(0)
                Text("待办").tag(3)
                Text("归档").tag(1)
                Text("回收站").tag(2)
            }.pickerStyle(.segmented)
            if tab == 2 {
                let items = trash.filter { includes($0) && matches($0.title) }
                if items.isEmpty { ContentUnavailableView("回收站为空", systemImage: "trash") }
                ForEach(items) { session in
                    HStack {
                        Text(session.title)
                        Spacer()
                        if role != "viewer" { Button("还原") { change("restore", ["session": session.id]) } }
                    }.panel()
                }
            } else {
                if visible.isEmpty && info != nil {
                    ContentUnavailableView(filter.isEmpty ? (tab == 3 ? "暂时没有待办" : "暂无会话") : "没有匹配的会话", systemImage: "bubble.left.and.bubble.right")
                }
                ForEach(visible) { item in card(item) }
            }
        }.padding().frame(maxWidth: 840)
    }

    var body: some View {
        ScrollView { contents.frame(maxWidth: .infinity) }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("工作区")
            .searchable(text: $filter, prompt: "搜索标题、Agent 或最近的任务")
            .task(id: phase == .active ? revision : -1) {
                guard phase == .active else { return }
                await watchWorkspace(host, update: refresh, failed: { error = $0 })
            }
            .refreshable { revision += 1 }
            .toolbar {
                if role != "viewer" {
                    Button {
                        action = SessionAction(title: "新建会话", method: "create", parent: nil)
                    } label: { Label("新建会话", systemImage: "plus.circle.fill") }
                    .disabled(info?.agents.isEmpty ?? true)
                }
            }
            .sheet(item: $action) { command in
                SessionForm(host: host, action: command, agents: info?.agents ?? [],
                            projects: projects, initialProject: project) { result in
                    revision += 1
                    selected = result
                }
            }
            .navigationDestination(item: $selected) { item in
                thread(item)
            }
            .alert("将会话移入回收站？", isPresented: Binding(get: { removing != nil },
                  set: { if !$0 { removing = nil } }), presenting: removing) { item in
                Button("取消", role: .cancel) {}
                Button("移入", role: .destructive) { change("delete", ["session": item.id]) }
            } message: { Text($0.title) }
    }
}
