import Combine
import Foundation
#if !targetEnvironment(macCatalyst)
import AppKit
import Sparkle
#endif
#if canImport(WeiBeiCore)
import WeiBeiCore
#endif

struct WeiBeiAvailableUpdate: Equatable {
    let version: String
    var releaseNotesLines: [String]
    let informationOnly: Bool
    let informationURL: URL?
    var publishedDate: Date? = nil

    private static let headings: Set<String> = [
        "新增", "改进", "修复", "本次更新", "破坏性变化", "破坏性变更", "迁移", "迁移说明", "已知问题",
        "New", "Improvements", "Fixed", "Fixes", "Breaking Changes", "Migration", "Known Issues",
    ]
    private static let headingTrim = CharacterSet(charactersIn: "：:"), displayTrim = CharacterSet(charactersIn: "# ")

    static func isHeading(_ line: String) -> Bool { line.hasPrefix("#") || headings.contains(line.trimmingCharacters(in: headingTrim)) }
    static func displayText(_ line: String) -> String { line.trimmingCharacters(in: displayTrim) }

    static func releaseNotesLines(from rawNotes: String?) -> [String] {
        guard var text = rawNotes?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return [] }
        let bulletTrim = CharacterSet(charactersIn: "-*• ")
        text = text
            .replacingOccurrences(of: "<h[1-6][^>]*>", with: "\n## ", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: "</(?:li|p|h[1-6])>|<br\\s*/?>", with: "\n", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        for (entity, decoded) in [("&amp;", "&"), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&nbsp;", " ")] {
            text = text.replacingOccurrences(of: entity, with: decoded)
        }
        return text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: bulletTrim) }.filter { !$0.isEmpty }
    }
}

@MainActor
final class WeiBeiUpdateService: NSObject, ObservableObject {
    enum Status: String, Equatable { case idle, checking, available, downloading, extracting, ready, saving, installing, upToDate, failed }

    @Published private(set) var status: Status = .idle
    @Published private(set) var availableUpdate: WeiBeiAvailableUpdate?
    @Published private(set) var downloadProgress: Double?
    @Published private(set) var errorDescription: String?
    @Published private(set) var toolbarFocusRequest = 0

    static let pendingInstallationBuildKey = "WeiBeiPendingUpdateBuild", pendingInstallationVersionKey = "WeiBeiPendingUpdateVersion"
    var prepareForInstallation: (@MainActor () async -> Bool)?
    var isBusy: Bool { [.checking, .downloading, .extracting, .saving, .installing].contains(status) }
    var showsToolbarControl: Bool { availableUpdate != nil && ![.idle, .checking, .upToDate].contains(status) }

    func actionLabel(english: Bool) -> String {
        let pair: (String, String) = switch status {
        case .ready: ("安装并重启", "Install and Relaunch")
        case .downloading: ("下载中", "Downloading")
        case .extracting: ("准备中", "Preparing")
        case .saving: ("正在保存", "Saving")
        case .installing: ("安装中", "Installing")
        case .failed: ("重试", "Retry")
        default: availableUpdate?.informationOnly == true ? ("查看更新", "View Update") : ("下载更新", "Download Update")
        }
        return english ? pair.1 : pair.0
    }

    nonisolated static func installLocationIssue(bundleURL: URL, isReadOnlyVolume: Bool? = nil, english: Bool = false) -> String? {
        guard isReadOnlyVolume == true || bundleURL.pathComponents.contains("AppTranslocation") else { return nil }
        return english
            ? "WeiBei is running from a read-only volume or a temporary macOS location. Drag WeiBei into Applications, open it there, then check for updates."
            : "当前正在安装盘或系统临时隔离位置运行，请先把「魏碑」拖入「应用程序」文件夹后再检查更新。"
    }

    private func canUpdateInPlace() -> Bool {
        let url = Bundle.main.bundleURL
        let volume = try? url.resourceValues(forKeys: [.volumeIsReadOnlyKey])
#if targetEnvironment(macCatalyst)
        let english = AppDelegate.workspace.interfaceLanguage == .english
#else
        let english = !(Locale.preferredLanguages.first?.hasPrefix("zh") ?? true)
#endif
        guard let issue = Self.installLocationIssue(bundleURL: url, isReadOnlyVolume: volume?.volumeIsReadOnly,
                                                  english: english) else { return true }
        errorDescription = issue
        status = .failed
#if targetEnvironment(macCatalyst)
        // A menu-bar check can fail before there is an update to show in the toolbar.
        if !AppDelegate.workspace.settingsPresented && availableUpdate == nil {
            AppDelegate.workspace.showImportantOperationError(issue)
        }
#endif
        return false
    }

#if targetEnvironment(macCatalyst)
    override init() {
        super.init()
        CatalystDesktopWindow.shared.observeUpdates { [weak self] snapshot in
            guard let self else { return }
            let update = (snapshot["version"] as? String).map {
                WeiBeiAvailableUpdate(
                    version: $0, releaseNotesLines: snapshot["notes"] as? [String] ?? [],
                    informationOnly: snapshot["informationOnly"] as? Bool ?? false,
                    informationURL: snapshot["informationURL"] as? URL, publishedDate: snapshot["date"] as? Date
                )
            }
            let progress = snapshot["progress"] as? Double, error = snapshot["error"] as? String
            let next = Status(rawValue: snapshot["status"] as? String ?? "") ?? .failed
            if availableUpdate != update { availableUpdate = update }
            if downloadProgress != progress { downloadProgress = progress }
            if errorDescription != error { errorDescription = error }
            if status != next { status = next }
            if let focus = snapshot["focus"] as? Int, toolbarFocusRequest != focus { toolbarFocusRequest = focus }
        }
    }
    func checkForUpdates() {
        guard showsToolbarControl || (!isBusy && canUpdateInPlace()) else { return }
        CatalystDesktopWindow.shared.checkForUpdates()
    }
    func installAvailableUpdate() {
        guard let update = availableUpdate, !isBusy, update.informationOnly || canUpdateInPlace() else { return }
        CatalystDesktopWindow.shared.installAvailableUpdate { [weak self] completion in
            Task { @MainActor in completion(await self?.prepareForInstallation?() ?? false) }
        }
    }
#else
    private lazy var updater = SPUUpdater(hostBundle: .main, applicationBundle: .main, userDriver: self, delegate: nil)
    private var updateChoiceReply: ((SPUUserUpdateChoice) -> Void)?
    private var readyToInstall = false, retryInstallWhenFound = false
    private var targetBuild: String?
    private var receivedBytes: UInt64 = 0, expectedBytes: UInt64 = 0

    override convenience init() { self.init(startsUpdater: true) }
    init(startsUpdater: Bool, availableUpdate: WeiBeiAvailableUpdate? = nil) {
        super.init()
        self.availableUpdate = availableUpdate
        if startsUpdater { do { try updater.start() } catch { recordFailure(error) } }
    }

    func checkForUpdates() {
        if showsToolbarControl { return showUpdateInFocus() }
        // Sparkle can decline a check while a scheduled session is starting.
        // Only its user-initiated callback owns the transition to checking.
        guard !isBusy, canUpdateInPlace(), updater.canCheckForUpdates else { return }
        updater.checkForUpdates()
    }

    func installAvailableUpdate() {
        guard let update = availableUpdate, !isBusy else { return }
        if update.informationOnly {
            if let url = update.informationURL { NSWorkspace.shared.open(url) }
            return
        }
        guard canUpdateInPlace() else { return }
        errorDescription = nil
        if readyToInstall {
            status = .saving
            Task { @MainActor [weak self] in
                guard let self else { return }
                guard await prepareForInstallation?() == true else {
                    (errorDescription, status) = ("笔记与工作区尚未安全保存，请重试。", .failed)
                    return
                }
                guard readyToInstall, let reply = updateChoiceReply else { return }
                (readyToInstall, updateChoiceReply, status) = (false, nil, .installing)
                if let targetBuild {
                    UserDefaults.standard.set(targetBuild, forKey: Self.pendingInstallationBuildKey)
                    UserDefaults.standard.set(update.version, forKey: Self.pendingInstallationVersionKey)
                }
                reply(.install)
            }
            return
        }
        if let reply = updateChoiceReply {
            updateChoiceReply = nil
            (receivedBytes, expectedBytes, downloadProgress, status) = (0, 0, nil, .downloading)
            reply(.install)
        } else {
            guard !updater.sessionInProgress, updater.canCheckForUpdates else {
                (errorDescription, status) = ("上一次更新检查尚未结束，请稍后重试。", .failed)
                return
            }
            retryInstallWhenFound = true
            updater.checkForUpdates()
        }
    }

    private func refreshProgress() {
        downloadProgress = expectedBytes > 0 && receivedBytes <= expectedBytes ? Double(receivedBytes) / Double(expectedBytes) : nil
    }
    private func clearPendingInstallation(dismissIfReady: Bool) {
        if dismissIfReady, readyToInstall { updateChoiceReply?(.dismiss) }
        (updateChoiceReply, readyToInstall, retryInstallWhenFound) = (nil, false, false)
    }
    private func recordFailure(_ error: Error) {
        clearPendingInstallation(dismissIfReady: true)
        WeiBeiLog.workspace.error("code=updater_failed underlying=\(WeiBeiLog.code(error), privacy: .public)")
        (errorDescription, status) = (error.localizedDescription, .failed)
    }
#endif
}

#if !targetEnvironment(macCatalyst)
extension WeiBeiUpdateService: SPUUserDriver {
    func show(_ request: SPUUpdatePermissionRequest) async -> SUUpdatePermissionResponse {
        SUUpdatePermissionResponse(automaticUpdateChecks: true, automaticUpdateDownloading: false, sendSystemProfile: false)
    }
    func showUpdateInFocus() {
        if showsToolbarControl { toolbarFocusRequest &+= 1 }
    }
    func showUserInitiatedUpdateCheck(cancellation: @escaping () -> Void) {
        if retryInstallWhenFound { (downloadProgress, status) = (nil, .downloading) }
        else if availableUpdate == nil { (errorDescription, status) = (nil, .checking) }
    }
    func showUpdateFound(with item: SUAppcastItem, state: SPUUserUpdateState, reply: @escaping (SPUUserUpdateChoice) -> Void) {
        targetBuild = item.versionString
        availableUpdate = WeiBeiAvailableUpdate(
            version: item.displayVersionString, releaseNotesLines: WeiBeiAvailableUpdate.releaseNotesLines(from: item.itemDescription),
            informationOnly: item.isInformationOnlyUpdate, informationURL: item.infoURL, publishedDate: item.date
        )
        let shouldRetry = retryInstallWhenFound
        (errorDescription, retryInstallWhenFound) = (nil, false)
        if item.isInformationOnlyUpdate {
            status = .available
            reply(.dismiss)
        } else if state.stage == .installing {
            (readyToInstall, updateChoiceReply, status) = (true, reply, .ready)
        } else if shouldRetry {
            status = .downloading
            reply(.install)
        } else {
            (updateChoiceReply, status) = (reply, .available)
        }
    }
    func showUpdateReleaseNotes(with downloadData: SPUDownloadData) {
        guard let text = String(data: downloadData.data, encoding: .utf8), availableUpdate != nil else { return }
        let lines = WeiBeiAvailableUpdate.releaseNotesLines(from: text)
        if !lines.isEmpty { availableUpdate?.releaseNotesLines = lines }
    }
    func showUpdateReleaseNotesFailedToDownloadWithError(_ error: Error) { errorDescription = error.localizedDescription }
    func showUpdateNotFoundWithError(_ error: Error) async {
        let ns = error as NSError
        guard let reason = (ns.userInfo[SPUNoUpdateFoundReasonKey] as? NSNumber)?.int32Value,
              ns.domain == SUSparkleErrorDomain, ns.code == SUError.noUpdateError.rawValue,
              reason == SPUNoUpdateFoundReason.onLatestVersion.rawValue || reason == SPUNoUpdateFoundReason.onNewerThanLatestVersion.rawValue else {
            recordFailure(error)
            return
        }
        clearPendingInstallation(dismissIfReady: false)
        (availableUpdate, status) = (nil, .upToDate)
    }
    func showUpdaterError(_ error: Error) async { recordFailure(error) }
    func showDownloadDidStartExtractingUpdate() { status = .extracting }
    func showExtractionReceivedProgress(_ progress: Double) { status = .extracting }
    func showInstallingUpdate(withApplicationTerminated applicationTerminated: Bool, retryTerminatingApplication: @escaping () -> Void) { status = .installing }
    func showDownloadInitiated(cancellation: @escaping () -> Void) { (receivedBytes, expectedBytes, downloadProgress, status) = (0, 0, nil, .downloading) }
    func showDownloadDidReceiveExpectedContentLength(_ length: UInt64) {
        expectedBytes = length
        refreshProgress()
    }
    func showDownloadDidReceiveData(ofLength length: UInt64) {
        receivedBytes += length
        refreshProgress()
    }
    func showReadyToInstallAndRelaunch() async -> SPUUserUpdateChoice {
        await withCheckedContinuation { c in (readyToInstall, updateChoiceReply, status) = (true, { c.resume(returning: $0) }, .ready) }
    }
    func showUpdateInstalledAndRelaunched(_ relaunched: Bool) async { (availableUpdate, status) = (nil, .idle) }
    func dismissUpdateInstallation() {
        clearPendingInstallation(dismissIfReady: true)
        if status != .failed { status = availableUpdate == nil ? .idle : .available }
    }
}
#endif
