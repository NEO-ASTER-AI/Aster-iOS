import SwiftUI

/// Manual login is independent of the Keychain entries created by pairing.
/// The system only delivers clipboard text in response to a paste gesture.
struct AccessTokenField: View {
    @Binding var token: String
    @State private var manual = false
    @State private var problem = false

    private func accept(_ items: [String]) {
        guard items.count == 1, let candidate = items.first?.trimmingCharacters(in: .whitespacesAndNewlines),
              !candidate.isEmpty, candidate.utf8.count <= 8192,
              candidate.utf8.allSatisfy({ (33...126).contains($0) }) else {
            token = ""
            problem = true
            return
        }
        problem = false
        token = candidate
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: token.isEmpty ? "key" : "checkmark.shield.fill")
                    .foregroundStyle(token.isEmpty ? Color.aster : Color.green)
                    .accessibilityHidden(true)
                if manual {
                    SecureField("访问令牌", text: $token).accessibilityIdentifier("bearer")
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                } else {
                    Text(token.isEmpty ? "访问令牌" : "令牌已就绪")
                        .foregroundStyle(token.isEmpty ? Color.secondary : Color.primary)
                    Spacer(minLength: 0)
                    PasteButton(payloadType: String.self) { items in accept(items) }
                        .labelStyle(.titleOnly).buttonBorderShape(.capsule)
                        .accessibilityIdentifier("pasteBearer")
                }
            }
            if problem {
                Text("请粘贴一条有效的访问令牌").font(.footnote).foregroundStyle(.orange)
            }
            HStack {
                Button(manual ? "改用粘贴" : "手动输入") {
                    manual.toggle()
                    problem = false
                }.accessibilityIdentifier("toggleBearer")
                Spacer()
                if !token.isEmpty {
                    Button("清除令牌") { token = "" }
                }
            }.font(.footnote.weight(.medium)).buttonStyle(.borderless)
        }.padding(.vertical, 4)
    }
}
