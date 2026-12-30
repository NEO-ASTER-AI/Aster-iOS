import SwiftUI
import Charts

private struct ModelUsage: Decodable, Identifiable {
    let provider, model, agent: String
    let turns, input, cached, output: Int64
    let cost_usd: Double?
    var id: [String] { [agent, provider, model] }
}
private struct UsageDay: Decodable, Identifiable {
    let date: String
    let input, cached, output, turns: Int64
    let cost_usd: Double?
    var id: String { date }
}
private struct UsageReport: Decodable {
    let rows: [ModelUsage]
    let timeline: [UsageDay]
    let days: Int
    let session: String?
    var cost: Double? {
        let amounts = rows.compactMap(\.cost_usd)
        return amounts.count == rows.count && !amounts.isEmpty ? amounts.reduce(0, +) : nil
    }
}

private func priceLabel(_ amount: Double?) -> String {
    guard let amount else { return "未完整上报" }
    if amount > 0 && amount < 0.0001 { return "< $0.0001" }
    return amount.formatted(.currency(code: "USD").precision(.fractionLength(2...4)))
}

private struct UsageChart: View {
    let series: [UsageDay]
    @State private var selected: String?
    private var index: Int {
        series.firstIndex { $0.date == selected } ?? series.lastIndex { $0.turns > 0 } ?? max(0, series.count - 1)
    }
    private var ticks: [String] {
        stride(from: 0, to: series.count, by: max(1, (series.count + 4) / 5)).map { series[$0].date }
    }
    private var graph: some View {
        Chart(series) { day in
            BarMark(x: .value("日期", day.date), y: .value("Token", day.input))
                .foregroundStyle(by: .value("方向", "输入"))
            BarMark(x: .value("日期", day.date), y: .value("Token", day.output))
                .foregroundStyle(by: .value("方向", "输出"))
            if day.date == series[index].date {
                RuleMark(x: .value("查看日期", day.date))
                    .foregroundStyle(.secondary)
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
            }
        }.chartForegroundStyleScale(["输入": Color.aster, "输出": Color.teal])
            .chartXAxis {
                AxisMarks(values: ticks) { tick in
                    if let date = tick.as(String.self) {
                        AxisValueLabel { Text(String(date.suffix(5))).font(.caption2.monospacedDigit()) }
                    }
                }
            }.chartXSelection(value: $selected)
            .frame(height: 185)
            .accessibilityIdentifier("usageChart")
    }
    var body: some View {
        if !series.isEmpty {
            let day = series[index]
            VStack(alignment: .leading, spacing: 12) {
                Text("每日用量").font(.headline)
                graph
                HStack {
                    Button { selected = series[index - 1].date } label: {
                        Image(systemName: "chevron.left").frame(width: 44, height: 44)
                    }.disabled(index == 0).accessibilityLabel("前一天")
                    Spacer()
                    Text(day.date + "  UTC").font(.subheadline.weight(.semibold).monospacedDigit())
                    Spacer()
                    Button { selected = series[index + 1].date } label: {
                        Image(systemName: "chevron.right").frame(width: 44, height: 44)
                    }.disabled(index + 1 >= series.count).accessibilityLabel("后一天")
                }
                if day.turns == 0 {
                    Text("当日没有用量记录").foregroundStyle(.secondary)
                } else {
                    LabeledContent("输入 / 输出", value: "\(day.input.formatted()) / \(day.output.formatted())")
                    LabeledContent("其中缓存输入", value: day.cached.formatted())
                    LabeledContent("\(day.turns) 轮", value: priceLabel(day.cost_usd))
                }
            }.font(.subheadline).panel()
        }
    }
}

struct UsageView: View {
    let host: RemoteHost
    let sessions: [Session]
    @State private var scope = ""
    @State private var days = 7
    @State private var report: UsageReport?
    @State private var error = ""
    @State private var revision = 0
    @Environment(\.scenePhase) private var phase

    private func fetch() async {
        error = ""
        report = nil
        do {
            var args: [String: Any] = ["days": days]
            if !scope.isEmpty { args["session"] = scope }
            let result: UsageReport = try await host.call("usage_report", args)
            try Task.checkCancellation()
            guard result.days == days, (result.session ?? "") == scope else { return }
            report = result
        } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }
    private func totals(_ data: UsageReport) -> some View {
        let tokens = data.rows.reduce(Int64(0)) { $0 + $1.input + $1.output }
        let turns = data.rows.reduce(Int64(0)) { $0 + $1.turns }
        return VStack(alignment: .leading, spacing: 7) {
            Text("Token 总量").font(.subheadline).foregroundStyle(.white.opacity(0.80))
            Text(tokens.formatted()).font(.system(.largeTitle, design: .rounded).bold())
                .lineLimit(1).minimumScaleFactor(0.55).contentTransition(.numericText())
            Text("\(turns) 轮  ·  费用 \(priceLabel(data.cost))").font(.callout)
        }.foregroundStyle(.white).workspaceBanner()
    }
    private func breakdown(_ row: ModelUsage) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(row.model.isEmpty ? "未指定模型" : row.model).font(.headline)
            Text([row.agent, row.provider].filter { !$0.isEmpty }.joined(separator: "  ·  "))
                .foregroundStyle(.secondary).font(.caption)
            LabeledContent("输入 / 输出", value: "\(row.input.formatted()) / \(row.output.formatted())")
            LabeledContent("其中缓存输入", value: row.cached.formatted())
            LabeledContent("\(row.turns) 轮", value: priceLabel(row.cost_usd))
        }.font(.subheadline).panel()
    }
    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                Picker("时间范围", selection: $days) {
                    Text("今天").tag(1)
                    Text("7 天").tag(7)
                    Text("30 天").tag(30)
                    Text("90 天").tag(90)
                }.pickerStyle(.segmented)
                Picker("统计范围", selection: $scope) {
                    Text("所有会话").tag("")
                    ForEach(sessions) { session in Text(session.title).tag(session.id) }
                }.pickerStyle(.menu).frame(maxWidth: .infinity, alignment: .leading)
                Feedback(message: error)
                if let report {
                    if report.rows.isEmpty {
                        ContentUnavailableView("暂无用量记录", systemImage: "chart.bar",
                                               description: Text("仅统计 Agent 实际上报的用量。"))
                    } else {
                        totals(report)
                        UsageChart(series: report.timeline)
                        Text("按模型细分").font(.headline)
                        ForEach(report.rows) { row in breakdown(row) }
                        Text("按 UTC 日期统计。缓存输入已计入输入量，缺失费用不会计为零。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                } else if error.isEmpty { ProgressView().frame(maxWidth: .infinity) }
            }.padding().frame(maxWidth: 840).frame(maxWidth: .infinity)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("模型用量")
        .refreshable { revision += 1 }
        .task(id: phase == .active ? "\(scope)/\(days)/\(revision)" : "") {
            if phase == .active { await fetch() }
        }
    }
}
