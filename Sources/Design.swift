import SwiftUI

extension Color {
    static var aster: Color {
        Color(uiColor: UIColor { theme in
            theme.userInterfaceStyle == .dark
                ? UIColor(red: 0.56, green: 0.68, blue: 1, alpha: 1)
                : UIColor(red: 0.24, green: 0.32, blue: 0.82, alpha: 1)
        })
    }
}

struct AsterHeader: View {
    var body: some View {
        ZStack(alignment: .leading) {
            LinearGradient(colors: [Color(red: 0.05, green: 0.11, blue: 0.21),
                                    Color(red: 0.14, green: 0.23, blue: 0.42)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            Canvas { context, size in
                let center = CGPoint(x: size.width - min(size.width * 0.23, 100), y: size.height * 0.49)
                context.translateBy(x: center.x, y: center.y)
                let scale = min(1.14, size.width / 350)
                context.scaleBy(x: scale, y: scale)
                for index in 0..<3 {
                    var ring = context
                    ring.rotate(by: .degrees(-28 + Double(index) * 44))
                    let radius = CGFloat(96 - index * 11)
                    let bounds = CGRect(x: -radius, y: -30, width: radius * 2, height: 60)
                    ring.stroke(Path(ellipseIn: bounds), with: .color(.white.opacity(0.24)), lineWidth: 0.8)
                    ring.fill(Path(ellipseIn: CGRect(x: radius-4, y: -4, width: 8, height: 8)),
                              with: .color(index == 1 ? .mint : .white))
                }
                let sky = Color(red: 0.53, green: 0.70, blue: 1)
                let mint = Color(red: 0.52, green: 0.97, blue: 0.86)
                for index in 0..<8 {
                    var petal = context
                    petal.rotate(by: .degrees(Double(index) * 45 + 12))
                    var path = Path()
                    path.move(to: CGPoint(x: 0, y: -5))
                    path.addLine(to: CGPoint(x: -7, y: -19))
                    path.addLine(to: CGPoint(x: 0, y: -38))
                    path.addLine(to: CGPoint(x: 7, y: -19))
                    path.closeSubpath()
                    petal.fill(path, with: .color(index.isMultiple(of: 2) ? mint : sky))
                }
                context.fill(Path(ellipseIn: CGRect(x: -3, y: -3, width: 6, height: 6)), with: .color(.white))
            }.accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                Text("Aster").font(.system(.largeTitle, design: .rounded).bold())
                Text("连接远程工作区").font(.subheadline).foregroundStyle(.white.opacity(0.82))
            }
            .foregroundStyle(.white)
            .lineLimit(1).minimumScaleFactor(0.75)
            .padding(.leading, 21)
        }
        .frame(height: 136)
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

func roleTitle(_ role: String) -> String {
    ["admin": "管理员", "maintainer": "维护者", "reviewer": "审批人",
     "operator": "操作员", "viewer": "只读"][role] ?? role
}

struct StatusBadge: View {
    let state: String
    private var label: String {
        ["completed": "已完成", "queued": "排队中", "running": "执行中", "cancelled": "已取消",
         "cancelling": "停止中", "failed": "失败", "interrupted": "中断", "pending": "待审批",
         "question": "待回答", "ready": "就绪", "approval": "待审批", "paused_run": "已暂停",
         "approved": "已批准", "rejected": "已拒绝", "paused": "队列暂停", "idle": "就绪"][state] ?? state
    }
    private var color: Color {
        switch state {
        case "failed", "rejected": return .red
        case "pending", "question", "approval", "paused_run", "paused": return .orange
        case "completed", "approved": return .teal
        case "idle", "cancelled", "interrupted": return .secondary
        default: return .aster
        }
    }
    var body: some View {
        Text(label).font(.caption.weight(.semibold)).foregroundStyle(color)
            .padding(.horizontal, 9).padding(.vertical, 5)
            .background(color.opacity(0.12), in: Capsule())
    }
}

struct Feedback: View {
    let message: String
    var body: some View {
        if !message.isEmpty {
            Label(message, systemImage: "exclamationmark.circle")
                .font(.callout).foregroundStyle(.red).textSelection(.enabled)
        }
    }
}

extension View {
    func workspaceBanner() -> some View {
        padding(18).frame(maxWidth: .infinity, alignment: .leading)
            .background(LinearGradient(colors: [Color(red: 0.06, green: 0.12, blue: 0.23),
                                                Color(red: 0.19, green: 0.27, blue: 0.54)],
                                      startPoint: .topLeading, endPoint: .bottomTrailing),
                        in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }
    func panel(_ color: Color = Color(uiColor: .secondarySystemGroupedBackground)) -> some View {
        padding(16).frame(maxWidth: .infinity, alignment: .leading)
            .background(color, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }
}
