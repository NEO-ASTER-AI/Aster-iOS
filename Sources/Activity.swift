import SwiftUI

// Capture the cursor before reading the snapshot. Any writes during the read
// are replayed, including the ones from a second client of the same host.
@MainActor
func watchWorkspace(_ host: RemoteHost, update: (HostStatus) async throws -> Void,
                    failed: (String) -> Void) async {
    while !Task.isCancelled {
        do {
            let status: HostStatus = try await host.call("status")
            try await update(status)
            var cursor = status.cursor
            while !Task.isCancelled {
                let events: [Event] = try await host.call("events", ["after": cursor, "wait_ms": 12000])
                guard let last = events.last else { continue }
                cursor = last.seq
                guard events.contains(where: { !$0.kind.hasPrefix("Terminal") && $0.kind != "MessageDelta" }) else { continue }
                let current: HostStatus = try await host.call("status")
                try await update(current)
                cursor = current.cursor
            }
        } catch {
            guard !Task.isCancelled else { return }
            failed(error.localizedDescription)
            try? await Task.sleep(for: .seconds(3))
        }
    }
}

struct WorkspaceNotice: Decodable, Identifiable, Hashable {
    let seq, created: Int64
    let session, kind, title: String
    let seen: Bool
    let waiting: Bool?
    let reference: String?
    let version: Int?
    private static let pendingKinds = ["AgentQuestion", "WorkflowQuestion", "PermissionRequested"]
    var id: Int64 { seq }
    private var resolved: Bool { waiting == false && WorkspaceNotice.pendingKinds.contains(kind) }
    var label: String {
        if resolved { return "历史记录" }
        return ["PermissionRequested": "请求审批", "WorkflowQuestion": "等待回答", "AgentQuestion": "Agent 提问",
                "TaskFailed": "执行失败", "WorkflowFailed": "工作流失败", "TaskInterrupted": "任务中断",
                "FileWriteFailed": "写入失败", "TaskCompleted": "任务完成", "FileWriteCompleted": "文件已更新",
                "WorkflowCompleted": "工作流完成", "ArtifactCommented": "产物有新评论"][kind] ?? "会话动态"
    }
    var category: Int {
        if waiting == true { return 2 }
        if resolved { return 0 }
        switch kind {
        case "AgentQuestion", "WorkflowQuestion", "PermissionRequested": return 2
        case "TaskFailed", "TaskInterrupted", "WorkflowFailed", "FileWriteFailed": return 3
        default: return 0
        }
    }
    var tint: Color {
        switch category {
        case 2: return .orange
        case 3: return .red
        default: return kind == "ArtifactCommented" ? .aster : .teal
        }
    }
    var icon: String {
        if resolved { return "checkmark.circle" }
        switch kind {
        case "PermissionRequested": return "lock.shield"
        case "AgentQuestion", "WorkflowQuestion": return "questionmark.bubble"
        case "ArtifactCommented": return "text.bubble"
        default: return category == 3 ? "exclamationmark.triangle" : "checkmark.circle"
        }
    }
}

struct ActivityCenter: View {
    let host: RemoteHost
    @State private var notices = [WorkspaceNotice]()
    @State private var sessions = [Session]()
    @State private var selected: WorkspaceNotice?
    @State private var info: HostStatus?
    @State private var tab = 0
    @State private var busy = false
    @State private var revision = 0
    @State private var error = ""
    @Environment(\.scenePhase) private var phase

    private var visible: [WorkspaceNotice] {
        notices.filter { tab == 0 || (tab == 1 ? !$0.seen : $0.category == tab) }
    }
    private func refresh(_ status: HostStatus) async throws {
        let stamp = revision
        let board: [SessionCard] = try await host.call("board")
        let incoming: [WorkspaceNotice] = try await host.call("inbox")
        try Task.checkCancellation()
        guard revision == stamp else { return }
        sessions = board.map(\.session)
        info = status
        notices = incoming
        error = ""
    }
    private func mark(_ item: WorkspaceNotice, open: Bool = false, all: Bool = false) {
        guard !busy else { return }
        if open && item.seen { selected = item; return }
        busy = true
        Task {
            defer { busy = false }
            do {
                if all { _ = try await host.send("mark_read", ["through": item.seq]) }
                else { _ = try await host.send("set_notice", ["seq": item.seq, "seen": !item.seen]) }
                if open { selected = item }
                revision += 1
            } catch { self.error = error.localizedDescription }
        }
    }

    @ViewBuilder private func destination(_ item: WorkspaceNotice) -> some View {
        if let reference = item.reference, item.kind.hasPrefix("Workflow") {
            RunInspector(host: host, runID: reference, role: info?.role ?? "viewer")
        } else if let reference = item.reference, item.kind == "ArtifactCommented" {
            ArtifactDiscussion(host: host, artifactID: reference, version: item.version, role: info?.role ?? "viewer")
        } else if let session = sessions.first(where: { $0.id == item.session }), let info {
            ThreadView(host: host, session: session, role: info.role, access: info.workspaceAccess(session))
        } else {
            ContentUnavailableView("会话已移除", systemImage: "bubble.left")
        }
    }
    private func row(_ item: WorkspaceNotice) -> some View {
        HStack(spacing: 12) {
            Button { mark(item, open: true) } label: {
                HStack(spacing: 12) {
                    Image(systemName: item.icon).foregroundStyle(item.tint).frame(width: 38, height: 38)
                        .background(item.tint.opacity(0.10), in: Circle())
                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            Text(item.label).foregroundStyle(item.tint).font(.caption.weight(.semibold))
                            Spacer()
                            Text(Date(timeIntervalSince1970: Double(item.created)), style: .relative)
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Text(item.title).font(.body.weight(item.seen ? .regular : .semibold)).lineLimit(2)
                    }
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityIdentifier("notice." + item.kind)
            Button { mark(item) } label: {
                Image(systemName: item.seen ? "envelope.open" : "envelope.badge.fill")
                    .foregroundStyle(item.seen ? Color.secondary : Color.aster).frame(minWidth: 40, minHeight: 44)
            }.accessibilityLabel(item.seen ? "标为未读" : "标为已读")
        }.panel()
    }
    var body: some View {
        ScrollView {
            LazyVStack(spacing: 12) {
                Feedback(message: error)
                Picker("通知类型", selection: $tab) {
                    Text("全部").tag(0)
                    Text("未读").tag(1)
                    Text("待办").tag(2)
                    Text("异常").tag(3)
                }.pickerStyle(.segmented)
                if info == nil && error.isEmpty { ProgressView().padding() }
                if visible.isEmpty && info != nil {
                    ContentUnavailableView(tab == 1 ? "都已读完" : "暂无通知", systemImage: "tray")
                }
                ForEach(visible) { item in row(item) }
            }.disabled(busy).padding().frame(maxWidth: 840).frame(maxWidth: .infinity)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("收件箱")
        .toolbar {
            Button("全部已读") { if let first = notices.first { mark(first, all: true) } }
                .disabled(busy || !notices.contains { !$0.seen })
        }
        .navigationDestination(item: $selected) { item in destination(item) }
        .refreshable { revision += 1 }
        .task(id: phase == .active ? revision : -1) {
            guard phase == .active else { return }
            await watchWorkspace(host, update: refresh, failed: { error = $0 })
        }
    }
}
