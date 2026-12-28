import SwiftUI

struct Workspace: View {
    let host: RemoteHost
    let session: String
    let role: String
    @State private var path = "."
    @State private var entries = [Entry]()
    @State private var terms = [String]()
    @State private var error = ""
    @State private var report = ""
    @State private var reportTitle = ""
    @State private var file = ""
    @State private var original = ""
    @State private var draft = ""
    @State private var editing = false
    @Environment(\.dismiss) private var dismiss

    private func params(_ op: String, _ extra: [String: Any] = [:]) -> [String: Any] {
        ["session":session,"action":extra.merging(["op":op]) { _, new in new }]
    }
    private func load() async {
        do {
            entries = try await host.call("workspace",params("list", ["path":path]))
            error = ""
        } catch { self.error = error.localizedDescription }
    }
    private func git(_ title: String, _ op: String, staged: Bool = false) -> some View {
        Button(title) {
            Task {
                do {
                    let args: [String: Any] = op == "git_diff" ? ["staged":staged] : [:]
                    let text: String = try await host.call("workspace",params(op,args))
                    report = text.isEmpty ? "无变更" : text
                    reportTitle = title
                    error = ""
                } catch { self.error = error.localizedDescription }
            }
        }
    }
    private func terminals(_ create: Bool) async {
        do {
            if create { _ = try await host.send("workspace",params("open_terminal",["rows":24,"cols":80])) }
            terms = try await host.call("workspace",params("terminals"))
        } catch { self.error = error.localizedDescription }
    }
    var body: some View {
        List {
            if !error.isEmpty { Text(error).foregroundStyle(.red) }
            Section("Git") {
                Menu("仓库与差异") {
                    git("状态","git_status")
                    git("分支","git_branches")
                    git("历史","git_log")
                    git("工作树","worktrees")
                    git("未暂存差异","git_diff")
                    git("已暂存差异","git_diff",staged:true)
                }
                if !report.isEmpty {
                    Text(reportTitle).bold()
                    Text(report).font(.system(.caption,design:.monospaced)).textSelection(.enabled)
                }
            }
            if ["admin","maintainer"].contains(role) {
                Section("终端") {
                    Button("刷新列表") { Task { await terminals(false) } }
                    Button("新建终端") { Task { await terminals(true) } }
                    ForEach(terms, id: \.self) { term in
                        NavigationLink(String(term.prefix(8))) { TerminalView(host:host,sid:session,id:term) }
                    }
                }
            }
            Section(path) {
                if path != "." {
                    Button("上一级") {
                        let parent = (path as NSString).deletingLastPathComponent
                        path = parent.isEmpty ? "." : parent
                    }
                }
                ForEach(entries, id: \.name) { item in
                    Button {
                        let full = path == "." ? item.name : path + "/" + item.name
                        if item.directory { path = full; return }
                        Task {
                            do {
                                let text: String = try await host.call("workspace",params("read",["path":full]))
                                file = full
                                original = text
                                draft = text
                                editing = true
                                error = ""
                            } catch { self.error = error.localizedDescription }
                        }
                    } label: { Label(item.name,systemImage:item.directory ? "folder" : "doc.text") }
                }
            }
        }.navigationTitle("工作区").task(id:path) { entries = []; await load() }
        .sheet(isPresented:$editing) {
            NavigationStack {
                VStack {
                    if !error.isEmpty { Text(error).foregroundStyle(.red) }
                    TextEditor(text:$draft).font(.system(.body,design:.monospaced)).disabled(role == "viewer")
                        .autocorrectionDisabled().textInputAutocapitalization(.never)
                }.padding().navigationTitle(file).navigationBarTitleDisplayMode(.inline).toolbar {
                    Button("返回") { editing = false }
                    if role != "viewer" {
                        Button("提交审批") {
                            Task {
                                do {
                                    _ = try await host.send("workspace",params("write",["path":file,"expected":original,"content":draft]))
                                    editing = false
                                    dismiss()
                                } catch { self.error = error.localizedDescription }
                            }
                        }.disabled(draft == original)
                    }
                }
            }
        }
    }
}

struct TerminalView: View {
    let host: RemoteHost
    let sid: String
    let id: String
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var bytes = Data()
    @State private var cursor: Int64 = 0
    @State private var input = ""
    @State private var error = ""

    private func send(_ data: String?) {
        Task {
            do {
                var action = ["id":id,"op":data == nil ? "close_terminal" : "input"]
                if let value = data { action["data"] = value }
                _ = try await host.send("workspace",["session":sid,"action":action])
                if data == nil { dismiss() }
                if data == input + "\r" { input = "" }
            } catch { self.error = error.localizedDescription }
        }
    }
    var body: some View {
        VStack {
            if !error.isEmpty { Text(error).foregroundStyle(.red) }
            ScrollView {
                Text(String(decoding:bytes,as:UTF8.self)).textSelection(.enabled)
                    .font(.system(.caption,design:.monospaced)).frame(maxWidth:.infinity,alignment:.leading)
            }.padding().background(Color.black).foregroundStyle(.white).clipShape(RoundedRectangle(cornerRadius:14))
            TextField("终端输入",text:$input).textFieldStyle(.roundedBorder)
                .autocorrectionDisabled().textInputAutocapitalization(.never)
            HStack {
                Button("Ctrl + C") { send("\u{03}") }
                Button("关闭终端",role:.destructive) { send(nil) }
                Spacer()
                Button("发送") { send(input + "\r") }.buttonStyle(.borderedProminent)
            }
        }.navigationTitle("终端").padding().task(id:phase) {
            guard phase == .active else { return }
            while !Task.isCancelled {
                do {
                    let batch: [Event] = try await host.call("events",["session":sid,"after":cursor,"wait_ms":20000])
                    for e in batch where e.kind == "TerminalOutput" {
                        guard let payload = try? JSONSerialization.jsonObject(with:Data(e.text.utf8)) as? [String:String],
                              payload["id"] == id, let raw = payload["base64"], let chunk = Data(base64Encoded:raw) else { continue }
                        bytes.append(chunk)
                        if bytes.count > 65536 { bytes.removeFirst(bytes.count - 65536) }
                    }
                    if let last = batch.last { cursor = last.seq }
                } catch {
                    if Task.isCancelled { return }
                    self.error = error.localizedDescription
                    try? await Task.sleep(for:.seconds(3))
                }
            }
        }
    }
}
