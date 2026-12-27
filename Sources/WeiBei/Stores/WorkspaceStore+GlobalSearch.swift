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
    var pendingHistory = false
    var id: String { "\(courseID?.uuidString ?? "none")/\(result.id)" }
}

struct GlobalSearchOutcome: Sendable {
    let hits: [GlobalSearchHit]
    let availability: CourseDocumentIndexAvailability
}

struct ChatSearch: Equatable {
    let sessionID: UUID, query: String, messageIDs: [UUID]
    private(set) var index = 0
    var messageID: UUID? { messageIDs.indices.contains(index) ? messageIDs[index] : nil }

    mutating func move(by offset: Int) {
        let target = index + offset
        if messageIDs.indices.contains(target) { index = target }
    }
}

extension WorkspaceStore {
    func searchAllCourses(currentCourseID: UUID?, query rawQuery: String, resultLimit: Int? = nil,
                          currentOnly: Bool = false, chatsOnly: Bool = false,
                          onProgress: (@MainActor (GlobalSearchOutcome) -> Void)? = nil) async -> GlobalSearchOutcome {
        let query = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let empty = GlobalSearchOutcome(hits: [], availability: .ready)
        guard !query.isEmpty else { return empty }
        let scope = currentOnly ? currentCourseID : nil
        let titles = Dictionary(uniqueKeysWithValues: courses.map { ($0.id, $0.title) })
        let sessions = orderedStudySessions.filter { session in
            session.hasChatHistory && (scope.map(session.relatedCourseIDs.contains) ?? true)
        }
        var coursesByResult: [String: UUID] = [:]
        func preferredCourse(_ memberships: [UUID]) -> UUID? {
            if let currentCourseID, memberships.contains(currentCourseID) { return currentCourseID }
            return memberships.first { titles[$0] != nil }
        }
        for session in sessions {
            coursesByResult["chat:\(session.id.uuidString)"] = preferredCourse(session.relatedCourseIDs)
        }
        let itemInputs: [CourseSearchItemInput] = chatsOnly ? [] : allItems.compactMap { item in
            guard item.isCourseMaterial || item.isNotebookNote else { return nil }
            let owner = preferredCourse(courseIDs(for: item.id))
            guard scope == nil || owner == scope else { return nil }
            let kind: CourseHomeSearchResultKind = item.isNotebookNote ? .note : .material
            coursesByResult["\(kind.rawValue):\(item.id)"] = owner
            return CourseSearchItemInput(
                item: item, title: displayTitle(for: item), detail: displaySubtitle(for: item),
                memoryText: item.isNotebookNote ? (item.id == activeNotebookItemID ? noteText : notesByItemID[item.id] ?? loadedCourseNoteTextByItemID[item.id]) : nil
            )
        }
        let (unaffiliatedLabel, commonLabel) = (ui("通用资料", "General materials"), ui("通用", "Common"))
        var chatResults: CourseSearchKernelOutcome?
        // Draw open documents, titles and resident chats before reading any history files.
        var memoryOnly = onProgress != nil && sessions.contains { $0.messages.isEmpty }
        while !Task.isCancelled {
            let search = await runCourseSearchKernel(itemInputs: itemInputs, sessions: sessions, query: query,
                                                     chatDetail: ui("%d 条消息", "%d messages"), prior: chatResults,
                                                     waitForInitialResults: onProgress == nil, memoryOnly: memoryOnly)
            guard !Task.isCancelled else { break }
            lastCourseHomeSearchRanOnMainThread = search.ranOnMainThread
            let hits = search.results.map { result -> GlobalSearchHit in
                let id = coursesByResult[result.id]
                let fallback = result.kind == .chat ? unaffiliatedLabel : commonLabel
                return GlobalSearchHit(courseID: id, courseTitle: id.flatMap { titles[$0] } ?? fallback,
                                       isCurrentCourse: currentCourseID != nil && id == currentCourseID, result: result,
                                       pendingHistory: memoryOnly && result.kind == .chat && result.matchedMessageIDs.isEmpty)
            }
            let ordered = hits.filter(\.isCurrentCourse) + hits.filter { !$0.isCurrentCourse }
            let outcome = GlobalSearchOutcome(hits: Array(ordered.prefix(max(0, resultLimit ?? ordered.count))), availability: search.availability)
            guard let onProgress else { return outcome }
            if memoryOnly {
                onProgress(GlobalSearchOutcome(hits: outcome.hits, availability: .indexing))
                memoryOnly = false
                continue
            }
            guard search.stillIndexing else { return outcome }
            onProgress(outcome)
            chatResults = search
            do { try await Task.sleep(for: .seconds(1)) } catch { break }
        }
        return empty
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
            guard let id = hit.result.sessionID else { return }
            continueCourseSession(id, expectedCourseID: hit.courseID, expectedScopeNeedsReview: false)
            guard activeStudySessionID == id else { return }
            conversationRevealMessageID = nil
            guard !cleaned.isEmpty else { chatSearch = nil; return }
            if hit.pendingHistory {
                // The user can open a title before the second pass has searched
                // its file. Activation has now loaded the messages for us.
                let pending = ChatSearch(sessionID: id, query: cleaned, messageIDs: [])
                chatSearch = pending
                let loaded = messages
                Task { @MainActor [weak self] in
                    let matches = await Task.detached(priority: .userInitiated) {
                        loaded.compactMap { $0.text.localizedCaseInsensitiveContains(cleaned) ? $0.id : nil }
                    }.value
                    guard let self, chatSearch == pending else { return }
                    chatSearch = matches.isEmpty ? nil : ChatSearch(sessionID: id, query: cleaned, messageIDs: matches)
                }
            } else {
                let current = Set(messages.map(\.id))
                let ids = hit.result.matchedMessageIDs.filter(current.contains)
                chatSearch = ids.isEmpty ? nil : ChatSearch(sessionID: id, query: cleaned, messageIDs: ids)
            }
        }
    }

    func locateReaderSearch(_ query: String) {
        guard !query.isEmpty else { return }
        if !showDocumentSearch { paneState.resetReaderSearchSession() }
        (readerSearch, paneState.pendingFirstReaderMatch, showDocumentSearch) = (query, true, true)
        focus(.reader)
        paneState.searchFocusRequest &+= 1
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
        let ranOnMainThread, stillIndexing, missingHistory: Bool
    }

    private func runCourseSearchKernel(
        itemInputs: [CourseSearchItemInput], sessions: [StudySession], query: String,
        chatDetail: String, prior: CourseSearchKernelOutcome?, waitForInitialResults: Bool, memoryOnly: Bool
    ) async -> CourseSearchKernelOutcome {
        let searchIndex = courseDocumentSearchIndex, directory = workspaceDirectory
        let searchTask = Task.detached(priority: .userInitiated) {
            let ranOnMain = pthread_main_np() != 0
            let indexedItems = itemInputs.compactMap { $0.memoryText == nil ? $0.item : nil }
            let indexed = searchIndex.lookup(items: indexedItems, query: query, maximumCharactersPerItem: 1_200,
                                             waitForInitialResults: waitForInitialResults)
            let availability = CourseSearchAvailability.decide(countedItemIDs: indexedItems.map(\.id), states: indexed.mapValues(\.availability))
            let cancelled = CourseSearchKernelOutcome(results: [], availability: .ready, ranOnMainThread: ranOnMain, stillIndexing: false, missingHistory: false)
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
                guard !Task.isCancelled else { return cancelled }
                let titleMatch = input.title.localizedCaseInsensitiveContains(query), detailMatch = input.detail.localizedCaseInsensitiveContains(query)
                let bodyMatch = input.memoryText.map { $0.localizedCaseInsensitiveContains(query) ? snippet($0) : nil } ?? snippet(indexed[input.item.id]?.text)
                guard titleMatch || detailMatch || bodyMatch != nil else { continue }
                let kind: CourseHomeSearchResultKind = input.item.isNotebookNote ? .note : .material
                scored.append((titleMatch ? 0 : (detailMatch ? 1 : 2), CourseHomeSearchResult(id: "\(kind.rawValue):\(input.item.id)", kind: kind, itemID: input.item.id, sessionID: nil, title: input.title, detail: input.detail, matchedText: bodyMatch)))
            }
            // Read only unloaded message files. Keep matches, not decoded conversations,
            // while waiting for the document index to catch up.
            var missingHistory = prior?.missingHistory ?? false
            let decoder = StudySessionMessageFile.decoder()
            var backup: [StudySession]?
            func messages(for session: StudySession) -> [AgentMessage] {
                if memoryOnly || !session.messages.isEmpty { return session.messages }
                let url = StudySessionMessageFile.fileURL(sessionID: session.id, in: directory)
                if let data = try? Data(contentsOf: url),
                   let payload = try? decoder.decode(PersistedStudySessionMessages.self, from: data), payload.sessionID == session.id {
                    if payload.messages.count != session.messageCount { missingHistory = true }
                    return payload.messages
                }
                missingHistory = true
                if backup == nil {
                    backup = (try? Data(contentsOf: StudySessionMessageFile.backupURL(in: directory)))
                        .flatMap { try? decoder.decode(PersistedWorkspace.self, from: $0) }?.studySessions ?? []
                }
                return backup?.first { $0.id == session.id }?.messages ?? []
            }
            func addChat(_ result: CourseHomeSearchResult) {
                let title = result.title.localizedCaseInsensitiveContains(query)
                scored.append((title ? 0 : (result.detail.localizedCaseInsensitiveContains(query) ? 1 : 2), result))
            }
            if let prior {
                for result in prior.results where result.kind == .chat { addChat(result) }
            } else {
                for session in sessions {
                    guard !Task.isCancelled else { return cancelled }
                    let matches = messages(for: session).filter { $0.text.localizedCaseInsensitiveContains(query) }
                    let summary = session.summary.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !matches.isEmpty || session.title.localizedCaseInsensitiveContains(query) || summary.localizedCaseInsensitiveContains(query) else { continue }
                    addChat(CourseHomeSearchResult(
                        id: "chat:\(session.id.uuidString)", kind: .chat, itemID: nil, sessionID: session.id, title: session.title,
                        detail: summary.isEmpty ? String(format: chatDetail, session.displayedMessageCount) : String(summary.prefix(150)),
                        matchedText: snippet(matches.first?.text), matchedMessageIDs: matches.map(\.id)
                    ))
                }
            }
            let results = scored.sorted { $0.score == $1.score ? $0.result.title.localizedStandardCompare($1.result.title) == .orderedAscending : $0.score < $1.score }.map(\.result)
            let incomplete = missingHistory || indexed.values.contains { !$0.failedPageIndexes.isEmpty }
            return CourseSearchKernelOutcome(results: results, availability: incomplete ? .unavailable : availability, ranOnMainThread: ranOnMain,
                                             stillIndexing: indexed.values.contains { $0.availability == .indexing }, missingHistory: missingHistory)
        }
        return await withTaskCancellationHandler { await searchTask.value } onCancel: { searchTask.cancel() }
    }
}
