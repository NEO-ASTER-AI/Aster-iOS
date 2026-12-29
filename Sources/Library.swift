import SwiftUI

struct MaterialPreview: View {
    @Binding var draft: TurnDraft
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            List {
                Text("以下材料会随任务传给 Agent，请先移除敏感信息。").font(.callout).foregroundStyle(.secondary)
                ForEach(draft.files) { file in
                    Section {
                        if let image = file.preview {
                            Image(decorative: image, scale: 1).resizable().scaledToFit()
                        } else {
                            Text(file.excerpt).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                        }
                        Text("\(file.data.count) 字节  ·  SHA-256  \(file.hash.prefix(12))…")
                            .font(.caption).foregroundStyle(.secondary)
                        Button("移除附件", role: .destructive) { draft.files.removeAll { $0.id == file.id } }
                    } header: { Text(file.name).textCase(nil) }
                }
                ForEach(draft.notes) { note in
                    Section {
                        Text(note.text).textSelection(.enabled)
                        Button("取消引用") { draft.notes.removeAll { $0.id == note.id } }
                    } header: { Text("\(note.title)  ·  v\(note.revision)").textCase(nil) }
                }
            }.navigationTitle("本次任务的上下文").navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("完成") { dismiss() } }
                .onChange(of: draft.hasMaterial) { _, current in if !current { dismiss() } }
        }
    }
}

private struct EditNote: Identifiable {
    let id = UUID()
    let old: Note?
}

private struct NoteEditor: View {
    let host: RemoteHost
    let session: String
    let note: Note?
    let shared: Bool
    let saved: (Note) -> Void
    @State private var title = ""
    @State private var text = ""
    @State private var scope = "session"
    @State private var busy = false
    @State private var error = ""
    @Environment(\.dismiss) private var dismiss

    private func save() async {
        busy = true
        defer { busy = false }
        var action: [String: Any] = ["op": "save", "scope": scope, "title": title, "text": text]
        if let note { action["previous"] = note.ref.json }
        do {
            let result: Note = try await host.call("memory", ["session": session, "action": action])
            dismiss()
            saved(result)
        } catch {
            self.error = "未能保存，请检查连接、版本冲突或敏感内容。"
        }
    }
    var body: some View {
        NavigationStack {
            Form {
                Feedback(message: error)
                Picker("可见范围", selection: $scope) {
                    ForEach(shared ? ["session", "project", "host"] : ["session"], id: \.self) {
                        Text(Note.scopeName($0))
                    }
                }.disabled(note != nil)
                Section {
                    TextField("标题", text: $title)
                    TextEditor(text: $text).frame(minHeight: 130)
                } footer: {
                    Text("请勿保存密码、令牌等敏感内容。正文最多 4096 字节。")
                }
            }
            .navigationTitle(note == nil ? "新建记忆" : "编辑记忆").navigationBarTitleDisplayMode(.inline)
            .onAppear {
                if let note { scope = note.scope; title = note.title; text = note.text }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { Task { await save() } }
                        .disabled(busy || title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                                  text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                                  title.utf8.count > 160 || text.utf8.count > 4096)
                }
            }
        }
    }
}

struct NoteLibrary: View {
    let host: RemoteHost
    let session: String
    let role: String
    @Binding var draft: TurnDraft
    @Environment(\.dismiss) private var dismiss
    @State private var notes = [Note]()
    @State private var query = ""
    @State private var trash = false
    @State private var request = 0
    @State private var editor: EditNote?
    @State private var target: Note?
    @State private var operation = ""
    @State private var error = ""
    private var shared: Bool { ["admin", "maintainer"].contains(role) }

    private func refresh() async {
        do {
            if !query.isEmpty { try await Task.sleep(for: .milliseconds(260)) }
            let action: [String:Any] = ["op":"list", "query":query, "deleted":trash]
            let results: [Note] = try await host.call("memory", ["session":session, "action":action])
            try Task.checkCancellation()
            notes = results
            error = ""
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }
    private func updated(_ note: Note) {
        draft.notes.removeAll { $0.id == note.id }
        request += 1
    }
    private func decide(_ note: Note, _ op: String) async {
        do {
            let action: [String:Any] = ["op":op, "scope":note.scope, "previous":note.ref.json]
            let current: Note = try await host.call("memory", ["session": session, "action":action])
            updated(current)
        } catch { self.error = error.localizedDescription }
    }
    private func item(_ note: Note) -> some View {
        let included = draft.notes.contains { $0.ref == note.ref }
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(note.title).font(.headline)
                Spacer()
                Text("\(Note.scopeName(note.scope))  ·  v\(note.revision)").font(.caption).foregroundStyle(.secondary)
            }
            Text(note.text).textSelection(.enabled)
            HStack {
                if !trash {
                    Button {
                        draft.notes.removeAll { $0.id == note.id }
                        if !included {
                            guard draft.notes.count < 12 else { error = "最多引用 12 条记忆。"; return }
                            draft.notes.append(note)
                        }
                    } label: {
                        Label(included ? "取消引用" : "引用此版本",
                              systemImage: included ? "checkmark.circle.fill" : "plus.circle")
                    }.buttonStyle(.bordered).accessibilityIdentifier(included ? "removeNote" : "attachNote")
                }
                Spacer()
                if shared || note.scope == "session" {
                    Menu {
                        if !trash {
                            Button("编辑") { editor = EditNote(old: note) }
                            Button("删除", role: .destructive) { operation = "remove"; target = note }
                        }
                        if note.revision > 1 {
                            Button(trash ? "还原" : "撤销上次修改") { operation = "undo"; target = note }
                        }
                    } label: { Label("管理", systemImage: "ellipsis.circle") }
                }
            }
        }.padding(.vertical, 5)
    }
    var body: some View {
        NavigationStack {
            List {
                Picker("筛选记忆", selection: $trash) {
                    Text("可用").tag(false)
                    Text("回收站").tag(true)
                }.pickerStyle(.segmented)
                Feedback(message: error)
                Section("只发送已选版本") { ForEach(notes) { note in item(note) } }
            }
            .navigationTitle("记忆库").navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, prompt: "搜索标题或正文")
            .task(id: "\(request)/\(trash)/\(query)") { await refresh() }
            .refreshable { request += 1 }
            .onChange(of: trash) { _, _ in notes = [] }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { editor = EditNote(old: nil) } label: { Label("添加记忆", systemImage: "plus") }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }.accessibilityIdentifier("notesDone")
                }
            }
            .sheet(item: $editor) { edit in
                NoteEditor(host: host, session: session, note: edit.old, shared: shared, saved: updated)
            }
            .alert(operation == "remove" ? "移入回收站？" : "恢复到上一个版本？",
                   isPresented: Binding(get: { target != nil }, set: { if !$0 { target = nil } }),
                   presenting: target) { note in
                Button("取消", role: .cancel) {}
                Button("确定") { Task { await decide(note, operation) } }
            } message: { Text($0.title) }
        }
    }
}
