import SwiftUI
import WeiBeiCore

struct CourseRelationPaperView: View {
    @EnvironmentObject private var store: WorkspaceStore
    @Binding var lens: CourseRelationLens
    let search: String
    @Binding var selectedNoteID: String?
    @Binding var selectedMaterialID: String?
    let isCompact: Bool
    var allowsWorkspaceScopes: Bool = true

    @State private var scope: CourseRelationPaperScope?
    @State private var hoveredNodeID: String?
    @State private var dropTargetNoteID: String?
    @State private var zoomScale: CGFloat = 1
    @State private var zoomGestureStartScale: CGFloat?
    @State private var fitScrollRequest = 0
    @State private var visiblePages = 1
    private var pageSize: Int { isCompact ? 36 : 72 }
    @State private var layoutCache = GraphPaperLayoutCache()

    private static let minZoom: CGFloat = 0.2
    private static let maxZoom: CGFloat = 1.6
    private static let paperOriginID = "course-relation-paper-origin"

    private func hasCourse(_ id: UUID) -> Bool { store.courses.contains { $0.id == id } }
    private func clampedZoom(_ scale: CGFloat) -> CGFloat { min(Self.maxZoom, max(Self.minZoom, scale)) }
    private func itemCountDetail(materials m: Int, notes n: Int) -> String { store.ui("文稿 \(m) · 笔记 \(n)", "\(m) materials · \(n) notes") }

    private var defaultScope: CourseRelationPaperScope {
        store.courseWorkspaceCourseID.flatMap { hasCourse($0) ? .course($0) : nil } ?? .all
    }

    private var effectiveScope: CourseRelationPaperScope {
        if !allowsWorkspaceScopes, let id = store.courseWorkspaceCourseID, hasCourse(id) { return .course(id) }
        let candidate = scope ?? defaultScope
        if case .course(let id) = candidate, !hasCourse(id) { return defaultScope }
        return candidate
    }

    private var scopedItems: (materials: [StudyItem], notes: [StudyItem]) {
        switch effectiveScope {
        case .course(let id): (store.courseMaterials(in: id), store.courseNotes(in: id))
        case .all, .unlinked: (store.courseMaterials, store.courseNotebookItems)
        case .unassigned: (store.unassignedCourseMaterials, store.unassignedCourseNotes)
        }
    }

    private func buildGraphModel() -> CourseRelationGraphModel {
        let courseTitles = Dictionary(uniqueKeysWithValues: store.courses.map { ($0.id, $0.title) })
        let courseOrder = store.courses.map(\.id), (materials, notes) = scopedItems
        return CourseRelationGraphModel(
            materials: materials.map { graphItem(for: $0, kind: .material, courseOrder: courseOrder, courseTitles: courseTitles) },
            notes: notes.map { graphItem(for: $0, kind: .note, courseOrder: courseOrder, courseTitles: courseTitles) },
            links: store.noteSourceLinks, query: search, selectedNoteID: selectedNoteID, selectedMaterialID: selectedMaterialID,
            showsOnlyUnlinked: effectiveScope == .unlinked, maxVisibleNodes: visiblePages * pageSize
        )
    }

    var body: some View {
        let model = buildGraphModel(), focusID = model.focusNodeID(hoveredNodeID: hoveredNodeID), fixedAccent = scopedCourseAccent
        VStack(spacing: 0) {
            if isCompact && allowsWorkspaceScopes {
                HStack {
                    Spacer(minLength: 0)
                    scopeMenu
                }
                .padding(.horizontal, 16).frame(height: 40)
                .weibeiEtchedBackground(fill: WeiBeiTheme.paperRaised.opacity(0.22), stroke: WeiBeiTheme.hairline.opacity(0.24), cornerRadius: 8)
                CourseHairline()
            }
            GeometryReader { proxy in
                let showRail = allowsWorkspaceScopes && !isCompact && proxy.size.width >= 760
                HStack(spacing: 0) {
                    if showRail {
                        courseScopeRail
                        CourseHairline(axis: .vertical)
                    }
                    Group {
                        if isCompact || proxy.size.width < 660 {
                            compactPaper(model: model, focusID: focusID, fixedAccent: fixedAccent)
                        } else {
                            graphPaper(model: model, focusID: focusID, fixedAccent: fixedAccent,
                                       availableSize: CGSize(width: showRail ? max(320, proxy.size.width - 212) : proxy.size.width, height: proxy.size.height))
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .background(WeiBeiTheme.paper.opacity(0.94))
        .animation(WeiBeiMotion.hover, value: hoveredNodeID).animation(WeiBeiMotion.layout, value: effectiveScope.id)
        .onChange(of: effectiveScope.id) { _, _ in visiblePages = 1 }
        .onChange(of: search) { _, _ in visiblePages = 1 }
        .onAppear { if scope == nil { scope = defaultScope } }
        .onChange(of: store.courseWorkspaceCourseID) { _, newID in
            guard let newID, hasCourse(newID) else { return }
            if !allowsWorkspaceScopes { scope = .course(newID) }
            else if case .course = effectiveScope { scope = .course(newID) }
        }
    }

    private var workspaceScopeRows: [(scope: CourseRelationPaperScope, detail: String, accent: Color)] {
        [
            (.all, store.ui("整个工作台", "Whole workspace"), WeiBeiTheme.secondaryInk),
            (.unassigned, itemCountDetail(materials: store.unassignedCourseMaterials.count, notes: store.unassignedCourseNotes.count), WeiBeiTheme.tertiaryInk),
            (.unlinked, store.ui("尚未互相关联的项", "Items without links"), WeiBeiTheme.accent.opacity(0.72)),
        ]
    }

    private var courseScopeRail: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 4) {
                Text(store.ui("按课程", "By course")).weiBeiText(11, weight: .semibold).foregroundStyle(WeiBeiTheme.tertiaryInk)
                    .padding(.horizontal, 12).padding(.top, 14).padding(.bottom, 6)
                ForEach(store.courses) { course in
                    courseScopeRow(title: course.title, detail: itemCountDetail(materials: store.courseMaterials(in: course.id).count, notes: store.courseNotes(in: course.id).count),
                                   accent: courseWorkspaceAccent(colorIndex: course.colorIndex), selected: effectiveScope == .course(course.id)) {
                        setScope(.course(course.id))
                    }
                }
                if !store.courses.isEmpty { CourseHairline().padding(.vertical, 8).padding(.horizontal, 12) }
                ForEach(workspaceScopeRows, id: \.scope.id) { entry in
                    courseScopeRow(title: scopeTitle(entry.scope), detail: entry.detail, accent: entry.accent, selected: effectiveScope == entry.scope) { setScope(entry.scope) }
                }
            }
            .padding(.bottom, 16)
        }
        .frame(width: 212).frame(maxHeight: .infinity)
        .weibeiEtchedBackground(fill: WeiBeiTheme.paperRaised.opacity(0.22), stroke: WeiBeiTheme.hairline.opacity(0.24), cornerRadius: 8)
    }

    private func courseScopeRow(title: String, detail: String, accent: Color, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Capsule().fill(accent).frame(width: 3, height: selected ? 28 : 18).opacity(selected ? 1 : 0.55)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).weiBeiText(12.5, weight: selected ? .semibold : .medium).foregroundStyle(WeiBeiTheme.ink).lineLimit(1)
                    Text(detail).weiBeiText(10.5).foregroundStyle(WeiBeiTheme.secondaryInk).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12).padding(.vertical, 8).frame(maxWidth: .infinity, alignment: .leading)
            .background(selected ? WeiBeiTheme.accentSoft.opacity(0.36) : Color.clear).contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var scopeMenu: some View {
        Menu {
            ForEach([CourseRelationPaperScope.all, .unassigned, .unlinked], id: \.id) { s in Button(scopeTitle(s)) { setScope(s) } }
            Divider()
            ForEach(store.courses) { course in Button(course.title) { setScope(.course(course.id)) } }
        } label: {
            HStack(spacing: 6) {
                Text(scopeTitle(effectiveScope)).weiBeiText(12, weight: .semibold).lineLimit(1)
                Image(systemName: "chevron.down").weiBeiText(9, weight: .bold)
            }
            .foregroundStyle(WeiBeiTheme.ink).padding(.horizontal, 10).frame(height: 28)
            .weibeiEtchedCapsuleBackground(fill: WeiBeiTheme.paperInset.opacity(0.34), stroke: WeiBeiTheme.hairline.opacity(0.3))
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
    }

    private func graphPaper(model: CourseRelationGraphModel, focusID: String?, fixedAccent: Color?, availableSize: CGSize) -> some View {
        let paperSize = model.paperSize(forWidth: availableSize.width, compact: false)
        let cached = layoutCache.resolve(model: model, paperSize: paperSize), layout = cached.layout
        let edgeAccents = fixedAccent == nil ? buildEdgeAccents(for: layout.edges) : [:]
        return ZStack(alignment: .topTrailing) {
            ScrollViewReader { scrollProxy in
                ScrollView([.vertical, .horizontal]) {
                    ZStack(alignment: .topLeading) {
                        paperBackground(size: paperSize)
                        Canvas { context, _ in
                            let roundStroke: (CGFloat) -> StrokeStyle = { StrokeStyle(lineWidth: $0, lineCap: .round, lineJoin: .round) }
                            var focused: [(CourseRelationPlacedEdge, Path, Color, CourseRelationGraphProminence, EdgeStyle)] = []
                            var normal: [(CourseRelationPlacedEdge, Path, Color, CourseRelationGraphProminence, EdgeStyle)] = []
                            normal.reserveCapacity(layout.edges.count)
                            for placed in layout.edges {
                                let p = model.edgeProminence(placed.edge, focusNodeID: focusID)
                                let path = cached.pathsByEdgeID[placed.edge.id] ?? GraphPaperLayoutCache.edgePath(for: placed)
                                let accent = fixedAccent ?? edgeAccents[placed.edge.id] ?? WeiBeiTheme.secondaryInk
                                let style = Self.edgeStyle(p, count: placed.edge.count)
                                context.stroke(path, with: .color(accent.opacity(style.hazeOpacity)), style: roundStroke(style.width + style.hazeWidth))
                                if p == .focused || p == .related { focused.append((placed, path, accent, p, style)) } else { normal.append((placed, path, accent, p, style)) }
                            }
                            for group in [normal, focused] {
                                for (placed, path, accent, p, style) in group {
                                    let color = accent.opacity(style.strokeOpacity)
                                    let grad = Gradient(stops: [.init(color: color.opacity(0.76), location: 0), .init(color: color, location: 0.42), .init(color: color.opacity(0.82), location: 1)])
                                    context.stroke(path, with: .linearGradient(grad, startPoint: placed.from, endPoint: placed.to), style: roundStroke(style.width))
                                    if p == .focused || p == .related {
                                        context.stroke(path, with: .color(WeiBeiTheme.paper.opacity(p == .focused ? 0.34 : 0.20)), style: roundStroke(p == .focused ? 1.4 : 0.8))
                                    }
                                }
                            }
                        }
                        .frame(width: paperSize.width, height: paperSize.height).allowsHitTesting(false)
                        paperColumnMark(store.ui("课程资料", "MATERIALS")).position(x: min(max(150, paperSize.width * 0.28), paperSize.width * 0.42), y: 38)
                        paperColumnMark(store.ui("课程笔记", "NOTES")).position(x: max(min(paperSize.width - 150, paperSize.width * 0.72), paperSize.width * 0.58), y: 38)
                        ForEach(layout.nodes) { placed in
                            paperNode(placed.node, model: model, focusID: focusID, fixedAccent: fixedAccent)
                                .frame(width: placed.frame.width, height: placed.frame.height).position(x: placed.frame.midX, y: placed.frame.midY)
                        }
                        if model.hiddenNodeCount > 0 { hiddenCountBadge(model.hiddenNodeCount).position(x: paperSize.width / 2, y: paperSize.height - 42) }
                        if !model.hasContent {
                            CourseEmptyState(title: store.ui("没有匹配内容", "No matching content"),
                                             detail: store.ui("换个筛选或搜索词，再看看这张关系纸面。", "Try another scope or search query."),
                                             systemImage: "point.3.connected.trianglepath.dotted")
                                .frame(width: min(420, paperSize.width - 80), height: 260).position(x: paperSize.width / 2, y: paperSize.height / 2)
                        }
                    }
                    .frame(width: paperSize.width, height: paperSize.height).scaleEffect(zoomScale, anchor: .topLeading)
                    .frame(width: paperSize.width * zoomScale, height: paperSize.height * zoomScale, alignment: .topLeading).id(Self.paperOriginID)
                }
                .simultaneousGesture(MagnificationGesture().onChanged { mag in
                    let start = zoomGestureStartScale ?? zoomScale
                    zoomGestureStartScale = start
                    zoomScale = clampedZoom(start * mag)
                }.onEnded { _ in
                    (zoomScale, zoomGestureStartScale) = (clampedZoom(zoomScale), nil)
                })
                .onChange(of: fitScrollRequest) { _, _ in
                    DispatchQueue.main.async { withAnimation(WeiBeiMotion.layout) { scrollProxy.scrollTo(Self.paperOriginID, anchor: .topLeading) } }
                }
            }
            zoomControls(paperSize: paperSize, availableSize: availableSize).padding(14)
        }
    }

    private func zoomControls(paperSize: CGSize, availableSize: CGSize) -> some View {
        let percent = Int((zoomScale * 100).rounded()), shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        let sep = Rectangle().fill(WeiBeiTheme.hairline.opacity(0.64)).frame(width: 1, height: 15)
        return HStack(spacing: 0) {
            zoomStepButton("minus", delta: -0.1, disabled: zoomScale <= Self.minZoom + 0.001, help: store.ui("缩小画布", "Zoom out"))
            sep
            Text("\(percent)%").weiBeiText(10.5, weight: .semibold, design: .monospaced).foregroundStyle(WeiBeiTheme.secondaryInk)
                .frame(width: 48, height: 28).accessibilityLabel(store.ui("当前缩放 \(percent)%", "Current zoom \(percent) percent"))
            sep
            zoomStepButton("plus", delta: 0.1, disabled: zoomScale >= Self.maxZoom - 0.001, help: store.ui("放大画布", "Zoom in"))
            sep
            Button {
                setZoomScale(min(max(1, availableSize.width - 32) / max(1, paperSize.width), max(1, availableSize.height - 32) / max(1, paperSize.height)))
                fitScrollRequest += 1
            } label: {
                Label(store.ui("适合", "Fit"), systemImage: "arrow.up.left.and.arrow.down.right").weiBeiText(10.5, weight: .semibold).padding(.horizontal, 9).frame(height: 28)
            }
            .buttonStyle(.plain).help(store.ui("完整显示关系画布", "Fit the relationship canvas"))
        }
        .foregroundStyle(WeiBeiTheme.ink).background(WeiBeiTheme.paper.opacity(0.94), in: shape)
        .overlay(shape.stroke(WeiBeiTheme.hairline.opacity(0.74), lineWidth: 1)).shadow(color: WeiBeiTheme.ink.opacity(0.055), radius: 8, y: 3)
    }

    private func zoomStepButton(_ symbol: String, delta: CGFloat, disabled: Bool, help: String) -> some View {
        Button { setZoomScale(zoomScale + delta) } label: { Image(systemName: symbol).weiBeiText(10.5, weight: .bold).frame(width: 30, height: 28) }
            .buttonStyle(.plain).disabled(disabled).help(help)
    }

    private func setZoomScale(_ scale: CGFloat) { withAnimation(WeiBeiMotion.layout) { zoomScale = clampedZoom(scale) } }

    private func compactPaper(model: CourseRelationGraphModel, focusID: String?, fixedAccent: Color?) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if !model.hasContent {
                    CourseEmptyState(title: store.ui("没有匹配关系", "No matching relations"),
                                     detail: store.ui("换个搜索词，或切到全部关系查看。", "Try another query or switch to all relations."),
                                     systemImage: "point.3.connected.trianglepath.dotted").frame(maxWidth: .infinity, minHeight: 320)
                } else {
                    ForEach([(store.ui("资料", "Materials"), model.materials), (store.ui("笔记", "Notes"), model.notes)], id: \.0) { title, nodes in
                        VStack(alignment: .leading, spacing: 10) {
                            Text(title).weiBeiText(12, weight: .semibold).foregroundStyle(WeiBeiTheme.secondaryInk).padding(.horizontal, 4)
                            VStack(spacing: 8) {
                                ForEach(nodes) { node in paperNode(node, model: model, focusID: focusID, fixedAccent: fixedAccent).frame(maxWidth: .infinity, minHeight: 56) }
                            }
                        }
                    }
                    if model.hiddenNodeCount > 0 { hiddenCountBadge(model.hiddenNodeCount).frame(maxWidth: .infinity) }
                }
            }
            .padding(18)
        }
        .weibeiEtchedBackground(fill: WeiBeiTheme.paperRaised.opacity(0.18), stroke: WeiBeiTheme.hairline.opacity(0.22), cornerRadius: 8)
    }

    private func paperNode(_ node: CourseRelationGraphNode, model: CourseRelationGraphModel, focusID: String?, fixedAccent: Color?) -> some View {
        let base = CourseRelationPaperNodeView(
            node: node, prominence: model.nodeProminence(node, focusNodeID: focusID),
            accent: fixedAccent ?? nodeAccent(for: node), connectionState: connectionState(for: node, model: model),
            isDropTarget: node.kind == .note && dropTargetNoteID == node.itemID,
            select: { select(node) }, open: { open(node) }, connect: { handleConnectionTap(node) },
            hover: { hoveredNodeID = $0 ? node.id : (hoveredNodeID == node.id ? nil : hoveredNodeID) }
        )
        .contextMenu { relationMenu(for: node) }
        return Group {
            if node.kind == .note {
                base.dropDestination(for: WeiBeiWorkspaceDrag.self, action: { values, _ in
                    guard let materialID = values.compactMap({ if case .relationMaterial(let id) = $0 { return id } else { return nil } }).first else { return false }
                    addLink(materialID: materialID, noteID: node.itemID)
                    return true
                }, isTargeted: { dropTargetNoteID = $0 ? node.itemID : nil })
            } else { base }
        }
    }

    @ViewBuilder
    private func relationMenu(for node: CourseRelationGraphNode) -> some View {
        let isMaterial = node.kind == .material
        Button(isMaterial ? store.ui("打开文稿", "Open document") : store.ui("打开笔记", "Open note")) { open(node) }
        Divider()
        let linkedIDs = Set(isMaterial ? store.linkedNoteIDs(for: node.itemID) : store.linkedCourseSourceIDs(for: node.itemID))
        let linkedItems = (isMaterial ? store.courseNotebookItems : store.courseMaterials).filter { linkedIDs.contains($0.id) }
        if linkedItems.isEmpty {
            Text(store.ui("没有可删除关系", "No links to remove"))
        } else {
            Menu(isMaterial ? store.ui("删除已关联笔记", "Remove linked note") : store.ui("删除已关联资料", "Remove linked material")) {
                ForEach(linkedItems) { item in
                    Button(role: .destructive) { removeLink(noteID: isMaterial ? item.id : node.itemID, materialID: isMaterial ? node.itemID : item.id) } label: {
                        Text(store.displayTitle(for: item))
                    }
                }
            }
        }
    }

    private func paperColumnMark(_ title: String) -> some View {
        Text(title).font(WeiBeiTypography.englishBrandFont(size: 9.5, weight: .semibold)).tracking(1.2).foregroundStyle(WeiBeiTheme.tertiaryInk.opacity(0.72))
    }

    private func paperBackground(size: CGSize) -> some View {
        let washes: [(Color, UnitPoint, CGFloat)] = [
            (WeiBeiTheme.accentSoft.opacity(0.16), UnitPoint(x: 0.28, y: 0.16), 340),
            (WeiBeiTheme.paperInset.opacity(0.28), UnitPoint(x: 0.72, y: 0.52), 400),
            (WeiBeiTheme.secondaryInk.opacity(0.03), UnitPoint(x: 0.44, y: 0.78), 320),
        ]
        return ZStack(alignment: .bottom) {
            WeiBeiTheme.paperRaised.opacity(0.22)
            ForEach(Array(washes.enumerated()), id: \.offset) { _, w in RadialGradient(colors: [w.0, .clear], center: w.1, startRadius: 20, endRadius: w.2) }
            LinearGradient(colors: [.clear, WeiBeiTheme.paper.opacity(0.82)], startPoint: .top, endPoint: .bottom).frame(height: 150)
        }
        .frame(width: size.width, height: size.height)
    }

    private func hiddenCountBadge(_ count: Int) -> some View {
        Button { visiblePages += 1 } label: {
            Label(store.ui("继续显示 · 还剩 \(count) 项", "Show more · \(count) remaining"), systemImage: "chevron.down")
                .weiBeiText(12, weight: .medium).foregroundStyle(WeiBeiTheme.accent).padding(.horizontal, 12).frame(height: 30)
        }
            .buttonStyle(.plain).accessibilityIdentifier("course-relations-show-more")
            .background(WeiBeiTheme.paper.opacity(0.82), in: Capsule()).overlay(Capsule().stroke(WeiBeiTheme.hairline.opacity(0.72), lineWidth: 1))
    }

    private func graphItem(for item: StudyItem, kind: CourseRelationGraphItem.Kind, courseOrder: [UUID], courseTitles: [UUID: String]) -> CourseRelationGraphItem {
        let ids = Set(store.courseIDs(for: item.id))
        let titles = courseOrder.lazy.filter { ids.contains($0) }.prefix(2).compactMap { courseTitles[$0] }
        return CourseRelationGraphItem(
            itemID: item.id, kind: kind, title: store.displayTitle(for: item), subtitle: store.displaySubtitle(for: item),
            kindLabel: titles.isEmpty ? item.kind.label(language: store.interfaceLanguage) : titles.joined(separator: " / "),
            symbolName: kind == .note ? "note.text" : item.kind.systemImage
        )
    }

    private func scopeTitle(_ scope: CourseRelationPaperScope) -> String {
        switch scope {
        case .course(let id): store.courses.first(where: { $0.id == id })?.title ?? store.ui("当前课程", "Active course")
        case .all: store.ui("全部关系", "All relations")
        case .unassigned: store.ui("通用资料", "General materials")
        case .unlinked: store.ui("未建立关系", "Unlinked")
        }
    }

    private func setScope(_ next: CourseRelationPaperScope) {
        scope = next
        if case .course(let id) = next { store.selectCourseWorkspaceCourse(id) }
    }

    private func select(_ node: CourseRelationGraphNode) {
        let isMaterial = node.kind == .material
        (lens, selectedMaterialID, selectedNoteID) = (isMaterial ? .materials : .notes, isMaterial ? node.itemID : nil, isMaterial ? nil : node.itemID)
    }

    private func open(_ node: CourseRelationGraphNode) {
        select(node)
        let courseID: UUID? = if case .course(let id) = effectiveScope { id } else { nil }
        if node.kind == .material { store.openCourseMaterial(node.itemID, in: courseID) } else { store.openCourseNote(node.itemID, in: courseID) }
    }

    private var selectedAnchor: (itemID: String, kind: CourseRelationGraphItem.Kind)? {
        selectedMaterialID.map { ($0, .material) } ?? selectedNoteID.map { ($0, .note) }
    }

    private func connectionState(for node: CourseRelationGraphNode, model: CourseRelationGraphModel) -> CourseRelationConnectionState? {
        guard let anchor = selectedAnchor, anchor.kind != node.kind else { return nil }
        return model.connectedNodeIDsByNodeID["\(anchor.kind.rawValue):\(anchor.itemID)"]?.contains(node.id) == true ? .linked : .target
    }

    private func handleConnectionTap(_ node: CourseRelationGraphNode) {
        guard let anchor = selectedAnchor, anchor.kind != node.kind else { return }
        let isMat = anchor.kind == .material
        let materialID = isMat ? anchor.itemID : node.itemID, noteID = isMat ? node.itemID : anchor.itemID
        if store.linkedNoteIDs(for: materialID).contains(noteID) { removeLink(noteID: noteID, materialID: materialID) } else { addLink(materialID: materialID, noteID: noteID) }
        (selectedMaterialID, selectedNoteID) = (isMat ? anchor.itemID : nil, isMat ? nil : anchor.itemID)
    }

    private func addLink(materialID: String, noteID: String) {
        let (materials, notes) = scopedItems
        guard materials.contains(where: { $0.id == materialID }), notes.contains(where: { $0.id == noteID }) else { return }
        var linked = Set(store.linkedNoteIDs(for: materialID))
        if linked.insert(noteID).inserted { store.setLinkedNoteIDs(linked, for: materialID) }
    }

    private func removeLink(noteID: String, materialID: String) {
        var linked = Set(store.linkedCourseSourceIDs(for: noteID))
        linked.remove(materialID)
        store.setLinkedCourseSourceIDs(linked, for: noteID)
    }

    private var scopedCourseAccent: Color? {
        guard case .course(let id) = effectiveScope, let course = store.course(withID: id) else { return nil }
        return courseWorkspaceAccent(colorIndex: course.colorIndex)
    }

    private func nodeAccent(for node: CourseRelationGraphNode) -> Color {
        guard let id = store.courseIDs(for: node.itemID).first, let course = store.course(withID: id) else {
            return node.kind == .note ? WeiBeiTheme.accent : WeiBeiTheme.secondaryInk
        }
        return courseWorkspaceAccent(colorIndex: course.colorIndex)
    }

    private func buildEdgeAccents(for placedEdges: [CourseRelationPlacedEdge]) -> [String: Color] {
        let accents = Dictionary(uniqueKeysWithValues: store.courses.map { ($0.id, courseWorkspaceAccent(colorIndex: $0.colorIndex)) })
        let order = store.courses.map(\.id)
        var itemCourses: [String: Set<UUID>] = [:]
        func courseSet(_ id: String) -> Set<UUID> {
            if let existing = itemCourses[id] { return existing }
            let computed = Set(store.courseIDs(for: id))
            itemCourses[id] = computed
            return computed
        }
        return Dictionary(uniqueKeysWithValues: placedEdges.map { placed in
            let m = courseSet(placed.edge.materialID), shared = m.intersection(courseSet(placed.edge.noteID))
            let cid = order.first(where: { shared.contains($0) }) ?? order.first(where: { m.contains($0) })
            return (placed.edge.id, cid.flatMap { accents[$0] } ?? WeiBeiTheme.secondaryInk)
        })
    }

    private typealias EdgeStyle = (strokeOpacity: Double, hazeOpacity: Double, width: CGFloat, hazeWidth: CGFloat)

    private static func edgeStyle(_ p: CourseRelationGraphProminence, count: Int) -> EdgeStyle {
        let extra = CGFloat(min(1, max(0, count - 1))) * 0.35
        return switch p {
        case .focused: (0.62, 0.060, 2.0 + extra, 5)
        case .related: (0.38, 0.042, 1.5 + extra, 3.5)
        case .normal: (0.15, 0.026, 1.15 + extra, 2.5)
        case .mist: (0.028, 0.010, 0.7, 1.5)
        }
    }
}

private final class GraphPaperLayoutCache {
    struct Entry {
        let model: CourseRelationGraphModel
        let paperSize: CGSize
        let layout: CourseRelationGraphLayout
        let pathsByEdgeID: [String: Path]
    }
    private var cached: Entry?

    func resolve(model: CourseRelationGraphModel, paperSize: CGSize) -> Entry {
        if let cached, cached.paperSize == paperSize, cached.model == model { return cached }
        let layout = model.layout(in: paperSize)
        let entry = Entry(model: model, paperSize: paperSize, layout: layout,
                          pathsByEdgeID: Dictionary(uniqueKeysWithValues: layout.edges.map { ($0.edge.id, Self.edgePath(for: $0)) }))
        cached = entry
        return entry
    }

    static func edgePath(for placedEdge: CourseRelationPlacedEdge) -> Path {
        let from = placedEdge.from, to = placedEdge.to, dx = max(1, to.x - from.x)
        let mid = CGPoint(x: from.x + dx * 0.5, y: (from.y + to.y) * 0.5 + min(16, max(-16, (to.y - from.y) * 0.035)))
        let dep = min(dx * 0.28, 44), waist = min(dx * 0.10, 28)
        var path = Path()
        path.move(to: from)
        path.addCurve(to: mid, control1: CGPoint(x: from.x + dep, y: from.y), control2: CGPoint(x: mid.x - waist, y: mid.y))
        path.addCurve(to: to, control1: CGPoint(x: mid.x + waist, y: mid.y), control2: CGPoint(x: to.x - dep, y: to.y))
        return path
    }
}

private enum CourseRelationConnectionState: Equatable { case target, linked }

private struct CourseRelationPaperNodeView: View {
    @EnvironmentObject private var store: WorkspaceStore
    let node: CourseRelationGraphNode
    let prominence: CourseRelationGraphProminence
    let accent: Color
    let connectionState: CourseRelationConnectionState?
    let isDropTarget: Bool
    let select: () -> Void
    let open: () -> Void
    let connect: () -> Void
    let hover: (Bool) -> Void
    @State private var lastClickAt: Date?

    var body: some View {
        let style = visualStyle
        HStack(spacing: 8) {
            if node.kind == .note, let connectionState { connectionButton(connectionState) }
            Capsule().fill(style.marker).frame(width: prominence == .focused ? 3 : 2, height: 22)
            HStack(spacing: 9) {
                Image(systemName: node.item.symbolName).weiBeiText(14, weight: .semibold)
                    .foregroundStyle(prominence == .mist ? WeiBeiTheme.tertiaryInk : accent).frame(width: 18)
                VStack(alignment: .leading, spacing: 2) {
                    Text(node.item.title).weiBeiText(13, weight: .semibold).foregroundStyle(WeiBeiTheme.ink).lineLimit(1)
                    Text("\(node.item.kindLabel) · \(node.relationCount)").weiBeiText(10.5).foregroundStyle(WeiBeiTheme.secondaryInk).lineLimit(1)
                }
                Spacer(minLength: 6)
            }
            .contentShape(Rectangle())
            if node.kind == .material, let connectionState { connectionButton(connectionState) }
        }
        .padding(.horizontal, 8).frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(Rectangle())
        .opacity(style.opacity).background(style.bg, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(alignment: .bottomLeading) {
            Rectangle().fill(style.underline).frame(width: prominence == .focused ? 76 : 42, height: isDropTarget ? 2 : 1).padding(.leading, 12)
        }
        .onHover(perform: hover)
        .onTapGesture {
            let now = Date()
            if let lastClickAt, now.timeIntervalSince(lastClickAt) < 0.35 {
                self.lastClickAt = nil
                open()
            } else {
                lastClickAt = now
                select()
            }
        }
    }

    private func connectionButton(_ state: CourseRelationConnectionState) -> some View {
        let linked = state == .linked, label = linked ? store.ui("去掉关联", "Remove link") : store.ui("建立关联", "Add link")
        return Button(action: connect) {
            Image(systemName: linked ? "minus" : "plus").weiBeiText(10.5, weight: .bold)
                .foregroundStyle(linked ? WeiBeiTheme.secondaryInk : accent).frame(width: 24, height: 24)
                .background(linked ? WeiBeiTheme.paperInset.opacity(0.42) : accent.opacity(0.13), in: Circle())
                .overlay(Circle().stroke(linked ? WeiBeiTheme.hairline.opacity(0.78) : accent.opacity(0.62), lineWidth: 1))
                .contentShape(Circle())
        }
        .buttonStyle(.plain).accessibilityLabel("\(node.item.title)：\(label)").help(label)
    }

    private var visualStyle: (bg: Color, marker: Color, underline: Color, opacity: Double) {
        let base: (Color, Color, Color, Double) = switch prominence {
        case .focused: (accent.opacity(0.080), WeiBeiTheme.secondaryInk.opacity(0.58), accent.opacity(0.54), 1)
        case .related: (accent.opacity(0.042), WeiBeiTheme.hairline.opacity(0.78), accent.opacity(0.26), 0.92)
        case .normal: (WeiBeiTheme.paperRaised.opacity(0.10), WeiBeiTheme.hairline.opacity(0.62), WeiBeiTheme.hairline.opacity(0.48), 0.82)
        case .mist: (.clear, WeiBeiTheme.hairline.opacity(0.20), WeiBeiTheme.hairline.opacity(0.12), 0.28)
        }
        let opacity = connectionState == .target ? 0.90 : base.3
        if isDropTarget { return (accent.opacity(0.14), WeiBeiTheme.secondaryInk.opacity(0.72), accent.opacity(0.82), opacity) }
        if connectionState == .target { return (accent.opacity(0.055), WeiBeiTheme.hairline.opacity(0.72), accent.opacity(0.30), opacity) }
        return base
    }
}
