import SwiftUI

private struct TerminalID: Identifiable, Hashable { let id: String }
private struct Screen: Decodable {
    let rows: Int
    let cols: Int
    let lines: [String]
    let cursor: [Int]?
    let after: Int64
}
private struct TerminalNotice: Decodable { let id: String }

struct Terminals: View {
    let project: Project
    @State private var terms = [String]()
    @State private var selected: TerminalID?
    @State private var error = ""
    @State private var creating = false

    private func load() async {
        do {
            terms = try await project.call("terminals")
            error = ""
        } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }
    private func create() async {
        creating = true
        defer { creating = false }
        do {
            let id: String = try await project.call("open_terminal", ["rows":24,"cols":80])
            selected = TerminalID(id: id)
        } catch { self.error = error.localizedDescription }
    }
    var body: some View {
        List {
            Feedback(message: error)
            Section {
                Button { Task { await create() } } label: {
                    Label("新建终端", systemImage: "plus.circle")
                }.disabled(creating).accessibilityIdentifier("newTerminal")
            } footer: {
                Text("终端使用此会话的工作目录，返回列表会保留远程进程。")
            }
            Section("活动终端") {
                ForEach(terms, id: \.self) { id in
                    Button { selected = TerminalID(id: id) } label: {
                        Label(String(id.prefix(8)), systemImage: "terminal")
                    }.accessibilityIdentifier("reconnectTerminal")
                }
            }
        }.navigationTitle("终端").task { await load() }.refreshable { await load() }
            .navigationDestination(item: $selected) { term in TerminalView(project: project, id: term.id) }
    }
}

private struct TerminalView: View {
    let project: Project
    let id: String
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var screen: Screen?
    @State private var closed = false
    @State private var input = ""
    @State private var error = ""
    @State private var confirm = false
    @State private var busy = false
    private let sizes = [(40,18),(64,20),(80,24),(100,32),(120,42)]
    private let keys = [("Ctrl+C", "\u{3}"), ("Tab", "\t"), ("Esc", "\u{1b}"),
                        ("↑", "\u{1b}[A"), ("↓", "\u{1b}[B"), ("←", "\u{1b}[D"), ("→", "\u{1b}[C"),
                        ("⌫", "\u{7f}"), ("Ctrl+D", "\u{4}"), ("Ctrl+L", "\u{c}")]

    private func observe() async {
        guard phase == .active, !closed else { return }
        while !Task.isCancelled {
            do {
                let first: Screen = try await project.call("terminal_screen", ["id":id])
                try Task.checkCancellation()
                screen = first
                error = ""
                var after = first.after
                while !Task.isCancelled {
                    let events: [Event] = try await project.host.call("events",
                        ["session":project.session, "after":after, "wait_ms":10000])
                    var refresh = false
                    for event in events where event.kind.hasPrefix("Terminal") {
                        let notice = try JSONDecoder().decode(TerminalNotice.self, from: Data(event.text.utf8))
                        if notice.id != id { continue }
                        if event.kind == "TerminalClosed" { closed = true; return }
                        refresh = true
                    }
                    if refresh { break }
                    if let last = events.last { after = last.seq }
                }
            } catch {
                guard !Task.isCancelled else { return }
                if let current: [String] = try? await project.call("terminals"), !current.contains(id) {
                    closed = true
                    return
                }
                self.error = "终端连接中断，正在重试…"
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    private func command(_ op: String, _ values: [String:Any] = [:], clear: String? = nil) {
        guard !busy else { return }
        var args = values
        args["id"] = id
        busy = true
        Task {
            defer { busy = false }
            do {
                try await project.send(op,args)
                if input == clear { input = "" }
                if op == "close_terminal" { dismiss() }
                error = ""
            } catch { self.error = error.localizedDescription }
        }
    }
    private func submit() { command("input", ["data": input + "\r"], clear: input) }
    private var controls: some View {
        VStack(spacing: 10) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack {
                    ForEach(keys.indices, id: \.self) { index in
                        Button(keys[index].0) { command("input", ["data": keys[index].1]) }
                    }
                }
            }.buttonStyle(.bordered)
            HStack {
                TextField("终端输入", text: $input).textFieldStyle(.roundedBorder)
                    .autocorrectionDisabled().textInputAutocapitalization(.never)
                    .onSubmit(submit).accessibilityIdentifier("terminalInput")
                Button("发送", action: submit).buttonStyle(.borderedProminent).accessibilityIdentifier("terminalSend")
            }
        }.disabled(busy)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Feedback(message: error)
            if let screen {
                HStack {
                    Text("\(screen.cols) × \(screen.rows)").accessibilityIdentifier("terminalSize")
                    Spacer()
                    if let p = screen.cursor, p.count == 2 { Text("行 \(p[0] + 1)  列 \(p[1] + 1)") }
                }.font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            ScrollView([.vertical, .horizontal]) {
                Text(verbatim: screen?.lines.joined(separator: "\n") ?? "")
                    .font(.system(.footnote, design:.monospaced)).foregroundStyle(.white)
                    .textSelection(.enabled).padding(14).accessibilityIdentifier("terminalOutput")
            }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(Color(red: 0.05, green: 0.09, blue: 0.16), in: RoundedRectangle(cornerRadius: 16))
            if closed { Text("终端已退出") } else { controls }
        }.padding(.horizontal).navigationTitle(String(id.prefix(8))).navigationBarTitleDisplayMode(.inline)
            .task(id: phase) { await observe() }
            .toolbar {
                Menu {
                    ForEach(sizes.indices, id: \.self) { index in
                        let size = sizes[index]
                        Button("\(size.0) × \(size.1)") { command("resize",["cols":size.0,"rows":size.1]) }
                    }
                    Button("关闭终端", role: .destructive) { confirm = true }
                } label: { Label("终端设置", systemImage: "slider.horizontal.3") }
                    .disabled(closed || busy).accessibilityIdentifier("terminalOptions")
            }
            .alert("终止远程终端？", isPresented: $confirm) {
                Button("取消", role: .cancel) {}
                Button("终止", role: .destructive) { command("close_terminal") }
            } message: { Text("其他连接到此终端的设备也会断开。") }
    }
}
