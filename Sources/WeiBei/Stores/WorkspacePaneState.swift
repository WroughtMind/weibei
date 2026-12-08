import Combine
import Foundation
import WeiBeiCore

@MainActor
final class WorkspacePaneState: ObservableObject {
    private var showReaderValue = true, showAgentValue = true, showNotesValue = true
    private(set) var centersInitialAgentComposer = false
    var showReader: Bool { get { showReaderValue } set { setDocumentPanes(reader: newValue, agent: showAgentValue, notes: showNotesValue) } }
    var showAgent: Bool { get { showAgentValue } set { setDocumentPanes(reader: showReaderValue, agent: newValue, notes: showNotesValue) } }
    var showNotes: Bool { get { showNotesValue } set { setDocumentPanes(reader: showReaderValue, agent: showAgentValue, notes: newValue) } }

    @Published var showDocumentSearch = false
    @Published var searchFocusRequest = 0
    @Published var readerSearchResults: [ReaderSearchResult] = []
    @Published var readerSearchResultIndex = -1
    @Published var readerSearchResultQuery = ""
    @Published var readerSearchResultMaterialID: String?
    @Published var readerSearchNavigationRequest = 0
    @Published var readerSearchSessionID = 0
    @Published var readerSearchReturnRequest = 0
    @Published private(set) var readerSearchCanReturn = false
    var readerSearchRequestedIndex = 0, pendingFirstReaderMatch = false
    private var readerSearchOriginMaterialID: String?
    private(set) var lastContentPane: PaneFocus = .reader
    @Published var focusedPane: PaneFocus = .reader {
        didSet { if focusedPane == .reader || focusedPane == .notes { lastContentPane = focusedPane } }
    }
    @Published var focusRequest = 0

    func resetReaderSearchSession() {
        readerSearchSessionID &+= 1
        endReaderSearchSession()
    }
    func endReaderSearchSession() { (readerSearchCanReturn, readerSearchOriginMaterialID, readerSearchResultIndex) = (false, nil, -1) }
    func canReturnToReaderSearchOrigin(for materialID: String?) -> Bool { readerSearchCanReturn && readerSearchOriginMaterialID == materialID }

    func adoptReaderSearchResults(_ results: [ReaderSearchResult], reportedIndex: Int, query: String, materialID: String) {
        (readerSearchResults, readerSearchResultIndex, readerSearchResultQuery, readerSearchResultMaterialID) = (results, reportedIndex, query, materialID)
        guard pendingFirstReaderMatch else { return }
        pendingFirstReaderMatch = false
        if reportedIndex < 0, !results.isEmpty { selectReaderSearchResult(0) }
    }
    func selectReaderSearchResult(_ index: Int) {
        guard readerSearchResults.indices.contains(index) else { return }
        if readerSearchOriginMaterialID != readerSearchResultMaterialID {
            readerSearchSessionID &+= 1
            readerSearchOriginMaterialID = readerSearchResultMaterialID
        }
        (readerSearchCanReturn, readerSearchResultIndex, readerSearchRequestedIndex) = (true, index, index)
        readerSearchNavigationRequest &+= 1
    }
    func returnToReaderSearchOrigin() {
        guard readerSearchCanReturn else { return }
        endReaderSearchSession()
        readerSearchReturnRequest &+= 1
        searchFocusRequest &+= 1
    }

    func setDocumentPanes(reader: Bool, agent: Bool, notes: Bool) {
        guard showReaderValue != reader || showAgentValue != agent || showNotesValue != notes else { return }
        let opensFromEmpty = agent && !reader && !notes && !showReaderValue && !showAgentValue && !showNotesValue
        objectWillChange.send()
        (showReaderValue, showAgentValue, showNotesValue, centersInitialAgentComposer) = (reader, agent, notes, opensFromEmpty)
    }
    func dockInitialAgentComposer() {
        guard centersInitialAgentComposer else { return }
        objectWillChange.send()
        centersInitialAgentComposer = false
    }
}

struct PaneExpansionRequest: Equatable {
    let id = UUID()
    let role: WorkspacePaneRole, onCompleted: (() -> Void)?
    static func == (lhs: PaneExpansionRequest, rhs: PaneExpansionRequest) -> Bool { lhs.id == rhs.id }
}
