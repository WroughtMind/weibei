import AppKit
import Foundation
import SwiftUI
import XCTest
@testable import WeiBei
import WeiBeiCore

@MainActor
final class SelectionExperienceTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        setenv("WEIBEI_SAFETY_TEST_MODE", "1", 1)
    }

    func testReflowCanChangeSelectionHeightWithoutMovingItsLowerEdge() {
        let interaction = WorkspaceInteractionState()
        let end = SelectionPopoverAnchor(x: 170, y: 300, selectionHeight: 22)
        interaction.selectionAnchor = end
        var wrapped = end
        wrapped.selectionHeight = 44
        interaction.selectionAnchor = wrapped
        XCTAssertEqual(interaction.selectionAnchor, wrapped)
    }

    func testReaderTabsSwitchAndCloseWithReadingProgress() {
        let (_, store) = makeStore()
        let pdf = makeItem("paper", "Paper", kind: .pdf)
        let markdown = makeItem("outline", "Outline", kind: .markdown)
        let extra = makeItem("example", "Example", kind: .text)
        store.importedItems = [pdf, markdown, extra]

        store.openContextualItem(pdf.id, kind: .material)
        store.updateReaderPageIndex(6)
        store.openContextualItem(markdown.id, kind: .material)
        store.updateReaderHTMLLocation(id: "markdown-heading-3", title: "Results", reason: "scroll")
        store.select(itemID: extra.id)
        store.showContextualBrowser(.material)
        store.selectReaderTab(pdf.id)

        XCTAssertEqual(store.readerTabMaterials.map(\.id), [pdf.id, markdown.id, extra.id])
        XCTAssertEqual(store.selectedMaterialItem?.id, pdf.id)
        XCTAssertEqual(store.readerTargetPageIndex, 6)
        XCTAssertFalse(store.materialPickerPresented)

        store.closeReaderTab(extra.id)
        XCTAssertEqual(store.readerTabMaterials.map(\.id), [pdf.id, markdown.id])
        XCTAssertEqual(store.selectedMaterialItem?.id, pdf.id)
        store.closeReaderTab(pdf.id)
        XCTAssertEqual(store.selectedMaterialItem?.id, markdown.id)
        XCTAssertEqual(store.readerTargetLocationID, "markdown-heading-3")

        store.openContextualItem(pdf.id, kind: .material)
        XCTAssertEqual(store.readerTabMaterials.map(\.id), [markdown.id, pdf.id])
        XCTAssertEqual(store.readerTargetPageIndex, 6)
        store.closeReaderTab(pdf.id)
        XCTAssertEqual(store.selectedMaterialItem?.id, markdown.id)

        store.closeReaderTab(markdown.id)
        XCTAssertTrue(store.readerTabMaterials.isEmpty)
        XCTAssertNil(store.selectedMaterialItem)
        XCTAssertTrue(store.showReader)
        XCTAssertEqual(store.courseMaterials, [pdf, markdown, extra])
    }

    func testReaderTabsPersistAcrossReloadAndMigrateItemIDs() {
        let (root, store) = makeStore()
        let a = makeItem("mat-a", "Alpha", kind: .pdf)
        let b = makeItem("mat-b", "Beta", kind: .markdown)
        let c = makeItem("mat-c", "Gamma", kind: .text)
        store.importedItems = [a, b, c]

        for item in [a, b, c] { store.openContextualItem(item.id, kind: .material) }
        store.closeReaderTab(b.id)
        XCTAssertEqual(store.readerTabMaterials.map(\.id), [a.id, c.id])

        let renamedA = makeItem("mat-a-renamed", "Alpha", kind: .pdf)
        store.importedItems = [renamedA, b, c]
        store.replaceItemIDEverywhere(a.id, with: renamedA.id)
        XCTAssertTrue(store.flushPendingWorkspaceSave())
        XCTAssertEqual(store.readerTabMaterials.map(\.id), [renamedA.id, c.id])

        let reloaded = openStore(at: root, startsAtBlankEntries: false)
        XCTAssertEqual(reloaded.readerTabMaterials.map(\.id), [renamedA.id, c.id])
        XCTAssertEqual(reloaded.selectedMaterialItem?.id, c.id)
    }

    func testContinueFromBlankRestoresOrderedTabsFocusAndUnsentQuestion() throws {
        let (root, store) = makeStore()
        let a = makeItem("paper-a", "Alpha", kind: .pdf), b = makeItem("paper-b", "Beta", kind: .pdf)
        let c = makeItem("paper-c", "Gamma", kind: .pdf)
        store.importedItems = [a, b, c]
        for item in [c, a, b] { store.openContextualItem(item.id, kind: .material) }
        store.selectReaderTab(a.id)
        store.updateReaderPageIndex(5)
        let session = try XCTUnwrap(store.createStudySession(courseID: nil))
        store.saveComposerDraft("不要在入口展示这句", for: session.id)
        store.focus(.reader)
        XCTAssertTrue(store.flushPendingWorkspaceSave())
        let blank = openStore(at: root, startsAtBlankEntries: true)
        XCTAssertTrue(blank.readerTabMaterials.isEmpty)
        XCTAssertFalse(blank.lastWorkSummary.contains("不要在入口展示这句"))
        blank.continueLastWork()
        XCTAssertEqual(blank.readerTabMaterials.map(\.id), [c.id, a.id, b.id])
        XCTAssertEqual(blank.selectedMaterialItem?.id, a.id)
        XCTAssertEqual(blank.readerPageIndex, 5)
        XCTAssertEqual(blank.readerTargetPageIndex, 5)
        XCTAssertEqual(blank.focusedPane, .reader)
        XCTAssertEqual(blank.composerDraft(for: session.id), "不要在入口展示这句")
        blank.fileMissingSinceByItemID[c.id] = Date()
        blank.continueLastWork()
        XCTAssertEqual(blank.readerTabMaterials.map(\.id), [a.id, b.id])
        XCTAssertTrue(blank.transientNoteStatus?.contains(c.title) == true)
    }

    func testAmbiguousSourceRequiresAnExplicitChoiceAndDiscussionFailureNamesItsType() {
        let (_, store) = makeStore()
        let a = makeItem("source-a", "第一讲", kind: .pdf), b = makeItem("source-b", "第一讲", kind: .pdf)
        store.importedItems = [a, b]
        XCTAssertFalse(store.openSourceReference("来源：第一讲，第 3 页"))
        XCTAssertEqual(store.sourceChoices?.ids, [a.id, b.id])
        XCTAssertNil(store.selectedMaterialItem)
        store.commandPalettePresented = false
        XCTAssertTrue(store.openSourceReference("来源：第一讲，第 3 页", itemID: b.id))
        XCTAssertEqual(store.selectedMaterialItem?.id, b.id)
        XCTAssertEqual(store.readerTargetPageIndex, 2)
        var citation = AgentReplySource(itemID: nil, kind: .discussion, title: "课堂", label: "原讨论", excerpt: "")
        citation.discussionID = UUID()
        XCTAssertFalse(store.openAgentReplySource(citation))
        XCTAssertTrue(store.transientNoteStatus?.contains(store.ui("讨论", "discussion")) == true)
    }

    func testReaderTabsIsolateByActiveCourseAndFormatProgress() {
        let (_, store) = makeStore()
        let courseA = Course(title: "Algebra")
        let courseB = Course(title: "Topology")
        let a1 = makeItem("a1", "Spectral", kind: .pdf, storage: .courseOwned(ownerCourseID: courseA.id, relativePath: "Materials/Spectral.pdf"))
        let a2 = makeItem("a2", "SVD", kind: .markdown, storage: .courseOwned(ownerCourseID: courseA.id, relativePath: "Materials/SVD.md"))
        let b1 = makeItem("b1", "Covering", kind: .pdf, storage: .courseOwned(ownerCourseID: courseB.id, relativePath: "Materials/Covering.pdf"))
        store.courses = [courseA, courseB]
        store.importedItems = [a1, a2, b1]

        store.activeCourseID = courseA.id
        store.openContextualItem(a1.id, kind: .material)
        store.updateReaderPageIndex(4)
        store.openContextualItem(a2.id, kind: .material)
        store.updateReaderHTMLLocation(id: "sec-2", title: "Eckart–Young，章节标识：sec-2", reason: "scroll")
        XCTAssertEqual(store.readerTabMaterials.map(\.id), [a1.id, a2.id])

        store.activeCourseID = courseB.id
        store.openContextualItem(b1.id, kind: .material)
        XCTAssertEqual(store.readerTabMaterials.map(\.id), [b1.id])

        store.activeCourseID = courseA.id
        XCTAssertEqual(store.readerTabMaterials.map(\.id), [a1.id, a2.id])
        XCTAssertEqual(store.readerTabProgressSummary(for: a1), store.ui("第 5 页", "Page 5"))
        XCTAssertEqual(store.readerTabProgressSummary(for: a2), "Eckart–Young")
    }

    func testMarkdownReadingLocationReachesQuestionAndRestoresAfterReselect() {
        let (_, store) = makeStore()
        let markdown = makeItem("markdown-location", "无标题文稿", kind: .markdown)
        let next = makeItem("next-markdown", "下一份文稿", kind: .markdown)
        store.importedItems = [markdown, next]
        store.select(itemID: markdown.id)

        store.updateReaderHTMLLocation(id: "markdown-block-7", title: "第八段的短摘录", reason: "scroll")
        let source = SourceReferenceTitle.parse(store.currentSourceReferenceTitle)
        XCTAssertEqual(source.sectionLocationID, "markdown-block-7")
        XCTAssertEqual(source.sectionTitle, "第八段的短摘录")
        XCTAssertEqual(store.studyLocation(for: markdown.id)?.locationID, "markdown-block-7")

        store.select(itemID: next.id)
        store.select(itemID: markdown.id)
        XCTAssertEqual(store.readerLocationID, "markdown-block-7")
        XCTAssertEqual(store.readerTargetLocationID, "markdown-block-7")
        let restoredRequestID = store.readerTargetLocationRequestID

        store.updateReaderHTMLLocation(id: "markdown-block-7", title: "第八段更新后的标题", reason: "scroll")
        store.consumeReaderHTMLLocationRequest(restoredRequestID)
        XCTAssertNil(store.readerTargetLocationID)
        XCTAssertNil(store.readerTargetLocationTitle)
        XCTAssertEqual(store.readerLocationID, "markdown-block-7")
        XCTAssertEqual(store.readerLocationTitle, "第八段更新后的标题")
        XCTAssertEqual(SourceReferenceTitle.parse(store.currentSourceReferenceTitle).sectionTitle, "第八段更新后的标题")

        store.select(itemID: next.id)
        store.select(itemID: markdown.id)
        let nextRequestID = store.readerTargetLocationRequestID
        XCTAssertNotEqual(nextRequestID, restoredRequestID)
        store.consumeReaderHTMLLocationRequest(restoredRequestID)
        XCTAssertEqual(store.readerTargetLocationID, "markdown-block-7")
        XCTAssertEqual(store.readerTargetLocationTitle, "第八段更新后的标题")
        XCTAssertEqual(store.readerTargetLocationRequestID, nextRequestID)
    }

    func testFailedWebDocumentRestoreAdoptsVisibleLocationAndRejectsStaleCallback() {
        let (_, store) = makeStore()
        let document = makeItem("word-location", "课堂讲义", kind: .docx)
        let next = makeItem("next-word", "下一份讲义", kind: .docx)
        store.importedItems = [document, next]
        store.select(itemID: document.id)
        store.updateReaderHTMLLocation(id: "word/document.xml#p8", title: "第 9 段", reason: "scroll")
        store.select(itemID: next.id)
        store.select(itemID: document.id)
        let failedRequestID = store.readerTargetLocationRequestID

        store.failReaderHTMLLocationRequest(failedRequestID, visibleID: "word/document.xml#p2", visibleTitle: "第 3 段")
        XCTAssertNil(store.readerTargetLocationID)
        XCTAssertNil(store.readerTargetLocationTitle)
        XCTAssertEqual(store.readerLocationID, "word/document.xml#p2")
        XCTAssertEqual(store.readerLocationTitle, "第 3 段")
        XCTAssertEqual(store.studyLocation(for: document.id)?.locationID, "word/document.xml#p2")
        XCTAssertEqual(SourceReferenceTitle.parse(store.currentSourceReferenceTitle).sectionLocationID, "word/document.xml#p2")

        store.select(itemID: next.id)
        store.select(itemID: document.id)
        let nextRequestID = store.readerTargetLocationRequestID
        store.failReaderHTMLLocationRequest(failedRequestID, visibleID: "word/document.xml#p0", visibleTitle: "第 1 段")
        XCTAssertEqual(store.readerTargetLocationID, "word/document.xml#p2")
        XCTAssertEqual(store.readerTargetLocationRequestID, nextRequestID)
    }

    func testQuestionUsesVisiblePDFPageBeforeSwitchCommitsResumePoint() {
        let (_, store) = makeStore()
        let material = makeItem("pdf-location", "阅读材料", kind: .pdf)
        let nextMaterial = makeItem("next-pdf", "下一份材料", kind: .pdf)
        store.importedItems = [material, nextMaterial]
        store.select(itemID: material.id)
        store.updateReaderPageIndex(64)
        store.commitCurrentReaderLocation()

        store.updateReaderPageIndex(89)
        XCTAssertEqual(SourceReferenceTitle.parse(store.currentSourceReferenceTitle).pageIndex, 89)
        XCTAssertEqual(store.studyLocation(for: material.id)?.pageIndex, 64)

        store.select(itemID: nextMaterial.id)
        XCTAssertEqual(store.studyLocation(for: material.id)?.pageIndex, 89)
    }

    func testCourseSwitchCommitsPDFPageOnlyToTheCourseBeingLeft() {
        let (store, courseA, courseB, material) = makeSharedPDFCoursesStore()
        store.updateReaderPageIndex(41)
        store.activateCourse(courseB.id)

        XCTAssertEqual(store.studyLocation(for: material.id, in: courseA.id)?.pageIndex, 41)
        XCTAssertNil(store.studyLocation(for: material.id, in: courseB.id))
    }

    func testReselectingSharedPDFKeepsAndCommitsVisiblePage() {
        let (store, courseA, _, material) = makeSharedPDFCoursesStore()
        store.updateReaderPageIndex(64)
        store.commitCurrentReaderLocation()
        store.updateReaderPageIndex(89)

        store.select(itemID: material.id)

        XCTAssertEqual(store.readerPageIndex, 89)
        XCTAssertEqual(store.studyLocation(for: material.id, in: courseA.id)?.pageIndex, 89)
    }

    func testExitCommitPersistsVisiblePDFPage() throws {
        let (root, store) = makeStore()
        let material = makeItem("exit-pdf", "退出时材料", kind: .pdf)
        store.importedItems = [material]
        store.select(itemID: material.id)
        store.updateReaderPageIndex(27)

        store.commitCurrentReaderLocation()
        XCTAssertTrue(store.flushPendingWorkspaceSave())

        let reopened = openStore(at: root, startsAtBlankEntries: false)
        XCTAssertEqual(reopened.studyLocation(for: material.id)?.pageIndex, 27)
    }

    func testClearingReaderSelectionRemovesCapsuleAndAutomaticAttachment() {
        let (_, store) = makeStore()
        store.showAgent = true
        store.updateSelection("刚选中的原文", source: .document, anchor: SelectionPopoverAnchor(x: 200, y: 100))
        XCTAssertEqual(store.selectionAttachments.count, 1)
        XCTAssertEqual(store.agentSurface, .selectionFloat)

        store.updateSelection("", source: .document)
        XCTAssertNil(store.selectionContext)
        XCTAssertNil(store.selectionAnchor)
        XCTAssertNotEqual(store.agentSurface, .selectionFloat)
        XCTAssertNil(store.automaticSelection)
        XCTAssertTrue(store.selectionAttachments.isEmpty)
    }

    func testSelectionClearPreservesManualAttachmentsAndClosesUnsentQuestion() throws {
        let (_, store) = makeStore()
        store.showAgent = true
        let manual = SelectionContext(text: "手动保留的另一段", source: .note, ownerTitle: "笔记")
        store.addSelectionAttachment(manual)
        store.updateSelection("准备提问的原文", source: .document, anchor: SelectionPopoverAnchor(x: 200, y: 100))
        store.updateSelection("", source: .note)
        XCTAssertEqual(store.selectionAttachments.count, 2, "Another reader's empty event must not remove the active passage")

        store.askSelection()
        let threadID = try XCTUnwrap(store.activeSelectionAskThreadID)
        XCTAssertTrue(store.markedSelectionAskThreads(forItemID: nil).isEmpty)

        store.updateSelection("", source: .document)
        XCTAssertNil(store.automaticSelection)
        XCTAssertEqual(store.selectionAttachments.map(\.text), [manual.text])
        XCTAssertEqual(store.activeSelectionAskThreadID, threadID)
        XCTAssertNil(store.selectionContext)
        XCTAssertNil(store.selectionAnchor)
        XCTAssertEqual(store.agentSurface, .hidden)
        XCTAssertFalse(store.keepFloatingSelectionForAnswer)
        XCTAssertTrue(store.markedSelectionAskThreads(forItemID: nil).isEmpty)
    }

    func testConversationQuotePreservesCodeIndentationAndParagraphBoundaries() throws {
        let (_, store) = makeStore()
        let sessionID = try XCTUnwrap(store.createStudySession(courseID: nil)?.id)
        let code = "    if effect:\n        return direct + indirect\n"
        let message = AgentMessage(role: .assistant, text: code, source: nil)
        store.appendAgentMessage(message)

        XCTAssertTrue(store.addConversationQuote(code, messageID: message.id, in: sessionID))
        XCTAssertEqual(store.conversationQuotes(in: sessionID).first?.text, code)
        XCTAssertEqual(store.conversationQuotes(in: sessionID).first?.messageID, message.id)
    }

    func testConversationQuotesKeepDraftsAndStayInTheirOwnSession() throws {
        let (_, store) = makeStore()
        let first = try XCTUnwrap(store.createStudySession(courseID: nil)?.id)
        store.saveComposerDraft("已经写好的问题", for: first)
        XCTAssertTrue(store.addConversationQuote("引用内容", messageID: nil, in: first))
        XCTAssertTrue(store.addConversationQuote("引用内容", messageID: nil, in: first))
        XCTAssertEqual(store.conversationQuotes(in: first).map(\.text), ["引用内容"])
        XCTAssertEqual(store.composerDraft(for: first), "已经写好的问题")

        let second = try XCTUnwrap(store.createStudySession(courseID: nil)?.id)
        XCTAssertTrue(store.conversationQuotes(in: second).isEmpty)
        XCTAssertFalse(store.addConversationQuote("不存在的原消息", messageID: UUID(), in: second))
        XCTAssertFalse(store.addConversationQuote(" \n", messageID: nil, in: second))

        let quote = try XCTUnwrap(store.conversationQuotes(in: first).first)
        store.removeConversationQuotes([quote.id], in: first)
        XCTAssertTrue(store.conversationQuotes(in: first).isEmpty)
        XCTAssertEqual(store.composerDraft(for: first), "已经写好的问题")
    }

    func testConversationQuoteIsSentAsContextAndOnlySubmittedQuotesAreConsumed() throws {
        let (_, store) = makeStore(configureOpenAI: true)
        let sessionID = try XCTUnwrap(store.createStudySession(courseID: nil)?.id)
        store.saveComposerDraft("解释这句话", for: sessionID)
        store.addConversationQuote("既有直接效应，又通过 w 间接影响", messageID: nil, in: sessionID)

        var submitted: StudyAgentRequest?
        store.selfCheckAgentResponder = { request in
            submitted = request
            store.addConversationQuote("发送之后新选的内容", messageID: nil, in: sessionID)
            return StudyAgentReply(text: "解释结果")
        }
        store.submitAgentDraft(sessionID: sessionID)
        waitForAgentRun(sessionID, in: store)

        XCTAssertEqual(submitted?.question, "解释这句话")
        XCTAssertTrue(submitted?.selectionText?.contains("既有直接效应，又通过 w 间接影响") == true)
        XCTAssertTrue(submitted?.selectionSources.isEmpty == true, "Chat quotes must not masquerade as file citations")
        XCTAssertEqual(store.conversationMessages(in: sessionID).first?.text, "解释这句话")
        XCTAssertEqual(store.conversationQuotes(in: sessionID).map(\.text), ["发送之后新选的内容"])
    }

    func testRejectedSubmissionKeepsConversationQuoteAndDraft() throws {
        let (_, store) = makeStore()
        let sessionID = try XCTUnwrap(store.createStudySession(courseID: nil)?.id)
        store.modelName = ""
        store.saveComposerDraft("我的问题", for: sessionID)
        store.addConversationQuote("保留的引用", messageID: nil, in: sessionID)
        store.submitAgentDraft(sessionID: sessionID)

        XCTAssertEqual(store.composerDraft(for: sessionID), "我的问题")
        XCTAssertEqual(store.conversationQuotes(in: sessionID).map(\.text), ["保留的引用"])
    }

    func testMissingCourseRejectsInPlaceWithoutBlockingTheMainActorOnSave() async throws {
        let (root, store) = makeStore(configureOpenAI: true)
        let id = try XCTUnwrap(store.createStudySession(courseID: nil)?.id)
        let question = "先解释为什么。\n  2. 再给一个例子。"
        store.saveComposerDraft(question, for: id)
        let reason = store.askAgent(targetCourseID: UUID(), targetSessionID: id)
        XCTAssertNotNil(reason)
        XCTAssertNil(store.importantOperationError)
        XCTAssertFalse(store.isAgentRunning(in: id))
        XCTAssertEqual(store.messages.first?.text, question)
        XCTAssertEqual(store.messages.last?.retryQuestion, question)
        XCTAssertEqual(store.composerDraft(for: id), question)
        let saved = await store.flushPendingWorkspaceSaveAsync()
        XCTAssertTrue(saved)
        let reopened = openStore(at: root, startsAtBlankEntries: false)
        XCTAssertEqual(reopened.activeStudySessionID, id)
        XCTAssertEqual(reopened.composerDraft(for: id), question)
        XCTAssertEqual(reopened.conversationMessages(in: id).last?.retryQuestion, question)
    }

    func testUnsentQuestionsCanBeSwitchedAndResumedWithoutBecomingHistory() async throws {
        let (root, store) = makeStore()
        store.showAgent = true
        let first = try XCTUnwrap(store.createStudySession(courseID: nil)?.id)
        XCTAssertEqual(store.createStudySession(courseID: nil)?.id, first)
        store.saveComposerDraft("第一条\n  缩进", for: first)
        let second = try XCTUnwrap(store.createStudySession(courseID: nil)?.id)
        XCTAssertNotEqual(first, second)
        XCTAssertEqual(store.composerDraft(for: second), "")
        store.saveComposerDraft("第二条", for: second)
        XCTAssertTrue(store.activateStudySession(first, expectedCourseID: nil, expectedScopeNeedsReview: false))
        XCTAssertEqual(store.composerDraft(for: first), "第一条\n  缩进")
        XCTAssertEqual(store.composerDraft(for: second), "第二条")
        let saved = await store.flushPendingWorkspaceSaveAsync()
        XCTAssertTrue(saved)
        let reopened = openStore(at: root)
        XCTAssertEqual(reopened.agentDraft, "")
        XCTAssertEqual(Set(reopened.switchableStudySessions.map(\.id)), [first, second])
        XCTAssertTrue(reopened.historicalStudySessions.isEmpty)
        XCTAssertFalse(reopened.lastWorkSummary.contains("第一条"))
        reopened.continueLastWork()
        XCTAssertEqual(reopened.agentDraft, "第一条\n  缩进")
        reopened.saveComposerDraft("改写后的提问", for: first)
        reopened.continueLastWork()
        XCTAssertEqual(reopened.agentDraft, "改写后的提问")
        XCTAssertTrue(reopened.activateStudySession(second, expectedCourseID: nil, expectedScopeNeedsReview: false))
        XCTAssertEqual(reopened.agentDraft, "第二条")
        reopened.deleteStudySession(first)
        reopened.deleteStudySession(second)
        XCTAssertEqual(reopened.agentDraft, "")
        XCTAssertTrue(reopened.switchableStudySessions.isEmpty)
    }

    func testUnsentConversationQuoteSurvivesWorkspaceReopenWithoutAQuestion() throws {
        let (root, store) = makeStore()
        let sessionID = try XCTUnwrap(store.createStudySession(courseID: nil)?.id)
        store.addConversationQuote("尚未发问的引用", messageID: nil, in: sessionID)
        let quotes = store.conversationQuotes(in: sessionID)
        XCTAssertTrue(store.flushPendingWorkspaceSave())

        let reopened = openStore(at: root)
        XCTAssertEqual(reopened.conversationQuotes(in: sessionID), quotes)
        reopened.removeConversationQuotes(Set(quotes.map(\.id)), in: sessionID)
        XCTAssertTrue(reopened.flushPendingWorkspaceSave())

        let afterRemoval = openStore(at: root)
        XCTAssertTrue(afterRemoval.conversationQuotes(in: sessionID).isEmpty)
    }

    func testFailedRequestRestoresQuotesWithTheQuestionButDoesNotChangeANewDraft() throws {
        for writesNewDraft in [false, true] {
            let (_, store) = makeStore(configureOpenAI: true)
            let sessionID = try XCTUnwrap(store.createStudySession(courseID: nil)?.id)
            store.saveComposerDraft("解释引用", for: sessionID)
            store.addConversationQuote("请求中的引用", messageID: nil, in: sessionID)
            store.selfCheckAgentResponder = { _ in
                if writesNewDraft { store.replaceComposerDraft("我正在写另一条问题", for: sessionID) }
                throw URLError(.cannotConnectToHost)
            }
            store.submitAgentDraft(sessionID: sessionID)
            waitForAgentRun(sessionID, in: store)

            XCTAssertEqual(store.composerDraft(for: sessionID), writesNewDraft ? "我正在写另一条问题" : "解释引用")
            XCTAssertEqual(store.conversationQuotes(in: sessionID).map(\.text), writesNewDraft ? [] : ["请求中的引用"])
        }
    }

    func testAutomaticSelectionAndIndependentQuestionUseTheirOwnDraftsAndHistory() throws {
        let (root, store) = makeStore(configureOpenAI: true)
        let saved = UserDefaults.standard.object(forKey: "agentReasoningEfforts")
        defer { UserDefaults.standard.set(saved, forKey: "agentReasoningEfforts") }
        store.agentReasoningEffort = "max"
        let mainID = try XCTUnwrap(store.createStudySession(courseID: nil)?.id)
        store.showAgent = true
        store.selectedItemID = "document-a"
        store.saveComposerDraft("主会话未发送的草稿", for: mainID)
        store.updateSelection("公式 A 的原文", source: .document, anchor: SelectionPopoverAnchor(x: 200, y: 100))

        let attachment = try XCTUnwrap(store.selectionAttachments.first)
        XCTAssertEqual(attachment.text, "公式 A 的原文")
        XCTAssertNil(store.activeSelectionAskThreadID)
        store.askSelection()
        let firstID = try XCTUnwrap(store.activeSelectionAskThreadID)
        XCTAssertNotEqual(firstID, mainID)
        XCTAssertEqual(store.selectionAttachments, [attachment])
        XCTAssertEqual(store.composerDraft(for: mainID), "主会话未发送的草稿")

        store.saveComposerDraft("解释公式 A", for: firstID)
        var submitted: StudyAgentRequest?
        store.selfCheckAgentResponder = { request in
            submitted = request
            return StudyAgentReply(text: "公式 A 的解释")
        }
        store.submitAgentDraft(sessionID: firstID)
        waitForAgentRun(firstID, in: store)

        XCTAssertEqual(submitted?.reasoningEffort, "low")
        XCTAssertEqual(submitted?.projectScope.chatID, firstID.uuidString.lowercased())
        XCTAssertEqual(submitted?.selectionSources.first?.excerpt, "公式 A 的原文")
        XCTAssertTrue(store.messages.isEmpty)
        XCTAssertEqual(store.conversationMessages(in: firstID).map(\.text), ["解释公式 A", "公式 A 的解释"])
        XCTAssertEqual(store.composerDraft(for: firstID), "")
        XCTAssertEqual(store.composerDraft(for: mainID), "主会话未发送的草稿")
        XCTAssertEqual(store.selectionAttachments, [attachment])

        store.dismissFloatingSelectionAgent()
        XCTAssertEqual(store.selectionAttachments, [attachment])
        store.removeSelectionAttachment(id: attachment.id)
        store.updateSelection("公式 A 的原文", source: .document, anchor: nil)
        XCTAssertTrue(store.selectionAttachments.isEmpty)
        store.updateSelection("公式 B 的原文", source: .document, anchor: SelectionPopoverAnchor(x: 250, y: 150))
        XCTAssertEqual(store.selectionAttachments.map(\.text), ["公式 B 的原文"])
        store.askSelection()
        let secondID = try XCTUnwrap(store.activeSelectionAskThreadID)
        store.saveComposerDraft("还没问完 B", for: secondID)
        XCTAssertNotEqual(firstID, secondID)

        let target = WorkspaceStore.AgentConversationTarget(sessionID: mainID, workingDirectory: root, courseID: nil)
        let found = try store.executeDiscussionTool(
            .discussionSearch(query: nil, itemID: nil, allChats: false), target: target, focusItemIDs: ["document-a"]
        )
        XCTAssertTrue(found.discussions?.contains(where: { $0.id == firstID }) == true)
        let read = try store.executeDiscussionTool(.discussionRead(chatID: firstID), target: target, focusItemIDs: [])
        let replySource = try XCTUnwrap(read.discussions?.first?.messages?.last?.source)
        XCTAssertEqual(replySource.excerpt, "公式 A 的解释")
        XCTAssertTrue(store.openAgentReplySource(replySource))
        XCTAssertEqual(store.activeStudySessionID, mainID)
        XCTAssertEqual(store.activeSelectionAskThreadID, firstID)
        XCTAssertEqual(store.selectionChatRevealMessageID, replySource.messageID)

        store.retryAgentRequest("再解释公式 A", sessionID: firstID)
        waitForAgentRun(firstID, in: store)
        XCTAssertEqual(store.conversationMessages(in: firstID).suffix(2).map(\.text), ["再解释公式 A", "公式 A 的解释"])
        XCTAssertTrue(store.messages.isEmpty)
        XCTAssertEqual(store.composerDraft(for: mainID), "主会话未发送的草稿")
        XCTAssertEqual(submitted?.reasoningEffort, "low", "Retry keeps floating effort low")

        store.submitAgentDraft(sessionID: mainID)
        waitForAgentRun(mainID, in: store)
        XCTAssertEqual(submitted?.reasoningEffort, "max")

        let mainHanging = attachHangingRun(chatID: mainID, in: store)
        let floatHanging = attachHangingRun(chatID: firstID, in: store)
        defer {
            mainHanging.finish()
            floatHanging.finish()
        }
        store.cancelAgentRequest(in: firstID)
        XCTAssertTrue(floatHanging.task.isCancelled)
        XCTAssertFalse(mainHanging.task.isCancelled)
        XCTAssertTrue(store.flushPendingWorkspaceSave())

        let reopened = openStore(at: root)
        reopened.openSelectionAskThread(secondID)
        XCTAssertEqual(reopened.activeSelectionAskThreadID, secondID)
        XCTAssertEqual(reopened.composerDraft(for: reopened.activeSelectionAskThreadID), "还没问完 B")
        reopened.openSelectionAskThread(firstID)
        XCTAssertEqual(reopened.activeSelectionAskThreadID, firstID)
        XCTAssertEqual(reopened.composerDraft(for: reopened.activeSelectionAskThreadID), "")
        XCTAssertEqual(
            reopened.conversationMessages(in: firstID).map(\.text),
            ["解释公式 A", "公式 A 的解释", "再解释公式 A", "公式 A 的解释"]
        )
        XCTAssertFalse(reopened.orderedStudySessions.contains(where: { $0.id == firstID || $0.id == secondID }))
    }

    func testOldSelectionDiscussionKeepsOriginalMessagesAndFailedReadsDoNotOverwriteHistory() throws {
        let (root, store) = makeStore()
        let main = try XCTUnwrap(store.createStudySession(courseID: nil))
        let original = [
            AgentMessage(role: .user, text: "旧问题", source: nil),
            AgentMessage(role: .assistant, text: "旧回答", source: nil)
        ]
        original.forEach(store.appendAgentMessage)
        let thread = SelectionAskThread(
            selectionText: "旧原文", source: .document, ownerTitle: "旧资料", messageIDs: original.map(\.id)
        )
        store.selectionAskThreads.append(thread)
        try store.ensureSelectionChat(thread)
        let separate = store.conversationMessages(in: thread.id)
        XCTAssertEqual(store.messages, original)
        XCTAssertEqual(separate.map(\.text), original.map(\.text))
        XCTAssertTrue(Set(separate.map(\.id)).isDisjoint(with: original.map(\.id)))
        XCTAssertTrue(
            separate.allSatisfy { $0.origin?.chatID == thread.id },
            "Restoring or retrying an old question must target its floating discussion"
        )
        XCTAssertEqual(store.selectionAskThreads.first?.messageIDs, separate.map(\.id))
        XCTAssertTrue(store.flushPendingWorkspaceSave())

        let file = StudySessionMessageFile.fileURL(sessionID: thread.id, in: root)
        let damaged = Data("{".utf8)
        try damaged.write(to: file, options: .atomic)
        let reopened = openStore(at: root)
        let target = WorkspaceStore.AgentConversationTarget(sessionID: main.id, workingDirectory: root, courseID: nil)
        XCTAssertThrowsError(try reopened.executeDiscussionTool(.discussionRead(chatID: thread.id), target: target, focusItemIDs: []))
        XCTAssertTrue(reopened.flushPendingWorkspaceSave())
        XCTAssertEqual(try Data(contentsOf: file), damaged)
        XCTAssertEqual(reopened.studySessions.first(where: { $0.id == thread.id })?.messageCount, original.count)
        XCTAssertEqual(reopened.conversationMessages(in: main.id), original)
    }

    func testExcerptBooksPersistByCourseWithoutChangingTheNote() throws {
        let (root, store) = makeStore()
        let firstCourse = UUID()
        let secondCourse = UUID()
        let anchor = SelectionDocumentAnchor(
            pdf: PDFSelectionAnchor(pageIndex: 0, lineRects: [SelectionRect(x: 20, y: 60, width: 80, height: 16)])
        )
        store.noteText = "我正在写的笔记"
        for (course, item) in [(firstCourse, "a.pdf"), (firstCourse, "b.pdf"), (secondCourse, "c.pdf")] {
            store.activeCourseID = course
            store.selectionContext = SelectionContext(
                text: "相同原文", source: .document, ownerTitle: item, itemID: item, documentAnchor: anchor
            )
            _ = try store.beginOrReuseSelectionAskThread(for: store.selectionContext!)
            XCTAssertTrue(saveRemark("我的批注", in: store))
        }
        XCTAssertEqual(store.selectionAskThreads.count, 3, "Same PDF coordinates in different documents must not share a question")
        XCTAssertEqual(store.excerpts(in: firstCourse).map(\.itemID), ["a.pdf", "b.pdf"])
        XCTAssertEqual(store.excerpts(in: secondCourse).map(\.itemID), ["c.pdf"])
        XCTAssertEqual(store.noteText, "我正在写的笔记")
        XCTAssertNil(store.noteEditorCommand)
        XCTAssertEqual(store.selectionRemarkRecords(forItemID: "c.pdf").count, 1)

        let reopened = openStore(at: root)
        XCTAssertEqual(reopened.excerpts(in: firstCourse), store.excerpts(in: firstCourse))
        XCTAssertEqual(reopened.excerpts(in: secondCourse), store.excerpts(in: secondCourse))
    }

    func testAskKeepsThePassageAndFloatingInputWithOrWithoutChatPane() {
        let (_, store) = makeStore()
        for showChat in [false, true] {
            store.paneState.setDocumentPanes(reader: true, agent: showChat, notes: false)
            let order = store.visibleDocumentPaneOrder
            let anchor = SelectionPopoverAnchor(x: 320, y: 210)
            store.updateSelection("原处提问", source: .document, anchor: anchor)
            store.askSelection()
            XCTAssertEqual(store.visibleDocumentPaneOrder, order)
            XCTAssertEqual(store.agentSurface, .selectionFloat)
            XCTAssertEqual(store.selectionAnchor, anchor)
            XCTAssertTrue(store.keepFloatingSelectionForAnswer)
        }
    }

    func testOpeningQuestionFocusesTheMountedInputWithoutAnotherClick() {
        let (_, store) = makeStore()
        store.updateSelection("直接开始提问", source: .document, anchor: SelectionPopoverAnchor(x: 200, y: 100))
        store.askSelection()
        let (host, window) = mountFloatingAgent(for: store, expanded: .constant(true), height: 180)
        defer { window.contentView = nil }
        // The window stays hidden; no activation or input on the user's desktop.
        pumpLayout(host) { window.firstResponder is NSTextView }
        XCTAssertTrue(window.firstResponder is NSTextView)
    }

    func testOpenedQuestionStaysBesideThePassageWhenReaderReportsSelectionAgain() {
        let (_, store) = makeStore()
        let textAnchor = SelectionTextAnchor(startOffset: 0, endOffset: 7)
        let anchor = SelectionPopoverAnchor(x: 320, y: 210, textAnchor: textAnchor)
        store.updateSelection("准备提问的原文", source: .document, anchor: anchor)
        store.askSelection()
        let selection = store.selectionContext
        store.updateSelection("准备提问的原文", source: .document, anchor: nil)
        store.updateSelection("准备提问的原文", source: .document, anchor: SelectionPopoverAnchor(x: 600, y: 440, textAnchor: textAnchor))
        XCTAssertEqual(store.selectionAnchor, anchor)
        XCTAssertEqual(store.selectionContext, selection)
        XCTAssertEqual(store.agentSurface, .selectionFloat)
        XCTAssertFalse(store.pinnedFloatingAgent)
    }

    func testSelectingInAnotherReaderStartsWithCompactActions() {
        let (_, store) = makeStore()
        store.selectedItemID = "first-document"
        store.updateSelection("两份同名文稿里的相同原文", source: .document, anchor: SelectionPopoverAnchor(x: 200, y: 100), ownerTitle: "文稿")
        store.askSelection()
        // An answer still running must not keep a different passage's actions expanded.
        let chatID = UUID()
        store.activeStudySessionID = chatID
        let run = AgentConversationRun(chatID: chatID)
        run.agentRequestTask = Task {}
        store.agentRuns[chatID] = run
        XCTAssertTrue(store.isAgentRunningInActiveChat)

        var expanded = false
        let (host, window) = mountFloatingAgent(
            for: store, expanded: Binding(get: { expanded }, set: { expanded = $0 }), height: 400
        )
        defer { window.contentView = nil }
        pumpLayout(host) { expanded }
        XCTAssertTrue(expanded)

        store.selectedItemID = "second-document"
        store.updateSelection("两份同名文稿里的相同原文", source: .document, anchor: SelectionPopoverAnchor(x: 600, y: 400), ownerTitle: "文稿")
        pumpLayout(host) { !expanded }
        XCTAssertFalse(expanded)
        XCTAssertTrue(store.isAgentRunningInActiveChat)
        XCTAssertEqual(store.agentSurface, .selectionFloat)
        XCTAssertFalse(store.keepFloatingSelectionForAnswer)
        XCTAssertNil(store.activeSelectionAskThreadID)
        XCTAssertEqual(store.selectionContext?.itemID, "second-document")
    }

    func testRunningQuestionKeepsItsPassageAndPositionUntilAnswerEnds() throws {
        let (_, store) = makeStore()
        let anchor = SelectionPopoverAnchor(x: 320, y: 210)
        store.updateSelection("正在回答的原文", source: .document, anchor: anchor)
        store.askSelection()
        let threadID = try XCTUnwrap(store.activeSelectionAskThreadID)
        let threadIndex = try XCTUnwrap(store.selectionAskThreads.firstIndex(where: { $0.id == threadID }))
        store.selectionAskThreads[threadIndex].messageIDs = [UUID()]
        XCTAssertEqual(store.markedSelectionAskThreads(forItemID: nil).map(\.id), [threadID])

        let hanging = attachHangingRun(chatID: threadID, in: store)
        defer { hanging.finish() }

        let selection = store.selectionContext
        store.updateSelection("", source: .document)
        XCTAssertTrue(store.isFloatingChatRunning)
        XCTAssertEqual(store.selectionContext, selection)
        XCTAssertEqual(store.selectionAnchor, anchor)
        XCTAssertEqual(store.agentSurface, .selectionFloat)
        XCTAssertTrue(store.keepFloatingSelectionForAnswer)

        hanging.finish()
        hanging.run.agentRequestTask = nil
        store.updateSelection("", source: .document)
        XCTAssertFalse(store.isFloatingChatRunning)
        XCTAssertNil(store.selectionContext)
        XCTAssertNil(store.selectionAnchor)
        XCTAssertEqual(store.agentSurface, .hidden)
        XCTAssertFalse(store.keepFloatingSelectionForAnswer)
    }

    func testExcerptsFollowDocumentPositionsInsteadOfCaptureTime() {
        let later = SelectionRemarkRecord(
            selectionText: "后段", remarkText: "", source: .document, ownerTitle: "文稿",
            documentAnchor: SelectionDocumentAnchor(text: SelectionTextAnchor(startOffset: 20, endOffset: 22))
        )
        var earlier = later
        earlier.id = UUID()
        earlier.documentAnchor = SelectionDocumentAnchor(text: SelectionTextAnchor(startOffset: 0, endOffset: 2))
        earlier.createdAt = later.createdAt.addingTimeInterval(10)
        var unlocated = later
        unlocated.id = UUID()
        unlocated.documentAnchor = nil
        XCTAssertEqual([later, unlocated, earlier].sorted(by: SelectionRemarkRecord.inDocumentOrder).map(\.id), [earlier.id, later.id, unlocated.id])

        earlier.documentAnchor = SelectionDocumentAnchor(pdf: PDFSelectionAnchor(pageIndex: 1, lineRects: [SelectionRect(x: 20, y: 500, width: 50, height: 16)]))
        var lower = later
        lower.documentAnchor = SelectionDocumentAnchor(pdf: PDFSelectionAnchor(pageIndex: 1, lineRects: [SelectionRect(x: 20, y: 100, width: 50, height: 16)]))
        var nextPage = unlocated
        nextPage.documentAnchor = SelectionDocumentAnchor(pdf: PDFSelectionAnchor(pageIndex: 2, lineRects: [SelectionRect(x: 20, y: 600, width: 50, height: 16)]))
        XCTAssertEqual([nextPage, lower, earlier].sorted(by: SelectionRemarkRecord.inDocumentOrder).map(\.id), [earlier.id, lower.id, nextPage.id])
    }

    func testReturningFromBookOpensSourceAndCarriesItsExactAnchor() throws {
        let (root, store) = makeStore()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let file = root.appendingPathComponent("source.md")
        try "同一句\n\n第二处同一句".write(to: file, atomically: true, encoding: .utf8)
        let item = makeItem("source", "文稿", kind: .markdown, urlPath: file.path)
        store.importedItems = [item]
        let record = SelectionRemarkRecord(
            selectionText: "同一句", remarkText: "批注", source: .document, ownerTitle: item.title, itemID: item.id,
            documentAnchor: SelectionDocumentAnchor(text: SelectionTextAnchor(startOffset: 6, endOffset: 9))
        )
        store.selectionRemarkRecords = [record]
        store.openExcerptBook(courseID: nil, at: record.id)
        store.openExcerptSource(record)

        XCTAssertFalse(store.excerptBookPresented)
        XCTAssertEqual(store.selectedMaterialItem?.id, item.id)
        let request = try XCTUnwrap(store.excerptRevealRequest)
        XCTAssertEqual(request.recordID, record.id)
        store.excerptRevealRequest = nil
        let reference = "weibei-source://excerpt/\(record.id.uuidString)"
        XCTAssertTrue(store.openSourceReference(reference))
        XCTAssertEqual(store.excerptRevealRequest?.recordID, record.id)

        // A link tapped in chat carries a URL. The same link in a note arrives as text.
        let other = makeItem("unrelated", "excerpt", kind: .markdown)
        store.importedItems.append(other)
        store.select(itemID: other.id)
        store.excerptRevealRequest = nil
        XCTAssertTrue(store.openSourceReference(try XCTUnwrap(URL(string: reference))))
        XCTAssertEqual(store.selectedMaterialItem?.id, item.id)
        XCTAssertEqual(store.excerptRevealRequest?.recordID, record.id)
        XCTAssertFalse(store.openSourceReference("weibei-source://excerpt/\(UUID().uuidString)"))
        XCTAssertFalse(store.openSourceReference("weibei-source://missing/excerpt"))
        XCTAssertFalse(store.openSourceReference("weibei-source-group://excerpt"))
        XCTAssertEqual(store.selectedMaterialItem?.id, item.id)
        XCTAssertNil(store.sourceChoices)
        let json = selectionRemarkMarksJSON([record], activeID: record.id, revealRequest: request)
        let marks = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [[String: Any]])
        XCTAssertEqual(marks.first?["reveal"] as? String, request.id.uuidString)
        XCTAssertEqual((marks.first?["anchor"] as? [String: Int])?["startOffset"], 6)
        XCTAssertEqual(marks.first?["active"] as? Bool, true)
        XCTAssertNil(store.noteEditorCommand, "Returning to a source must not insert anything into a note")
        store.openExcerptSource(record)
        XCTAssertNotEqual(store.excerptRevealRequest?.id, request.id, "Returning again must issue a fresh scroll request")
    }

    func testPendingRemarkKeepsTheSubmittedPassageWhenSelectionChanges() {
        let (_, store) = makeStore()
        let courseID = UUID()
        let submitted = SelectionContext(text: "提交时的文段", source: .document, ownerTitle: "文稿 A", itemID: "a")
        let newer = SelectionContext(text: "随后选中的文段", source: .document, ownerTitle: "文稿 B", itemID: "b")
        store.selectionContext = newer
        store.activeCourseID = UUID()

        let completed = expectation(description: "submitted excerpt saved")
        Task { @MainActor in
            let saved = await store.saveSelectionRemark("批注", for: submitted, courseID: courseID)
            XCTAssertTrue(saved)
            completed.fulfill()
        }
        wait(for: [completed], timeout: 5)
        XCTAssertEqual(store.excerpts(in: courseID).first?.itemID, "a")
        XCTAssertEqual(store.selectionContext?.id, newer.id)
    }

    func testRepeatedPassagesStayIndependentAndRemarkFailureKeepsDraft() throws {
        struct CannotWrite: Error {}
        let root = makeTempRoot()
        let store = WorkspaceStore(
            workspaceDirectory: root,
            workspaceSnapshotWriter: { _, _ in throw CannotWrite() },
            startsAtBlankEntries: true,
            startsCourseFileMaintenance: false
        )
        store.interaction.selectionNoteDraft = "还没写入的批注"
        for start in [0, 20] {
            let selection = SelectionContext(
                text: "同一句", source: .document, ownerTitle: "一篇文稿", itemID: "same.md",
                documentAnchor: SelectionDocumentAnchor(text: SelectionTextAnchor(startOffset: start, endOffset: start + 3))
            )
            store.selectionContext = selection
            _ = try store.beginOrReuseSelectionAskThread(for: selection)
            XCTAssertFalse(saveRemark(store.interaction.selectionNoteDraft, in: store))
        }
        XCTAssertEqual(store.selectionAskThreads.count, 2)
        XCTAssertEqual(store.selectionRemarkRecords.count, 2)
        XCTAssertEqual(store.interaction.selectionNoteDraft, "还没写入的批注")
        XCTAssertNil(store.noteEditorCommand)

        let record = store.selectionRemarkRecords[0]
        let focusRequest = store.paneState.focusRequest
        store.openSelectionRemarkRecord(record.id.uuidString, anchor: SelectionPopoverAnchor(x: 300, y: 180))
        XCTAssertEqual(store.selectionContext?.id, record.id)
        XCTAssertEqual(store.selectionAnchor?.y, 180)
        XCTAssertTrue(store.keepFloatingSelectionForAnswer)
        XCTAssertEqual(store.interaction.selectionNoteDraft, "还没写入的批注", "Viewing a saved remark must preserve the unsubmitted draft")
        XCTAssertEqual(store.paneState.focusRequest, focusRequest, "Viewing a remark must not request input focus")
        store.updateSelection("", source: .note)
        XCTAssertEqual(store.selectionContext?.id, record.id, "An unrelated pane losing selection must not dismiss the open remark")
        store.openExcerptBook(courseID: store.excerptCourseID(for: record), at: record.id)
        XCTAssertTrue(store.excerptBookPresented)
        XCTAssertEqual(store.excerptBookTargetRecordID, record.id)
        XCTAssertFalse(store.keepFloatingSelectionForAnswer)
    }

    func testEmptyAskThreadIsUnmarkedAndDeletingItPersistsWithoutRemovingTheParentChat() throws {
        let (root, store) = makeStore()
        let parent = try XCTUnwrap(store.createStudySession(courseID: nil))
        store.appendAgentMessage(AgentMessage(role: .user, text: "父对话里的问题", source: nil))
        let selection = SelectionContext(
            text: "只点了问", source: .document, ownerTitle: "文稿", itemID: "doc",
            documentAnchor: SelectionDocumentAnchor(text: SelectionTextAnchor(startOffset: 0, endOffset: 4))
        )
        let thread = try store.beginOrReuseSelectionAskThread(for: selection)
        let threadIndex = try XCTUnwrap(store.selectionAskThreads.firstIndex(where: { $0.id == thread.id }))
        store.selectionAskThreads[threadIndex].parentSessionID = parent.id
        XCTAssertTrue(store.markedSelectionAskThreads(forItemID: "doc").isEmpty)
        store.selectionAskThreads[threadIndex].messageIDs = [UUID()]
        XCTAssertEqual(store.markedSelectionAskThreads(forItemID: "doc").map(\.id), [thread.id])

        store.deleteSelectionAskThread(thread.id)
        XCTAssertFalse(store.selectionAskThreads.contains(where: { $0.id == thread.id }))
        XCTAssertFalse(store.studySessions.contains(where: { $0.id == thread.id }))
        XCTAssertTrue(store.studySessions.contains(where: { $0.id == parent.id }))
        XCTAssertEqual(store.pendingDeletions.count, 1)
        XCTAssertTrue(store.transientNoteStatus?.contains(store.pendingDeletions.last?.subject ?? "") == true)

        store.undoPendingDeletion()
        XCTAssertTrue(store.selectionAskThreads.contains(where: { $0.id == thread.id }))
        XCTAssertTrue(store.pendingDeletions.isEmpty)

        store.deleteSelectionAskThread(thread.id)
        XCTAssertTrue(store.flushPendingWorkspaceSave())
        let reopened = openStore(at: root)
        XCTAssertFalse(reopened.selectionAskThreads.contains(where: { $0.id == thread.id }))
        XCTAssertTrue(reopened.studySessions.contains(where: { $0.id == parent.id }))
    }

    func testDeletionUndoBelongsOnlyToTheVisibleDeletionAndUnwindsInOrder() {
        let (_, store) = makeStore()
        let records = ["文稿甲", "文稿乙"].map { SelectionRemarkRecord(selectionText: "原句", remarkText: "", source: .document, ownerTitle: $0) }
        store.selectionRemarkRecords = records
        store.deleteExcerpt(records[0].id)
        store.deleteExcerpt(records[1].id)
        XCTAssertEqual(store.pendingDeletions.count, 2)
        XCTAssertTrue(store.transientNoteStatus?.contains("文稿乙") == true)
        store.undoPendingDeletion()
        XCTAssertEqual(store.selectionRemarkRecords, [records[1]])
        XCTAssertTrue(store.transientNoteStatus?.contains("文稿甲") == true)
        store.showTransientNoteStatus("导入完成")
        store.undoPendingDeletion()
        XCTAssertTrue(store.pendingDeletions.isEmpty)
        XCTAssertEqual(store.transientNoteStatus, "导入完成")
        XCTAssertEqual(store.selectionRemarkRecords, [records[1]])
        store.deleteExcerpt(records[1].id)
        store.dismissTransientNoteStatus()
        XCTAssertTrue(store.pendingDeletions.isEmpty)
    }

    func testRemarkDraftFollowsSelectionAnchorAndExcerptInsertsWithoutReplacing() throws {
        let (root, store) = makeStore()
        let firstAnchor = SelectionDocumentAnchor(text: SelectionTextAnchor(startOffset: 0, endOffset: 2))
        let secondAnchor = SelectionDocumentAnchor(text: SelectionTextAnchor(startOffset: 8, endOffset: 10))
        store.updateSelection("同一句", source: .document, anchor: SelectionPopoverAnchor(x: 10, y: 10), documentAnchor: firstAnchor)
        store.interaction.selectionNoteDraft = "草稿甲"
        store.updateSelection("同一句", source: .document, anchor: SelectionPopoverAnchor(x: 20, y: 20), documentAnchor: secondAnchor)
        XCTAssertEqual(store.interaction.selectionNoteDraft, "")
        store.interaction.selectionNoteDraft = "草稿乙"
        store.updateSelection(
            "同一句", source: .document, anchor: SelectionPopoverAnchor(x: 10, y: 12),
            documentAnchor: SelectionDocumentAnchor(text: SelectionTextAnchor(startOffset: 0, endOffset: 2))
        )
        XCTAssertEqual(store.interaction.selectionNoteDraft, "草稿甲")
        store.updateSelection("同一句", source: .document, anchor: SelectionPopoverAnchor(x: 20, y: 22), documentAnchor: secondAnchor)
        XCTAssertEqual(store.interaction.selectionNoteDraft, "草稿乙")

        let record = SelectionRemarkRecord(selectionText: "摘抄原文", remarkText: "批注一句", source: .document, ownerTitle: "文稿")
        store.selectionRemarkRecords = [record]
        store.insertExcerptIntoCurrentNote(record)
        let command = try XCTUnwrap(store.noteEditorCommand)
        XCTAssertEqual(command.kind, .insertMarkdown)
        XCTAssertTrue(command.markdown.contains("摘抄原文"))
        XCTAssertTrue(command.markdown.contains("批注一句"))
        XCTAssertTrue(command.markdown.contains("weibei-source://excerpt/\(record.id.uuidString)"))

        store.deleteExcerpt(record.id)
        XCTAssertTrue(store.selectionRemarkRecords.isEmpty)
        XCTAssertTrue(store.flushPendingWorkspaceSave())
        let reopened = openStore(at: root)
        XCTAssertTrue(reopened.selectionRemarkRecords.isEmpty)
        store.undoPendingDeletion()
        XCTAssertEqual(store.selectionRemarkRecords.map(\.id), [record.id])
    }

    // MARK: - Helpers

    private func makeTempRoot() -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }

    private func openStore(at root: URL, startsAtBlankEntries: Bool = true) -> WorkspaceStore {
        WorkspaceStore(workspaceDirectory: root, startsAtBlankEntries: startsAtBlankEntries, startsCourseFileMaintenance: false)
    }

    private func makeStore(configureOpenAI: Bool = false) -> (URL, WorkspaceStore) {
        let root = makeTempRoot()
        let store = openStore(at: root)
        if configureOpenAI {
            store.agentProviderID = .openai
            store.modelName = "gpt-5.6-sol"
        }
        return (root, store)
    }

    private func makeItem(_ id: String, _ title: String, kind: StudyItemKind, urlPath: String? = nil, storage: StudyItemStorage? = nil) -> StudyItem {
        StudyItem(id: id, title: title, subtitle: "", kind: kind, urlPath: urlPath, isSample: false, storage: storage)
    }

    private func makeSharedPDFCoursesStore() -> (WorkspaceStore, Course, Course, StudyItem) {
        let (_, store) = makeStore()
        let courseA = Course(id: UUID(), title: "课程 A")
        let courseB = Course(id: UUID(), title: "课程 B")
        let material = makeItem("shared-pdf", "共用材料", kind: .pdf)
        store.importedItems = [material]
        store.courses = [courseA, courseB]
        store.courseItemMemberships = [
            CourseItemMembership(courseID: courseA.id, itemID: material.id),
            CourseItemMembership(courseID: courseB.id, itemID: material.id)
        ]
        store.activeCourseID = courseA.id
        store.select(itemID: material.id)
        return (store, courseA, courseB, material)
    }

    private func waitForAgentRun(_ sessionID: UUID, in store: WorkspaceStore) {
        let done = expectation(description: "agent run completed")
        Task { @MainActor in
            await store.agentRuns[sessionID]?.agentRequestTask?.value
            done.fulfill()
        }
        wait(for: [done], timeout: 10)
    }

    private func attachHangingRun(chatID: UUID, in store: WorkspaceStore) -> (run: AgentConversationRun, task: Task<Void, Never>, finish: () -> Void) {
        let (stream, continuation) = AsyncStream<Void>.makeStream()
        let task = Task { for await _ in stream {} }
        let run = AgentConversationRun(chatID: chatID)
        run.agentRequestTask = task
        store.agentRuns[chatID] = run
        return (run, task, {
            continuation.finish()
            task.cancel()
        })
    }

    private func mountFloatingAgent(for store: WorkspaceStore, expanded: Binding<Bool>, height: CGFloat) -> (NSHostingView<AnyView>, NSWindow) {
        let view = AnyView(
            FloatingSelectionAgentView(
                expanded: expanded, placedOrigin: .constant(nil), canvasSize: CGSize(width: 800, height: 600), topInset: 0
            )
            .environmentObject(store).environmentObject(store.paneState).environmentObject(store.interaction)
        )
        let host = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: height), styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        return (host, window)
    }

    private func pumpLayout(_ host: NSView, until condition: () -> Bool) {
        for _ in 0..<20 {
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
            if condition() { break }
        }
    }
}

@MainActor
extension XCTestCase {
    // WorkspaceStore has synchronous startup file operations; construct it outside an async task.
    func saveRemark(_ text: String, in store: WorkspaceStore) -> Bool {
        guard let selection = store.selectionContext else { return false }
        let courseID = store.activeCourseID
        let completed = expectation(description: "remark persistence completed")
        var saved = false
        Task { @MainActor in
            saved = await store.saveSelectionRemark(text, for: selection, courseID: courseID)
            completed.fulfill()
        }
        wait(for: [completed], timeout: 5)
        return saved
    }
}
