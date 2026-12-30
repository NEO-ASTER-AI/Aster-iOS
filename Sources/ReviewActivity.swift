import SwiftUI

private struct RunDetails: Decodable {
    struct Run: Decodable {
        let id, name, session, state, output: String
        let question, node, error: String?
        let paused: Bool
    }
    struct Step: Decodable { let node, state: String; let created: Int64 }
    let run: Run
    let steps: [Step]
}

struct RunInspector: View {
    let host: RemoteHost
    let runID: String
    let role: String
    @State private var details: RunDetails?
    @State private var answers = [String: String]()
    @State private var error = ""
    @State private var busy = false
    @State private var revision = 0
    @Environment(\.scenePhase) private var phase

    private func reload(_ status: HostStatus) async throws {
        let current: RunDetails = try await host.call("workflow", ["action": ["op": "inspect", "run": runID]])
        try Task.checkCancellation()
        guard current.run.id == runID else { throw URLError(.badServerResponse) }
        details = current
    }
    private func answer(_ node: String) {
        guard !busy, let value = answers[node]?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty else { return }
        busy = true
        error = ""
        Task {
            defer { busy = false; revision += 1 }
            do {
                _ = try await host.send("workflow", ["action": [
                    "op": "answer", "run": runID, "node": node, "text": value
                ]])
                answers[node] = nil
            } catch { self.error = error.localizedDescription }
        }
    }

    @ViewBuilder private func summary(_ run: RunDetails.Run) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(run.name).font(.title3.bold())
                Spacer()
                StatusBadge(state: run.paused ? "paused_run" : run.state)
            }
            if let question = run.question, let node = run.node {
                Label(question, systemImage: "questionmark.bubble").textSelection(.enabled)
                if !run.paused && role != "viewer" {
                    TextField("输入回答", text: Binding(get: { answers[node] ?? "" },
                                                   set: { answers[node] = $0 }), axis: .vertical)
                        .textFieldStyle(.roundedBorder).lineLimit(2...8)
                        .accessibilityIdentifier("workflowAnswer")
                    Button("提交回答") { answer(node) }.buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("submitAnswer")
                        .disabled(busy || (answers[node] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            if let message = run.error { Feedback(message: message) }
            if !run.output.isEmpty { Answer(source: run.output) }
        }.panel()
    }
    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                Feedback(message: error)
                if let details {
                    summary(details.run)
                    if !details.steps.isEmpty {
                        Text("执行轨迹").font(.headline)
                        ForEach(details.steps.indices, id: \.self) { index in
                            let step = details.steps[index]
                            HStack {
                                Text("\(index + 1)").font(.caption.monospacedDigit())
                                    .frame(width: 25, height: 25).background(Color.aster.opacity(0.10), in: Circle())
                                VStack(alignment: .leading) {
                                    Text(step.node).font(.subheadline.weight(.medium))
                                    Text(Date(timeIntervalSince1970: Double(step.created)), style: .time)
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                StatusBadge(state: step.state)
                            }.panel()
                        }
                    }
                } else if error.isEmpty { ProgressView().frame(maxWidth: .infinity) }
            }.padding().frame(maxWidth: 840).frame(maxWidth: .infinity)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("运行记录").navigationBarTitleDisplayMode(.inline)
        .refreshable { error = ""; revision += 1 }
        .task(id: phase == .active ? revision : -1) {
            guard phase == .active else { return }
            await watchWorkspace(host, update: reload, failed: { error = $0 })
        }
    }
}

private struct RevisionDetails: Decodable {
    struct Artifact: Decodable {
        let id, title, format: String
        let version: Int
    }
    struct Comment: Decodable, Identifiable {
        let id, author, anchor, body: String
        let resolved: Bool
    }
    let artifact: Artifact
    let content: String
    let comments: [Comment]
}

struct ArtifactDiscussion: View {
    let host: RemoteHost
    let artifactID: String
    let version: Int?
    let role: String
    @State private var details: RevisionDetails?
    @State private var anchor = ""
    @State private var draft = ""
    @State private var busy = false
    @State private var error = ""
    @State private var revision = 0
    @Environment(\.scenePhase) private var phase

    private func reload() async {
        do {
            var action: [String: Any] = ["op": "read", "id": artifactID]
            if let version { action["version"] = version }
            let result: RevisionDetails = try await host.call("artifact", ["action": action])
            try Task.checkCancellation()
            guard result.artifact.id == artifactID, version == nil || result.artifact.version == version
            else { throw URLError(.badServerResponse) }
            details = result
            error = ""
        } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }

    private func submit(_ action: [String: Any], clear: Bool = false) {
        guard !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                _ = try await host.send("artifact", ["action": action])
                if clear { draft = ""; anchor = "" }
                revision += 1
            } catch { self.error = error.localizedDescription }
        }
    }

    private func comment(_ entry: RevisionDetails.Comment) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(entry.author).lineLimit(1).truncationMode(.middle)
                Spacer()
                if entry.resolved { Label("已解决", systemImage: "checkmark.circle").foregroundStyle(.teal) }
            }.font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            if !entry.anchor.isEmpty { Text(entry.anchor).font(.callout).foregroundStyle(Color.aster) }
            Text(verbatim: entry.body).textSelection(.enabled)
            if role != "viewer" {
                Button(entry.resolved ? "重新打开" : "标为已解决") {
                    submit(["op": "resolve", "comment": entry.id, "resolved": !entry.resolved])
                }.disabled(busy)
            }
        }.panel()
    }
    private func editor(_ number: Int) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("引用位置（可选）", text: $anchor)
            TextField("添加评论", text: $draft, axis: .vertical).lineLimit(2...8)
            Button("评论 v\(number)") {
                submit(["op": "comment", "id": artifactID, "version": number,
                        "anchor": anchor, "body": draft], clear: true)
            }.buttonStyle(.borderedProminent)
                .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                          draft.utf8.count > 8192 || anchor.utf8.count > 256)
        }.textFieldStyle(.roundedBorder).disabled(busy).panel()
    }
    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                Feedback(message: error)
                if let details {
                    VStack(alignment: .leading, spacing: 12) {
                        Text(details.artifact.title).font(.title3.bold())
                        Text("v\(details.artifact.version)  ·  \(details.artifact.format.uppercased())")
                            .font(.caption.weight(.medium)).foregroundStyle(Color.aster)
                        if details.artifact.format == "markdown" { Answer(source: details.content) }
                        else {
                            Text(verbatim: String(details.content.prefix(32_768)))
                                .font(.system(.footnote, design: .monospaced)).textSelection(.enabled)
                            if details.content.count > 32_768 { Text("仅显示前 32,768 个字符。").font(.caption) }
                        }
                    }.panel()
                    Text("评论  \(details.comments.count)").font(.headline)
                    ForEach(details.comments) { item in comment(item) }
                    if role != "viewer" { editor(details.artifact.version) }
                } else if error.isEmpty { ProgressView().frame(maxWidth: .infinity) }
            }.padding().frame(maxWidth: 840).frame(maxWidth: .infinity)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("产物评论").navigationBarTitleDisplayMode(.inline)
        .refreshable { revision += 1 }
        .task(id: phase == .active ? revision : -1) { if phase == .active { await reload() } }
    }
}
