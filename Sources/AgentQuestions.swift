import SwiftUI

struct AgentQuestion: Decodable, Identifiable {
    let id, agent, state: String
    let form: QuestionForm
    var receipt: String {
        switch state {
        case "accepted": return "已回答"
        case "cancelled": return "已取消提问"
        case "declined": return "已拒绝回答"
        default: return "问题已失效"
        }
    }
}

struct QuestionForm: Decodable {
    let message: String
    let fields: [QuestionField]
}
struct QuestionChoice: Decodable, Identifiable {
    let value, label, hint: String
    var id: String { value }
}
struct QuestionField: Decodable, Identifiable {
    let key, label, description, kind: String
    let required, free_text: Bool
    let min, max: Double?
    let initial: [String]
    let options: [QuestionChoice]
    var id: String { key }
    var choices: [QuestionChoice] {
        if kind == "boolean" {
            return [QuestionChoice(value: "true", label: "是", hint: ""),
                    QuestionChoice(value: "false", label: "否", hint: "")]
        }
        return options
    }

    var hint: String {
        let unit = kind == "multi" ? " 项" : (kind == "text" ? " 字" : "")
        let rule: String
        switch (min, max) {
        case let (low?, high?): rule = "\(low.formatted()) – \(high.formatted())\(unit)"
        case let (low?, nil): rule = "至少 \(low.formatted())\(unit)"
        case let (nil, high?): rule = "最多 \(high.formatted())\(unit)"
        default: rule = kind == "multi" ? "可多选" : ""
        }
        return [required ? "必填" : "选填", rule].filter { !$0.isEmpty }.joined(separator: "  ·  ")
    }

    private func contains(_ n: Double) -> Bool {
        n.isFinite && (min.map { n >= $0 } ?? true) && (max.map { n <= $0 } ?? true)
    }

    func accepts(_ values: [String]) -> Bool {
        guard let first = values.first else { return !required }
        guard values.count <= 32, kind == "multi" || values.count == 1,
              values.allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.utf8.count <= 4096 })
        else { return false }
        switch kind {
        case "text": return contains(Double(first.unicodeScalars.count))
        case "integer":
            guard let n = Int64(first), n.magnitude <= 9_007_199_254_740_991 else { return false }
            return contains(Double(n))
        case "number": return Double(first).map(contains) ?? false
        case "multi", "select", "boolean":
            return contains(Double(values.count)) && values.allSatisfy { val in
                free_text || choices.contains { $0.value == val }
            }
        default: return false
        }
    }
}

private struct AnswerField: View {
    let field: QuestionField
    @Binding var values: [String]
    @State private var alternative = ""
    private var input: Binding<String> {
        Binding(get: { field.free_text ? alternative : values.first ?? "" }, set: { new in
            alternative = new
            values = new.isEmpty ? [] : [new]
        })
    }
    private func toggle(_ item: QuestionChoice) {
        alternative = ""
        if values.contains(item.value) {
            values.removeAll { $0 == item.value }
        } else if field.kind == "multi" {
            values.append(item.value)
        } else {
            values = [item.value]
        }
    }
    private func option(_ item: QuestionChoice) -> some View {
        let selected = values.contains(item.value)
        let multiple = field.kind == "multi"
        let shape = multiple ? "square" : "circle"
        return Button { toggle(item) } label: {
            HStack(spacing: 12) {
                Image(systemName: selected ? "checkmark." + shape + ".fill" : shape)
                    .foregroundStyle(selected ? Color.aster : Color.secondary)
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.label).font(.body.weight(.medium))
                    if field.kind != "boolean" && item.value != item.label {
                        Text(item.value).font(.caption.monospaced()).foregroundStyle(.secondary)
                    }
                    if !item.hint.isEmpty { Text(item.hint).font(.footnote).foregroundStyle(.secondary) }
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(Color.aster.opacity(selected ? 0.11 : 0.035), in: RoundedRectangle(cornerRadius: 12))
        }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityIdentifier("answer.\(field.key).\(item.value)")
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(field.hint).font(.caption.weight(.medium)).foregroundStyle(Color.aster)
            Text(field.label).font(.headline)
            if !field.description.isEmpty { Text(field.description).font(.subheadline).foregroundStyle(.secondary) }
            ForEach(field.choices) { item in option(item) }
            if field.choices.isEmpty || field.free_text {
                TextField(field.free_text ? "其他答案" : "填写回答", text: input, axis: .vertical)
                    .lineLimit(1...6).textFieldStyle(.roundedBorder)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .keyboardType(["integer","number"].contains(field.kind) ? .numbersAndPunctuation : .default)
                    .accessibilityLabel(field.label).accessibilityIdentifier("answer.\(field.key)")
            }
            if !values.isEmpty && !field.accepts(values) {
                Text("请检查填写的内容和取值范围").font(.footnote).foregroundStyle(.red)
            }
        }.panel()
        .onAppear {
            if field.free_text, let text = values.first, !field.options.contains(where: { $0.value == text }) {
                alternative = text
            }
        }
    }
}

/// State is attached to the pending question, so dismissing the sheet does
/// not answer it. Resolution on another device removes this view and its draft.
struct QuestionBanner: View {
    let host: RemoteHost
    let session: String
    let turn: String
    let request: AgentQuestion
    let offline: Bool
    @State private var visible = false
    @State private var initialized = false
    @State private var answers = [String: [String]]()
    @State private var busy = false
    @State private var error = ""

    private var valid: Bool {
        guard request.form.fields.allSatisfy({ $0.accepts(answers[$0.key] ?? []) }),
              let bytes = try? JSONEncoder().encode(answers) else { return false }
        return bytes.count <= 16_384
    }
    private func binding(_ field: QuestionField) -> Binding<[String]> {
        Binding(get: { answers[field.key] ?? [] },
                set: { answers[field.key] = $0.isEmpty ? nil : $0 })
    }
    private func send(_ action: String) {
        guard !busy, !offline, action != "accept" || valid else { return }
        let values: [String: [String]] = action == "accept" ? answers : [:]
        let packet: [String: Any] = ["session": session, "id": request.id, "task": turn,
                                     "action": action, "values": values]
        busy = true
        Task {
            do {
                _ = try await host.send("answer_question", packet)
                answers.removeAll()
                visible = false
            } catch {
                self.error = error.localizedDescription
                busy = false
            }
        }
    }
    private var controls: some View {
        VStack(alignment: .leading, spacing: 10) {
            Feedback(message: error)
            Text("回答将发送给该 Agent，请勿填写密码或密钥。").font(.caption).foregroundStyle(.secondary)
            HStack {
                Button("拒绝", role: .destructive) { send("decline") }
                Spacer()
                Button("取消提问") { send("cancel") }.buttonStyle(.bordered)
                Button("发送回答") { send("accept") }.buttonStyle(.borderedProminent)
                    .disabled(!valid).accessibilityIdentifier("sendAnswer")
            }.disabled(busy || offline)
        }.padding().background(.regularMaterial)
    }
    private var review: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Label(request.agent, systemImage: "questionmark.bubble.fill").foregroundStyle(.tint)
                    Text(request.form.message).font(.title3.bold()).textSelection(.enabled)
                    ForEach(request.form.fields) { field in AnswerField(field: field, values: binding(field)) }
                }.padding().frame(maxWidth: 720)
            }.background(Color(uiColor: .systemGroupedBackground))
                .scrollDismissesKeyboard(.interactively)
                .navigationTitle("回答问题").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    Button("返回对话") { visible = false }.accessibilityIdentifier("backToThread")
                }
                .safeAreaInset(edge: .bottom) { controls }
        }
    }
    var body: some View {
        Button { visible = true } label: {
            HStack(spacing: 10) {
                Image(systemName: "questionmark.bubble").foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 3) {
                    Text(request.agent + "  ·  等待回答").font(.caption.weight(.semibold)).foregroundStyle(.orange)
                    Text(request.form.message).font(.subheadline).lineLimit(2)
                }
                Spacer()
                Image(systemName: "chevron.right").font(.caption)
            }.padding().background(.regularMaterial)
        }.buttonStyle(.plain).accessibilityIdentifier("reviewQuestion")
            .onAppear {
                guard !initialized else { return }
                initialized = true
                for field in request.form.fields where !field.initial.isEmpty {
                    answers[field.key] = field.initial
                }
            }
            .sheet(isPresented: $visible) { review }
    }
}
