import SwiftUI
import UniformTypeIdentifiers

struct Project {
    let host: RemoteHost
    let session: String
    let role: String
    let access: Access?

    func arguments(_ op: String, _ args: [String:Any]) -> [String:Any] {
        var values = args
        values["op"] = op
        return ["session": session, "action": values]
    }
    func call<T: Decodable>(_ op: String, _ args: [String:Any] = [:]) async throws -> T {
        try await host.call("workspace", arguments(op, args))
    }
    func send(_ op: String, _ args: [String:Any]) async throws {
        _ = try await host.send("workspace", arguments(op, args))
    }
    func git(_ op: String, _ field: String, _ value: String) async throws {
        try await send("git_write", ["change": ["operation": op, field: value]])
    }
}

private struct Location: Identifiable {
    let id: String
    let create: Bool
}

private struct Matches: Decodable {
    struct Item: Decodable {
        let path: String
        let line: Int?
        let preview: String
    }
    let items: [Item]
    let truncated: Bool
}

struct Workspace: View {
    let host: RemoteHost
    let session: String
    let role: String
    let access: Access?
    @Binding var draft: TurnDraft
    @Environment(\.dismiss) private var dismiss
    @State private var path = "."
    @State private var entries = [Entry]()
    @State private var file: Location?
    @State private var search = ""
    @State private var matches: Matches?
    @State private var create = false
    @State private var importing = false
    @State private var newName = ""
    @State private var upload: URL?
    @State private var error = ""
    @State private var sent = false
    @State private var fileSuccess = false

    private var project: Project { Project(host: host, session: session, role: role, access: access) }
    private func child(_ name: String) -> String { path == "." ? name : path + "/" + name }
    private func list() async {
        let dir = path
        do {
            if search.isEmpty {
                let result: [Entry] = try await project.call("list", ["path":dir])
                try Task.checkCancellation()
                entries = result
                matches = nil
            } else {
                try await Task.sleep(for: .milliseconds(350))
                let result: Matches = try await project.call("find", ["path":dir, "query":search])
                try Task.checkCancellation()
                matches = result
            }
            error = ""
        } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }
    private func createFile() {
        guard !newName.isEmpty, !newName.contains("/"), !newName.contains("\\") else {
            error = "请输入文件名。"; return
        }
        let full = child(newName)
        guard let source = upload else { file = Location(id: full, create: true); return }
        Task {
            do {
                let bytes = try await NativeFile.read(source, limit: 1_048_576)
                let args = await Task.detached {
                    ["path": full, "base64": bytes.base64EncodedString(), "sha256": NativeFile.digest(bytes)]
                }.value
                try await project.send("upload", args)
                dismiss()
            } catch { self.error = error.localizedDescription }
        }
    }
    private var tools: some View {
        Section("工作区工具") {
            if access?.git == true {
                NavigationLink {
                    Repository(project: project, submitted: { sent = true })
                } label: { Label("Git 与工作树", systemImage: "arrow.triangle.branch") }
            }
            if access?.terminal == true {
                NavigationLink {
                    Terminals(project: project)
                } label: { Label("终端", systemImage: "terminal") }.accessibilityIdentifier("terminals")
            }
            NavigationLink {
                ApprovalLog(project: project)
            } label: { Label("审批记录", systemImage: "checkmark.shield") }
        }
    }

    @ViewBuilder private var files: some View {
        if access?.files == true {
            Section {
                if let matches, !search.isEmpty {
                    if matches.truncated { Text("结果已截断，请缩小搜索范围。").font(.caption) }
                    if matches.items.isEmpty { Text("无匹配结果").foregroundStyle(.secondary) }
                    ForEach(matches.items.indices, id: \.self) { index in
                        let hit = matches.items[index]
                        Button { file = Location(id: hit.path, create: false) } label: {
                            VStack(alignment: .leading, spacing: 5) {
                                Text(hit.path + (hit.line.map { " · 第 \($0) 行" } ?? ""))
                                Text(hit.preview).foregroundStyle(.secondary).font(.caption).lineLimit(3)
                            }
                        }
                    }
                } else {
                    if path != "." {
                        Button {
                            let up = (path as NSString).deletingLastPathComponent
                            path = up.isEmpty ? "." : up
                            entries = []
                        } label: { Label("上一级", systemImage: "arrow.turn.up.left") }
                    }
                    ForEach(entries, id: \.name) { entry in
                        Button {
                            let location = child(entry.name)
                            if entry.directory { path = location; entries = [] }
                            else { file = Location(id: location, create: false) }
                        } label: {
                            Label(entry.name, systemImage: entry.directory ? "folder.fill" : "doc.text")
                                .lineLimit(2).foregroundStyle(entry.directory ? Color.aster : .primary)
                        }.accessibilityIdentifier("item." + entry.name)
                    }
                }
            } header: { Text(path == "." ? "项目文件" : path).textCase(nil) }
        }
    }

    var body: some View {
        List {
            Feedback(message: error)
            tools
            files
        }.navigationTitle("工作区").navigationBarTitleDisplayMode(.inline)
            .searchable(text: $search, prompt: "搜索文件名或内容")
            .task(id: path + "\u{0}" + search) { if access?.files == true { await list() } }
            .refreshable { if access?.files == true { await list() } }
            .onChange(of: sent) { _, value in if value { dismiss() } }
            .toolbar {
                if access?.write_files == true {
                    Menu {
                        Button("新建文件") { newName = ""; upload = nil; create = true }
                        Button("上传文件") { importing = true }
                    } label: { Label("新建", systemImage: "plus.circle") }
                }
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.data]) { result in
                do {
                    let url = try result.get()
                    newName = url.lastPathComponent
                    upload = url
                    create = true
                } catch { self.error = error.localizedDescription }
            }
            .alert(upload == nil ? "新建文件" : "上传文件", isPresented: $create) {
                TextField("文件名", text: $newName)
                Button("取消", role: .cancel) {}
                Button(upload == nil ? "编辑" : "提交审批") { createFile() }
            }
            .sheet(item: $file, onDismiss: { if fileSuccess { dismiss() } }) { target in
                FilePanel(project: project, path: target.id, create: target.create, draft: $draft) {
                    fileSuccess = true
                    file = nil
                }
            }
    }
}

private struct ApprovalLog: View {
    let project: Project
    @State private var items = [Approval]()
    @State private var error = ""
    private func load() async {
        do {
            items = try await project.host.call("approvals", ["session":project.session])
            error = ""
        } catch { self.error = error.localizedDescription }
    }
    var body: some View {
        List {
            Feedback(message: error)
            ForEach(items) { record in
                DisclosureGroup {
                    Text(record.details).font(.system(.footnote, design:.monospaced)).textSelection(.enabled)
                } label: {
                    HStack {
                        Text(record.kind == "file_write" ? "文件变更" : record.kind)
                        Spacer()
                        StatusBadge(state: record.state)
                    }
                }
            }
        }.navigationTitle("审批记录").task { await load() }.refreshable { await load() }
    }
}

private struct FilePanel: View {
    let project: Project
    let path: String
    let create: Bool
    @Binding var draft: TurnDraft
    let done: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var original = ""
    @State private var text = ""
    @State private var loaded = false
    @State private var error = ""
    @State private var busy = false
    @State private var remove = false
    @State private var export: ExportFile?
    @State private var exporting = false
    private var name: String { (path as NSString).lastPathComponent }

    private func perform(_ op: String) {
        guard !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                var args = ["path":path]
                switch op {
                case "write": args["content"] = text; args["expected"] = original
                case "create_file": args["content"] = text
                case "remove_file": args["expected"] = original
                case "attach", "download":
                    let blob: Download = try await project.call("download",args)
                    let data = try await Task.detached { try blob.verified() }.value
                    if op == "download" {
                        export = ExportFile(data)
                        exporting = true
                    } else {
                        let filename = name
                        let file = try await Task.detached { try NativeFile.inspect(name: filename, data: data) }.value
                        try draft.add(file)
                        done()
                    }
                    return
                case "stage", "unstage":
                    try await project.git(op, "path", path)
                    done()
                    return
                default: return
                }
                try await project.send(op,args)
                done()
            } catch { self.error = error.localizedDescription }
        }
    }
    private var actions: some View {
        Menu {
            Button("下载") { perform("download") }
            if project.role != "viewer" {
                Button("引用到对话") { perform("attach") }
            }
            if project.access?.git_write == true {
                Button("暂存") { perform("stage") }
                Button("取消暂存") { perform("unstage") }
            }
            if loaded && project.access?.write_files == true {
                Button("申请删除", role: .destructive) { remove = true }
            }
        } label: { Label("文件操作", systemImage: "ellipsis.circle") }.disabled(busy)
    }
    var body: some View {
        NavigationStack {
            VStack(alignment: .leading) {
                Feedback(message: error)
                if loaded {
                    TextEditor(text: $text).font(.system(.body,design:.monospaced))
                        .disabled(project.access?.write_files != true || busy)
                        .autocorrectionDisabled().textInputAutocapitalization(.never)
                        .accessibilityIdentifier("editor")
                } else if error.isEmpty { ProgressView() }
            }.padding().navigationTitle(name).navigationBarTitleDisplayMode(.inline)
                .task {
                    do {
                        if !create { original = try await project.call("read", ["path":path]); text = original }
                        loaded = true
                    } catch { self.error = "无法以文本预览，可尝试下载。" }
                }
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("返回") { dismiss() } }
                    if !create { ToolbarItem(placement: .topBarTrailing) { actions } }
                    if project.access?.write_files == true {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("提交审批") { perform(create ? "create_file" : "write") }
                                .disabled(!loaded || busy || (!create && text == original))
                                .accessibilityIdentifier("requestEdit")
                        }
                    }
                }.alert("提交删除审批？", isPresented: $remove) {
                    Button("取消",role: .cancel) {}
                    Button("提交",role: .destructive) { perform("remove_file") }
                } message: { Text(path) }
                .fileExporter(isPresented: $exporting, document: export, contentType: .data, defaultFilename: name) {
                    if case let .failure(problem) = $0 { error = problem.localizedDescription }
                    export = nil
                }
        }
    }
}
