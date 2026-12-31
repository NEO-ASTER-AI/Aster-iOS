import SwiftUI

struct TurnProgress: Decodable {
    struct Step: Decodable {
        let text, state: String
        let priority: String?
        var urgency: String? {
            switch priority {
            case "high": return "高优先级"
            case "medium": return "中优先级"
            case "low": return "低优先级"
            default: return nil
            }
        }
    }
    struct Tool: Decodable, Identifiable {
        let id, kind, state: String
        let name: String?
        let started: Int64?
        let updated: Int64
        var title: String {
            switch kind {
            case "read": return "读取文件"
            case "exec": return "执行命令"
            case "edit": return "修改文件"
            case "search": return "搜索"
            case "fetch": return "获取资源"
            case "mcp": return "MCP 工具"
            case "agent": return "协作任务"
            case "plan": return "更新计划"
            default: return "工具调用"
            }
        }
        var elapsed: String? {
            guard let start = started, start >= 0, updated >= start,
                  ["completed", "cancelled", "failed", "declined"].contains(state) else { return nil }
            return updated == start ? "< 1 秒" : "\(updated-start) 秒"
        }
    }
    let plan: [Step]
    let tools: [Tool]
    let more_steps, more_tools: Bool
    var summary: String {
        var labels: [String] = []
        let completed = plan.filter { $0.state == "completed" }.count
        if !plan.isEmpty {
            labels.append("计划  \(completed) / \(plan.count)" + (more_steps ? "+" : ""))
        }
        if !tools.isEmpty {
            labels.append("工具  \(tools.count)" + (more_tools ? "+" : ""))
        }
        return labels.joined(separator: "    ·    ")
    }
    var highlight: (String, String)? {
        for state in ["failed", "running", "declined", "unconfirmed", "pending", "cancelled"] {
            if let step = plan.first(where: { $0.state == state }) { return (step.text, state) }
            if let tool = tools.last(where: { $0.state == state }) { return (tool.title, state) }
        }
        return nil
    }
}

extension Turn {
    var visibleState: String {
        guard state == "running" else { return state }
        if questions?.contains(where: { $0.state == "pending" }) == true { return "question" }
        return approval == nil || decision != nil ? state : "approval"
    }
}

private func activityStyle(_ state: String) -> (label: String, color: Color) {
    switch state {
    case "completed": return ("已完成", .teal)
    case "running": return ("进行中", .aster)
    case "pending": return ("待开始", .secondary)
    case "cancelled": return ("已取消", .secondary)
    case "declined": return ("已拒绝", .orange)
    case "failed": return ("失败", .red)
    default: return ("未确认", .orange)
    }
}

struct TurnProgressView: View {
    let data: TurnProgress
    @State private var expanded = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private func entry(_ text: String, _ state: String, _ detail: String? = nil) -> some View {
        let style = activityStyle(state)
        return HStack(alignment: .firstTextBaseline, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(text).font(.subheadline).fixedSize(horizontal: false, vertical: true)
                if let detail, !detail.isEmpty {
                    Text(detail).font(.caption2).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 2)
            Text(style.label).font(.caption.weight(.medium)).foregroundStyle(style.color)
                .layoutPriority(1)
        }
        .accessibilityElement(children: .combine)
    }

    private var detail: some View {
        VStack(alignment: .leading, spacing: 11) {
            if !data.plan.isEmpty {
                Text(data.more_steps ? "执行计划  ·  前 64 步" : "执行计划")
                    .font(.caption.bold()).foregroundStyle(Color.aster)
                    .accessibilityIdentifier("progress.plan")
                ForEach(data.plan.indices, id: \.self) { index in
                    let step = data.plan[index]
                    HStack(alignment: .firstTextBaseline, spacing: 9) {
                        Text(String(format: "%02d", index+1)).font(.caption.monospacedDigit())
                            .foregroundStyle(activityStyle(step.state).color)
                        entry(step.text, step.state, step.urgency)
                    }
                }
            }
            if !data.tools.isEmpty {
                Text(data.more_tools ? "工具记录  ·  最近 32 项" : "工具记录")
                    .font(.caption.bold()).foregroundStyle(Color.aster)
                    .accessibilityIdentifier("progress.tools")
                ForEach(data.tools) { item in
                    entry(item.title, item.state, [item.name, item.elapsed].compactMap { $0 }.joined(separator: "  ·  "))
                }
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) { expanded.toggle() }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "square.stack.3d.up")
                    Text(data.summary).font(.subheadline.weight(.semibold)).monospacedDigit()
                    Spacer(minLength: 0)
                    Image(systemName: expanded ? "chevron.up" : "chevron.down").font(.caption.bold())
                }.frame(minHeight: 40).contentShape(Rectangle())
            }
            .buttonStyle(.plain).foregroundStyle(Color.aster)
            .accessibilityLabel(expanded ? "收起执行进度" : "展开执行进度")
            .accessibilityValue(data.summary)
            .accessibilityIdentifier("progress.toggle")
            if !data.plan.isEmpty {
                HStack(spacing: data.plan.count > 24 ? 1 : 3) {
                    ForEach(data.plan.indices, id: \.self) { index in
                        let state = data.plan[index].state
                        Capsule().fill(state == "pending" ? Color.secondary.opacity(0.20) : activityStyle(state).color)
                    }
                }.frame(height: 5).accessibilityHidden(true)
            }
            if expanded { detail }
            else if let current = data.highlight { entry(current.0, current.1) }
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(Color.aster.opacity(0.055), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}
