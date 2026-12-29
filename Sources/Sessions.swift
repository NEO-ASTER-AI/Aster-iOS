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
    var id: String { session.id }
    var badge: String { pending > 0 ? "pending" : paused ? "paused" : state }
}

private struct SessionAction: Identifiable {
    let id = UUID()
    let title: String
    let method: String
    let parent: Session?
}

private struct SessionForm: View {
    let host: RemoteHost
    let action: SessionAction
    let agents: [String]
    let saved: (Session) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var agent = ""
    @State private var title = ""
    @State private var prompt = ""
    @State private var error = ""
    @State private var working = false
    private var branch: Bool { ["side", "handoff", "subagent"].contains(action.method) }
    private func apply() async {
        working = true
        defer { working = false }
        var args: [String:Any] = ["title": title.trimmingCharacters(in: .whitespacesAndNewlines)]
        if let parent = action.parent { args["session"] = parent.id }
        if branch || action.method == "create" { args["agent"] = agent }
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
                TextField("会话标题", text: $title)
                if branch || action.method == "create" {
                    Picker("Agent", selection: $agent) {
                        ForEach(agents, id: \.self) { Text($0) }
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
                agent = action.parent?.agent ?? agents.first ?? ""
                if let parent = action.parent {
                    title = action.method == "rename" ? parent.title : parent.title + " · " + action.title
                }
            }
            .navigationTitle(action.title).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("确定") { Task { await apply() } }
                        .disabled(working || title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                                  (action.method == "subagent" && prompt.isEmpty) || agent.isEmpty)
                }
            }
        }
    }
}

struct SessionsView: View {
    let host: RemoteHost
    @State private var cards = [SessionCard]()
    @State private var trash = [Session]()
    @State private var info: HostStatus?
    @State private var filter = ""
    @State private var tab = 0
    @State private var action: SessionAction?
    @State private var selected: Session?
    @State private var removing: Session?
    @State private var error = ""
    @Environment(\.scenePhase) private var phase

    private var role: String { info?.role ?? "viewer" }
    private var active: [SessionCard] { cards.filter { !$0.session.archived } }
    private var visible: [SessionCard] {
        cards.filter {
            $0.session.archived == (tab == 1) && matches($0.session.title + " " + $0.session.agent + " " + $0.preview)
        }
    }
    private func matches(_ text: String) -> Bool { filter.isEmpty || text.localizedCaseInsensitiveContains(filter) }

    private func reload() async {
        do {
            let current: HostStatus = try await host.call("status")
            let board: [SessionCard] = try await host.call("board")
            let deleted: [Session] = try await host.call("trash")
            try Task.checkCancellation()
            info = current
            cards = board
            trash = deleted
            error = ""
        } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }
    private func change(_ method: String, _ args: [String: Any]) {
        Task {
            do {
                _ = try await host.send(method, args)
                await reload()
            } catch { self.error = error.localizedDescription }
        }
    }

    private func metric(_ number: Int, _ name: String, _ tint: Color = .aster) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(number, format: .number).font(.system(.title, design: .rounded).bold())
                .foregroundStyle(tint).contentTransition(.numericText())
            Text(name).font(.caption).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
    private var overview: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Image("AsterMark").resizable().frame(width: 40, height: 40).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(host.addressLabel).font(.headline).lineLimit(1)
                    if let info {
                        Text("\(info.agents.count) 个 Agent  ·  \(roleTitle(role))")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if info == nil { ProgressView() }
                else { Image(systemName: "network").foregroundStyle(error.isEmpty ? Color.teal : Color.orange) }
            }
            if info != nil {
                HStack {
                    metric(active.count, "活跃会话")
                    metric(active.filter { $0.state == "running" }.count, "执行中", .teal)
                    metric(active.reduce(0) { $0 + $1.pending }, "待审批", .orange)
                }
            }
        }.panel()
    }
    @ViewBuilder private func menu(_ item: SessionCard) -> some View {
        let s = item.session
        if !s.archived {
            Button("重命名") { action = SessionAction(title: "重命名", method: "rename", parent: s) }
            Button("复制分支") { action = SessionAction(title: "分支", method: "fork", parent: s) }
            Button("启动子代理") { action = SessionAction(title: "子代理", method: "subagent", parent: s) }
            Button("交接给其他 Agent") { action = SessionAction(title: "交接", method: "handoff", parent: s) }
            Button(item.paused ? "恢复队列" : "暂停队列") {
                change("pause_queue", ["session": s.id, "paused": !item.paused])
            }
        }
        Button(s.archived ? "恢复会话" : "归档会话") {
            change("archive", ["session": s.id, "archived": !s.archived])
        }
        Button("移入回收站", role: .destructive) { removing = s }
    }

    private func card(_ item: SessionCard) -> some View {
        HStack(alignment: .top) {
            NavigationLink {
                ThreadView(host: host, session: item.session, role: role, access: info?.access[item.session.agent])
            } label: {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text(item.session.title).font(.headline).lineLimit(2)
                        Spacer()
                        StatusBadge(state: item.badge)
                    }
                    if !item.preview.isEmpty {
                        Text(item.preview).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                    }
                    Label("\(item.session.agent)  ·  \(item.turns) 轮", systemImage: "terminal")
                        .font(.caption.weight(.medium)).foregroundStyle(.secondary)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
                .accessibilityElement(children: .combine)
                .accessibilityLabel(item.session.title + "，" + item.session.agent)
                .accessibilityIdentifier("openSession")
            if role != "viewer" {
                Menu { menu(item) } label: {
                    Image(systemName: "ellipsis").frame(width: 34, height: 34)
                        .background(Color.aster.opacity(0.08), in: Circle())
                }.accessibilityLabel("会话操作")
            }
        }.panel()
    }

    private var contents: some View {
        LazyVStack(spacing: 14) {
            overview
            Feedback(message: error)
            Picker("筛选会话", selection: $tab) {
                Text("会话").tag(0)
                Text("归档").tag(1)
                Text("回收站").tag(2)
            }.pickerStyle(.segmented)
            if tab == 2 {
                let items = trash.filter { matches($0.title) }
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
                    ContentUnavailableView(filter.isEmpty ? "暂无会话" : "没有匹配的会话", systemImage: "bubble.left.and.bubble.right")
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
            .task(id: phase) { if phase == .active { await reload() } }
            .refreshable { await reload() }
            .toolbar {
                if role != "viewer" {
                    Button {
                        action = SessionAction(title: "新建会话", method: "create", parent: nil)
                    } label: { Label("新建会话", systemImage: "plus.circle.fill") }
                    .disabled(info?.agents.isEmpty ?? true)
                }
            }
            .sheet(item: $action) { command in
                SessionForm(host: host, action: command, agents: info?.agents ?? []) { result in
                    Task { await reload(); selected = result }
                }
            }
            .navigationDestination(item: $selected) { item in
                ThreadView(host: host, session: item, role: role, access: info?.access[item.agent])
            }
            .alert("将会话移入回收站？", isPresented: Binding(get: { removing != nil },
                  set: { if !$0 { removing = nil } }), presenting: removing) { item in
                Button("取消", role: .cancel) {}
                Button("移入", role: .destructive) { change("delete", ["session": item.id]) }
            } message: { Text($0.title) }
    }
}
