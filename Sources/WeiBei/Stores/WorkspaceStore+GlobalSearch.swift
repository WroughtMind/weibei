import Foundation
import WeiBeiCore

enum CourseSearchAvailability {
    static func decide(countedItemIDs: [String], states: [String: CourseDocumentIndexAvailability]) -> CourseDocumentIndexAvailability {
        if countedItemIDs.contains(where: { states[$0] == nil || states[$0] == .unavailable }) { return .unavailable }
        return countedItemIDs.contains(where: { states[$0] == .indexing }) ? .indexing : .ready
    }
}

struct GlobalSearchHit: Identifiable, Sendable {
    let courseID: UUID?
    let courseTitle: String
    let isCurrentCourse: Bool
    let result: CourseHomeSearchResult
    var id: String { "\(courseID?.uuidString ?? "none")/\(result.id)" }
}

struct GlobalSearchOutcome: Sendable {
    let hits: [GlobalSearchHit]
    let availability: CourseDocumentIndexAvailability
}

extension WorkspaceStore {
    func searchAllCourses(currentCourseID: UUID?, query rawQuery: String, resultLimit: Int = 100) async -> GlobalSearchOutcome {
        let query = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return GlobalSearchOutcome(hits: [], availability: .ready) }
        ensureAllStudySessionMessagesLoaded()
        let availabilityItemIDs = currentCourseSearchAvailabilityItemIDs(currentCourseID)
        let courseTitleByID = Dictionary(uniqueKeysWithValues: courses.map { ($0.id, $0.title) })
        let itemInputs = allItems.filter { $0.isCourseMaterial || $0.isNotebookNote }.map { item in
            CourseSearchItemInput(
                item: item, title: displayTitle(for: item), detail: displaySubtitle(for: item),
                memoryText: item.isNotebookNote ? (item.id == activeNotebookItemID ? noteText : notesByItemID[item.id] ?? loadedCourseNoteTextByItemID[item.id]) : nil
            )
        }
        let sessionByID = Dictionary(uniqueKeysWithValues: orderedStudySessions.map { ($0.id, $0) })
        let search = await runCourseSearchKernel(
            itemInputs: itemInputs, sessions: orderedStudySessions.filter(\.hasChatHistory), query: query,
            chatDetail: ui("%d 条消息", "%d messages"), resultLimit: resultLimit, availabilityItemIDs: availabilityItemIDs
        )
        guard !Task.isCancelled else { return GlobalSearchOutcome(hits: [], availability: .ready) }
        lastCourseHomeSearchRanOnMainThread = search.ranOnMainThread
        let (unaffiliatedLabel, commonLabel) = (ui("通用资料", "General materials"), ui("通用", "Common"))
        let hits = search.results.enumerated().compactMap { offset, result -> (index: Int, hit: GlobalSearchHit)? in
            let courseID: UUID?, fallbackTitle: String
            switch result.kind {
            case .material, .note:
                guard let itemID = result.itemID else { return nil }
                let memberships = courseIDs(for: itemID)
                courseID = currentCourseID.flatMap { memberships.contains($0) ? $0 : nil } ?? courses.first(where: { memberships.contains($0.id) })?.id
                fallbackTitle = commonLabel
            case .chat:
                guard let sessionID = result.sessionID, let session = sessionByID[sessionID] else { return nil }
                (courseID, fallbackTitle) = (session.relatedCourseIDs.first { courseTitleByID[$0] != nil }, unaffiliatedLabel)
            }
            return (offset, GlobalSearchHit(courseID: courseID, courseTitle: courseID.flatMap { courseTitleByID[$0] } ?? fallbackTitle, isCurrentCourse: currentCourseID != nil && courseID == currentCourseID, result: result))
        }
        let ordered = hits.sorted { $0.hit.isCurrentCourse != $1.hit.isCurrentCourse ? $0.hit.isCurrentCourse : $0.index < $1.index }.prefix(resultLimit).map(\.hit)
        return GlobalSearchOutcome(hits: ordered, availability: search.availability)
    }

    func openGlobalSearchHit(_ hit: GlobalSearchHit, query: String = "") {
        let cleaned = ReaderSearch.cleaned(query)
        switch hit.result.kind {
        case .material:
            guard let id = hit.result.itemID else { return }
            if openCourseMaterial(id, in: hit.courseID) { locateReaderSearch(cleaned) } else { revealCourseFolder(containing: id, in: hit.courseID) }
        case .note:
            guard let id = hit.result.itemID else { return }
            if openCourseNote(id, in: hit.courseID) { locateNoteSearch(cleaned) } else { revealCourseFolder(containing: id, in: hit.courseID) }
        case .chat:
            if let id = hit.result.sessionID { continueCourseSession(id, expectedCourseID: hit.courseID, expectedScopeNeedsReview: false) }
        }
    }

    func locateReaderSearch(_ query: String) {
        guard !query.isEmpty else { return }
        if !showDocumentSearch { paneState.resetReaderSearchSession() }
        (readerSearch, paneState.pendingFirstReaderMatch, showDocumentSearch) = (query, true, true)
        focus(.reader)
        paneState.searchFocusRequest &+= 1
    }

    func currentCourseSearchAvailabilityItemIDs(_ currentCourseID: UUID?) -> Set<String> {
        guard let currentCourseID, courseRootUnavailableReasons[currentCourseID] == nil else { return [] }
        return Set(courseItems(in: currentCourseID).map(\.id)).subtracting(fileMissingSinceByItemID.keys)
    }

    func locateNoteSearch(_ query: String) {
        guard !query.isEmpty else { return }
        (noteSearch, showDocumentSearch) = (query, true)
        noteSearchRequest &+= 1
        focus(.notes)
        paneState.searchFocusRequest &+= 1
    }

    private struct CourseSearchItemInput {
        let item: StudyItem
        let title, detail: String
        let memoryText: String?
    }

    private struct CourseSearchKernelOutcome {
        let results: [CourseHomeSearchResult]
        let availability: CourseDocumentIndexAvailability
        let ranOnMainThread: Bool
    }

    private func runCourseSearchKernel(
        itemInputs: [CourseSearchItemInput], sessions: [StudySession], query: String,
        chatDetail: String, resultLimit: Int = 50, availabilityItemIDs: Set<String>? = nil
    ) async -> CourseSearchKernelOutcome {
        let searchIndex = courseDocumentSearchIndex
        let searchTask = Task.detached(priority: .userInitiated) {
            let ranOnMain = pthread_main_np() != 0
            let indexedItems = itemInputs.compactMap { $0.memoryText == nil ? $0.item : nil }
            let indexed = searchIndex.lookup(items: indexedItems, query: query, maximumCharactersPerItem: 1_200)
            let counted = availabilityItemIDs.map { ids in indexedItems.filter { ids.contains($0.id) } } ?? indexedItems
            let availability = CourseSearchAvailability.decide(
                countedItemIDs: counted.map(\.id),
                states: Dictionary(uniqueKeysWithValues: counted.compactMap { item in indexed[item.id].map { (item.id, $0.availability) } })
            )
            func snippet(_ text: String?) -> String? {
                guard let text else { return nil }
                let compact = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
                guard !compact.isEmpty else { return nil }
                guard let match = compact.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) else { return String(compact.prefix(150)) }
                let start = compact.index(match.lowerBound, offsetBy: -45, limitedBy: compact.startIndex) ?? compact.startIndex
                return (start == compact.startIndex ? "" : "…") + String(compact[start...].prefix(150))
            }

            var scored: [(score: Int, result: CourseHomeSearchResult)] = []
            for input in itemInputs {
                guard !Task.isCancelled else { return CourseSearchKernelOutcome(results: [], availability: .ready, ranOnMainThread: ranOnMain) }
                let titleMatch = input.title.localizedCaseInsensitiveContains(query), detailMatch = input.detail.localizedCaseInsensitiveContains(query)
                let bodyMatch = input.memoryText.map { $0.localizedCaseInsensitiveContains(query) ? snippet($0) : nil } ?? snippet(indexed[input.item.id]?.text)
                guard titleMatch || detailMatch || bodyMatch != nil else { continue }
                let kind: CourseHomeSearchResultKind = input.item.isNotebookNote ? .note : .material
                scored.append((titleMatch ? 0 : (detailMatch ? 1 : 2), CourseHomeSearchResult(id: "\(kind.rawValue):\(input.item.id)", kind: kind, itemID: input.item.id, sessionID: nil, title: input.title, detail: input.detail, matchedText: bodyMatch)))
            }
            for session in sessions {
                guard !Task.isCancelled else { return CourseSearchKernelOutcome(results: [], availability: .ready, ranOnMainThread: ranOnMain) }
                let titleMatch = session.title.localizedCaseInsensitiveContains(query), summaryMatch = session.summary.localizedCaseInsensitiveContains(query)
                let matchingMsg = session.messages.first { $0.text.localizedCaseInsensitiveContains(query) }?.text
                guard titleMatch || summaryMatch || matchingMsg != nil else { continue }
                let summary = session.summary.trimmingCharacters(in: .whitespacesAndNewlines)
                scored.append((titleMatch ? 0 : (summaryMatch ? 1 : 2), CourseHomeSearchResult(
                    id: "chat:\(session.id.uuidString)", kind: .chat, itemID: nil, sessionID: session.id, title: session.title,
                    detail: summary.isEmpty ? String(format: chatDetail, session.displayedMessageCount) : String(summary.prefix(150)), matchedText: snippet(matchingMsg)
                )))
            }
            let results = scored.sorted { $0.score == $1.score ? $0.result.title.localizedStandardCompare($1.result.title) == .orderedAscending : $0.score < $1.score }.prefix(resultLimit).map(\.result)
            return CourseSearchKernelOutcome(results: results, availability: availability, ranOnMainThread: ranOnMain)
        }
        return await withTaskCancellationHandler { await searchTask.value } onCancel: { searchTask.cancel() }
    }
}
