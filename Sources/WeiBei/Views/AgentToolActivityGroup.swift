import SwiftUI
import WeiBeiCore

/// Tool identity stays visible across running, completed and failed states.
enum AgentActivityIcon {
    enum Kind { case search, read, sources, other }

    fileprivate static let catalog: [String: (icon: String, zh: String, en: String, kind: Kind)] = [
        "$web_activity": ("globe", "浏览网页", "Browse the web", .other), "$web_search": ("globe", "网络搜索", "Search the web", .search),
        "$web_search_sources": ("globe", "搜索返回的来源", "Sources returned by search", .sources), "$web_find": ("magnifyingglass", "页内查找", "Find in page", .search),
        "weibei_search_workspace": ("magnifyingglass", "搜索资料", "Search materials", .search), "weibei_find_discussions": ("magnifyingglass", "查找讨论", "Find discussions", .search),
        "$web_open": ("doc.text", "读取网页", "Read web page", .read), "weibei_web_open": ("doc.text", "读取网页", "Read web page", .read),
        "weibei_course_read": ("doc.text", "读取资料", "Read materials", .read), "load_skill": ("doc.text", "读取技能指引", "Read skill instructions", .read),
        "weibei_read_discussion": ("text.bubble", "读取讨论", "Read discussion", .read), "create_document": ("doc.badge.plus", "创建文稿", "Create document", .other),
        "weibei_note_proposal": ("square.and.pencil", "准备笔记建议", "Prepare note proposal", .other), "weibei_course_map": ("point.3.connected.trianglepath.dotted", "查看课程关联", "Explore course connections", .other),
        "weibei_relation_proposal": ("point.3.connected.trianglepath.dotted", "准备关联建议", "Prepare relationship proposal", .other), "weibei_read_learning_memory": ("brain.head.profile", "回顾学习记忆", "Read learning memory", .read),
        "weibei_update_learning_memory": ("brain.head.profile", "更新学习记忆", "Update learning memory", .other), "weibei_course_profile_update": ("person.text.rectangle", "更新课程档案", "Update course profile", .other),
        "delegate": ("person.2", "委派子任务", "Delegate task", .other), "weibei_visual_asset": ("photo", "查找视觉素材", "Find visual assets", .other),
        "weibei_course_retry_failed_pdf_pages": ("doc.text.viewfinder", "重新识别资料页面", "Retry page recognition", .other), "render_ui": ("rectangle.3.group", "生成互动内容", "Create interactive content", .other),
    ]
    static func symbol(for name: String) -> String { catalog[name]?.icon ?? "puzzlepiece.extension" }
}

struct AgentActivityRevealTiming {
    static let connectorDuration: TimeInterval = 0.48
    let progress, connector, content: Double

    init(start: Date?, now: Date, reduceMotion: Bool) {
        let (age, ease) = (start.map { max(0, now.timeIntervalSince($0)) }, WeiBeiMotionTokens.easeOut)
        if let age, !reduceMotion {
            (progress, connector) = (ease.progress(age / WeiBeiMotionTokens.durationLgExit), ease.progress(age / Self.connectorDuration))
            content = min(1, max(0, (connector - 0.22) / 0.78))
        } else {
            (progress, connector, content) = (1, 1, age.map { ease.progress($0 / WeiBeiMotionTokens.durationSmExit) } ?? 1)
        }
    }
}

struct AgentToolActivityGroup: View {
    @EnvironmentObject private var store: WorkspaceStore
    @Environment(\.weibeiReduceMotion) private var reduceMotion
    let message: AgentMessage
    var autoOpen: Bool? = nil, arrivals: [String: Date] = [:]
    @State private var ui = (userExpanded: nil as Bool?, detailsOpening: false, detailIDs: Set<String>(), revealing: false, shimmerEpoch: Date())

    private var running: Bool { message.completionState == .generating && message.toolActivities.contains { $0.state == .running } }
    private var expanded: Bool { ui.userExpanded ?? autoOpen ?? running }
    private var failedCount: Int { message.toolActivities.count { $0.state == .failed } }
    private var heading: String {
        if running, let cur = message.toolActivities.last(where: { $0.state == .running }) {
            if cur.name == "$web_search" { return store.ui("正在搜索网页", "Searching the web") }
            guard let item = AgentActivityIcon.catalog[cur.name] else { return store.ui("正在处理", "Working") }
            return store.ui("正在" + item.zh, item.en + "…")
        }
        let failed = failedCount
        if failed == 1, message.toolActivities.contains(where: { $0.name == "weibei_course_read" && $0.state == .failed }) {
            return store.ui("未能读取资料", "Couldn’t read the material")
        }
        if failed > 0 {
            return store.ui("有 \(failed) 项操作未完成", failed == 1 ? "One action failed" : "\(failed) actions failed")
        }
        let read = message.toolActivities.contains { AgentActivityIcon.catalog[$0.name]?.kind == .read }
        return read ? store.ui("查阅过程", "Reading activity") : store.ui("操作记录", "Activity")
    }

    private var disclosure: some View {
        let headingText = heading
        return Button { ui.userExpanded = !expanded } label: {
            HStack(spacing: 2) {
                Image(systemName: "chevron.right").font(.system(size: 10, weight: .regular)).rotationEffect(.degrees(expanded ? 90 : 0)).frame(width: 16)
                Text(headingText).lineLimit(1).overlay {
                    if running && !reduceMotion {
                        TimelineView(.animation(minimumInterval: 1.0 / 30)) { tick in
                            GeometryReader { geo in
                                let phase = tick.date.timeIntervalSince(ui.shimmerEpoch).truncatingRemainder(dividingBy: 3.4) / 3.4
                                LinearGradient(colors: [.clear, WeiBeiTheme.ink.opacity(0.8), .clear], startPoint: .leading, endPoint: .trailing)
                                    .frame(width: geo.size.width * 0.72).offset(x: geo.size.width * (phase * 1.72 - 0.72))
                            }
                        }.mask(Text(headingText).lineLimit(1)).allowsHitTesting(false).accessibilityHidden(true)
                    }
                }.transaction { $0.animation = nil }
            }.frame(minHeight: 26, alignment: .leading).contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityValue(expanded ? store.ui("已展开", "Expanded") : store.ui("已折叠", "Collapsed"))
        .accessibilityIdentifier("chat-activity-toggle")
        .help(expanded ? store.ui("收起详情", "Hide details") : store.ui("展开详情", "Show details"))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if message.sources.isEmpty {
                disclosure
            } else if running || failedCount > 0 {
                disclosure
                AgentReplySourceTags(sources: message.sources)
            } else {
                HStack(spacing: 6) {
                    AgentReplySourceTags(sources: message.sources)
                    disclosure.fixedSize()
                }
            }
            AgentActivityRevealLayout(progress: expanded ? 1 : 0) {
                TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !ui.revealing)) { tick in
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(message.toolActivities.enumerated()), id: \.element.id) { idx, activity in
                            let timing = AgentActivityRevealTiming(start: arrivals[activity.id], now: tick.date, reduceMotion: reduceMotion)
                            let next = message.toolActivities.dropFirst(idx + 1).first.map { AgentActivityRevealTiming(start: arrivals[$0.id], now: tick.date, reduceMotion: reduceMotion).connector } ?? 0
                            AgentActivityRevealLayout(progress: timing.progress) { activityRow(activity, timing: timing, continuation: next) }.clipped()
                        }
                    }.padding(.vertical, 2)
                }
            }
            .clipped().transaction { if reduceMotion { $0.animation = nil } }
            .opacity(expanded ? 1 : 0).weiBeiFadeWhenReducingMotion(expanded).allowsHitTesting(expanded).accessibilityHidden(!expanded)
        }
        .weiBeiText(12).foregroundStyle(WeiBeiTheme.secondaryInk).frame(maxWidth: .infinity, alignment: .leading)
        .animation(reduceMotion ? nil : WeiBeiMotion.visibility(expanded), value: expanded)
        .animation(reduceMotion ? nil : WeiBeiMotion.visibility(ui.detailsOpening), value: ui.detailIDs)
        .task(id: arrivals.values.max()) {
            let remaining = arrivals.values.max().map { $0.addingTimeInterval(reduceMotion ? WeiBeiMotionTokens.durationSmExit : AgentActivityRevealTiming.connectorDuration).timeIntervalSinceNow } ?? 0
            ui.revealing = remaining > 0
            if remaining > 0 { try? await Task.sleep(nanoseconds: UInt64(remaining * 1_000_000_000)) }
            ui.revealing = false
        }
    }

    private func activityRow(_ activity: AgentToolActivity, timing: AgentActivityRevealTiming, continuation: Double) -> some View {
        let open = ui.detailIDs.contains(activity.id), dy = reduceMotion ? 0 : 4 * (1 - timing.content)
        let hasDetails = !(activity.detail ?? "").isEmpty || !(activity.resultSummary ?? "").isEmpty || !(activity.sourceURLs ?? []).isEmpty
        return VStack(alignment: .leading, spacing: 0) {
            Button {
                ui.detailsOpening = !open
                if ui.detailsOpening { ui.detailIDs.insert(activity.id) } else { ui.detailIDs.remove(activity.id) }
            } label: {
                HStack(spacing: 8) {
                    Text(title(activity.name)).lineLimit(1).fixedSize()
                    if !open, let detail = activity.detail, !detail.isEmpty {
                        Text(detail.replacingOccurrences(of: "\n", with: " ")).lineLimit(1).truncationMode(.tail).foregroundStyle(WeiBeiTheme.secondaryInk.opacity(0.75))
                    } else if activity.state == .running && running {
                        ProgressView().controlSize(.mini)
                        Text(store.ui("进行中", "In progress")).foregroundStyle(WeiBeiTheme.secondaryInk.opacity(0.75))
                    }
                    if activity.state == .failed { Image(systemName: "exclamationmark.circle").foregroundStyle(WeiBeiTheme.failure) }
                    else if activity.state == .cancelled { Text(store.ui("已取消", "Cancelled")) }
                    if hasDetails { Image(systemName: "chevron.right").font(.system(size: 8)).rotationEffect(.degrees(open ? 90 : 0)) }
                }.frame(height: 32, alignment: .leading).contentShape(Rectangle())
            }
            .buttonStyle(.plain).disabled(!hasDetails).accessibilityLabel(title(activity.name))
            .accessibilityValue(activity.state == .failed ? store.ui("失败", "Failed") : activity.state == .cancelled ? store.ui("已取消", "Cancelled") : activity.state == .running ? (running ? store.ui("进行中", "Running") : store.ui("已中断", "Interrupted")) : store.ui("已完成", "Completed"))
            if open { details(activity).padding(.bottom, 10) }
        }
        .opacity(timing.content).offset(y: dy).padding(.leading, 56)
        .overlay(alignment: .leading) {
            GeometryReader { geo in
                AgentActivityRail(progress: timing.connector, continuation: continuation)
                    .stroke(WeiBeiTheme.secondaryInk.opacity(0.24), style: StrokeStyle(lineWidth: 1, lineCap: .round, lineJoin: .round))
                    .frame(width: 48, height: geo.size.height)
                Image(systemName: AgentActivityIcon.symbol(for: activity.name)).font(.system(size: 14, weight: .regular))
                    .foregroundStyle(activity.state == .failed ? WeiBeiTheme.failure : WeiBeiTheme.secondaryInk)
                    .frame(width: 16, height: 16).offset(x: 32, y: 8 + dy).opacity(timing.content)
            }.allowsHitTesting(false).accessibilityHidden(true)
        }.fixedSize(horizontal: false, vertical: true)
    }

    private func details(_ activity: AgentToolActivity) -> some View {
        let urls: [(String, URL)] = Set(activity.sourceURLs ?? []).sorted().compactMap { raw in
            URL(string: raw).flatMap { ["http", "https"].contains($0.scheme?.lowercased() ?? "") ? (raw, $0) : nil }
        }
        return VStack(alignment: .leading, spacing: 8) {
            if let detail = activity.detail, !detail.isEmpty { Text(detail).textSelection(.enabled) }
            if let result = activity.resultSummary, !result.isEmpty { Text(result).textSelection(.enabled) }
            else if activity.state == .failed { Text(store.ui("未能完成", "Could not complete")) }
            else if activity.state == .running && !running { Text(store.ui("已中断", "Interrupted")) }
            if !urls.isEmpty {
                DisclosureGroup(store.ui("\(urls.count) 个来源", "\(urls.count) sources")) {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(urls, id: \.0) { raw, url in
                                Link(destination: url) { Text((url.host ?? "") + url.path).lineLimit(2).multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading) }.buttonStyle(.plain).help(raw)
                            }
                        }.padding(.vertical, 6)
                    }.frame(height: min(CGFloat(urls.count) * 38, 180))
                }
            }
        }.fixedSize(horizontal: false, vertical: true)
    }

    private func title(_ name: String) -> String { AgentActivityIcon.catalog[name].map { store.ui($0.zh, $0.en) } ?? store.ui("正在处理", "Working") }
}

private struct AgentActivityRail: Shape {
    var progress, continuation: Double
    func path(in rect: CGRect) -> Path {
        var result = Path { p in
            p.addLines([CGPoint(x: 12.5, y: 0), CGPoint(x: 12.5, y: 10)])
            p.addQuadCurve(to: CGPoint(x: 18.5, y: 16), control: CGPoint(x: 12.5, y: 16))
            p.addLine(to: CGPoint(x: 28, y: 16))
        }.trimmedPath(from: 0, to: progress)
        if continuation > 0 { result.addLines([CGPoint(x: 12.5, y: 10), CGPoint(x: 12.5, y: 10 + max(0, rect.height - 10) * continuation)]) }
        return result
    }
}

/// Size changes propagate to the native collection while children stay anchored.
private struct AgentActivityRevealLayout: Layout {
    var progress: CGFloat
    var animatableData: CGFloat { get { progress } set { progress = newValue } }
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let size = subviews.first?.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil)) ?? .zero
        return CGSize(width: size.width, height: size.height * progress)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) { subviews.first?.place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(width: bounds.width, height: nil)) }
}
