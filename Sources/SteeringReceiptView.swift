import SwiftUI

struct SteeringReceiptView: View {
    let receipt: SteeringReceipt

    private var badge: (title: String, symbol: String, tone: Color) {
        switch receipt.state {
        case "pending": ("等待发送", "clock", .secondary)
        case "sending": ("等待回执", "paperplane", .aster)
        case "injected": ("已送达", "checkmark.circle.fill", .green)
        case "prompt_required": ("需另发一轮", "arrow.uturn.forward.circle", .orange)
        case "rejected": ("Agent 已拒绝", "xmark.circle.fill", .red)
        case "unsent": ("未发送", "minus.circle", .orange)
        default: ("送达未知", "questionmark.circle", .orange)
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("本轮补充  ·  " + badge.title, systemImage: badge.symbol)
                .foregroundStyle(badge.tone).font(.subheadline.weight(.semibold))
                .accessibilityIdentifier("receipt." + receipt.state)
            Text(receipt.text).textSelection(.enabled)
        }.panel(badge.tone.opacity(0.08))
    }
}
