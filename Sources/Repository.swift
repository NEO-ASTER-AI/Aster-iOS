import SwiftUI

private struct GitOperation: Identifiable {
    let id: String
    let title: String
    var key: String {
        if id == "commit" { return "message" }
        if id == "stage" || id == "unstage" { return "path" }
        return "branch"
    }
    var hint: String {
        switch key {
        case "message": return "提交说明"
        case "path": return "文件的相对路径"
        default: return "分支名"
        }
    }
}

struct Repository: View {
    let project: Project
    let submitted: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var choice = "git_status"
    @State private var report = [String]()
    @State private var truncated = false
    @State private var error = ""
    @State private var change: GitOperation?
    @State private var value = ""
    private let reports = [
        GitOperation(id:"git_status", title:"状态"), GitOperation(id:"git_branches", title:"分支"),
        GitOperation(id:"git_log", title:"历史"), GitOperation(id:"worktrees", title:"工作树"),
        GitOperation(id:"git_diff", title:"未暂存差异"), GitOperation(id:"staged", title:"已暂存差异")
    ]
    private var changes: [GitOperation] {
        var ops = [
            GitOperation(id:"stage", title:"暂存文件"), GitOperation(id:"unstage", title:"取消暂存"),
            GitOperation(id:"commit", title:"提交暂存区"), GitOperation(id:"create_branch", title:"新建分支"),
            GitOperation(id:"switch_branch", title:"切换分支")
        ]
        if project.access?.worktrees == true {
            ops.append(GitOperation(id:"add_worktree", title:"创建工作树"))
            ops.append(GitOperation(id:"remove_worktree", title:"移除工作树"))
        }
        return ops
    }
    private func load() async {
        do {
            let raw: String
            if choice == "git_diff" || choice == "staged" {
                raw = try await project.call("git_diff", ["staged": choice == "staged"])
            } else {
                raw = try await project.call(choice)
            }
            let lines = await Task.detached {
                raw.prefix(131072).components(separatedBy: "\n")
            }.value
            try Task.checkCancellation()
            report = raw.isEmpty ? ["无变更"] : lines
            truncated = raw.utf8.count > 131072 && raw.count > 131072
            error = ""
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }
    private func tone(for text: String) -> Color {
        if text.hasPrefix("+") { return .teal }
        if text.hasPrefix("-") { return .red }
        if text.hasPrefix("@@") { return .aster }
        return .primary
    }
    var body: some View {
        List {
            Section {
                Picker("查看", selection: $choice) {
                    ForEach(reports) { op in Text(op.title).tag(op.id) }
                }
                if project.access?.git_write == true {
                    Menu("申请变更") {
                        ForEach(changes) { op in Button(op.title) { change = op; value = "" } }
                    }
                }
            }
            Feedback(message: error)
            Section {
                ForEach(report.indices, id: \.self) { line in
                    Text(report[line]).font(.system(.footnote, design: .monospaced))
                        .foregroundStyle(tone(for: report[line])).textSelection(.enabled)
                        .listRowSeparator(.hidden)
                        .listRowInsets(EdgeInsets(top: 3, leading: 12, bottom: 3, trailing: 12))
                }
                if truncated { Text("预览已截断。").foregroundStyle(.secondary) }
            }
        }.navigationTitle("Git 与工作树")
            .task(id: choice) { report = []; await load() }
            .refreshable { await load() }
            .alert(change?.title ?? "", isPresented: Binding(get: { change != nil },
                   set: { if !$0 { change = nil } }), presenting: change) { operation in
                TextField(operation.hint, text: $value).textInputAutocapitalization(.never).autocorrectionDisabled()
                Button("取消",role:.cancel) {}
                Button("提交审批") {
                    Task {
                        do {
                            try await project.git(operation.id, operation.key, value)
                            dismiss()
                            submitted()
                        } catch { self.error = error.localizedDescription }
                    }
                }.disabled(value.isEmpty)
            }
    }
}
