import XCTest
import Combine
import Sparkle
@testable import WeiBei

final class WeiBeiUpdateServiceTests: XCTestCase {
    func testUpdateLocationUsesVolumeAccessInsteadOfMountPointName() {
        let external = URL(fileURLWithPath: "/Volumes/Study/魏碑.app")
        XCTAssertNotNil(WeiBeiUpdateService.installLocationIssue(bundleURL: external, isReadOnlyVolume: true))
        XCTAssertNil(WeiBeiUpdateService.installLocationIssue(bundleURL: external, isReadOnlyVolume: false))
        XCTAssertNil(WeiBeiUpdateService.installLocationIssue(bundleURL: external))
    }

    func testTranslocatedBundleRequiresMovingEvenWithoutVolumeMetadata() {
        let temporary = URL(fileURLWithPath: "/private/var/folders/test/AppTranslocation/ABC/d/魏碑.app")
        let issue = WeiBeiUpdateService.installLocationIssue(bundleURL: temporary, english: true)
        XCTAssertNotNil(issue)
        XCTAssertNil(WeiBeiUpdateService.installLocationIssue(bundleURL: URL(fileURLWithPath: "/Applications/魏碑.app")))
        XCTAssertNil(WeiBeiUpdateService.installLocationIssue(bundleURL: URL(fileURLWithPath: "/Volumes/AppTranslocationBackup/魏碑.app")))
    }

    @MainActor func testCheckingBeginsOnlyWhenSparkleAcceptsTheRequest() {
        let service = WeiBeiUpdateService(startsUpdater: false)
        service.checkForUpdates()
        XCTAssertEqual(service.status, .idle)
        XCTAssertFalse(service.isBusy)
        service.showUserInitiatedUpdateCheck {}
        XCTAssertEqual(service.status, .checking)
        XCTAssertTrue(service.isBusy)
        service.dismissUpdateInstallation()
        XCTAssertFalse(service.isBusy)
    }

    @MainActor func testRecheckingAnOfferedUpdateNeverHidesItOrStartsAnotherSession() {
        let update = WeiBeiAvailableUpdate(version: "1.2.3", releaseNotesLines: ["Notes"], informationOnly: false, informationURL: nil)
        let service = WeiBeiUpdateService(startsUpdater: false, availableUpdate: update)
        service.dismissUpdateInstallation()
        XCTAssertTrue(service.showsToolbarControl)
        var statuses: [WeiBeiUpdateService.Status] = []
        let observation = service.$status.sink { statuses.append($0) }
        defer { observation.cancel() }
        service.checkForUpdates()
        XCTAssertEqual(service.toolbarFocusRequest, 1)
        let driver: SPUUserDriver = service
        driver.showUpdateInFocus?()
        XCTAssertEqual(service.toolbarFocusRequest, 2)
        XCTAssertFalse(statuses.contains(.checking))
        XCTAssertEqual(service.status, .available)
        XCTAssertEqual(service.availableUpdate, update)
        XCTAssertTrue(service.showsToolbarControl)
        XCTAssertFalse(service.isBusy)
    }

    @MainActor func testFocusDuringDownloadPreservesProgressAndDoesNotEnableAnotherClick() {
        let update = WeiBeiAvailableUpdate(version: "1.2.3", releaseNotesLines: [], informationOnly: false, informationURL: nil)
        let service = WeiBeiUpdateService(startsUpdater: false, availableUpdate: update)
        service.showDownloadInitiated {}
        service.showDownloadDidReceiveExpectedContentLength(200)
        service.showDownloadDidReceiveData(ofLength: 50)
        service.checkForUpdates()
        XCTAssertEqual(service.toolbarFocusRequest, 1)
        XCTAssertEqual(service.status, .downloading)
        XCTAssertTrue(service.showsToolbarControl && service.isBusy)
        XCTAssertEqual(service.downloadProgress, 0.25)
    }

    func testNotesKeepHeadingsAndEveryLateChange() {
        let details = (1...12).map { "<li>改动\($0)</li>" }.joined()
        let notes = WeiBeiAvailableUpdate.releaseNotesLines(from:
            "<h2>改进</h2><ul>\(details)</ul><h2>已知问题</h2><p>需要重新打开资料</p>")
        XCTAssertEqual(notes.count, 15)
        XCTAssertTrue(WeiBeiAvailableUpdate.isHeading(notes[0]))
        XCTAssertTrue(WeiBeiAvailableUpdate.isHeading(notes[13]))
        XCTAssertEqual(notes.last, "需要重新打开资料")
    }

    @MainActor func testProgressUsesBytesAndHandlesMissingOrChangedLength() {
        let service = WeiBeiUpdateService(startsUpdater: false)
        service.showDownloadDidReceiveData(ofLength: 20)
        XCTAssertNil(service.downloadProgress)
        service.showDownloadDidReceiveExpectedContentLength(100)
        XCTAssertEqual(service.downloadProgress, 0.2)
        service.showDownloadDidReceiveData(ofLength: 30)
        XCTAssertEqual(service.downloadProgress, 0.5)
        service.showDownloadDidReceiveExpectedContentLength(200)
        XCTAssertEqual(service.downloadProgress, 0.25)
        service.showDownloadDidReceiveExpectedContentLength(10)
        XCTAssertNil(service.downloadProgress)
    }

    @MainActor func testReadyWaitsForClickAndSuccessfulSaveBeforeRelaunch() async {
        let update = WeiBeiAvailableUpdate(version: "1.2.3", releaseNotesLines: [],
            informationOnly: false, informationURL: nil)
        let service = WeiBeiUpdateService(startsUpdater: false, availableUpdate: update)
        var saveCalls = 0
        var canSave = false
        service.prepareForInstallation = { saveCalls += 1; return canSave }
        let ready = expectation(description: "Update prepared without restarting")
        let observation = service.$status.sink { if $0 == .ready { ready.fulfill() } }
        let installation = Task { await service.showReadyToInstallAndRelaunch() }
        await fulfillment(of: [ready], timeout: 2)
        service.checkForUpdates()
        XCTAssertEqual(service.status, .ready)
        XCTAssertEqual(service.toolbarFocusRequest, 1)
        XCTAssertEqual(saveCalls, 0)
        XCTAssertFalse(service.isBusy)
        observation.cancel()

        let failed = expectation(description: "Save failure blocks restarting")
        let failureObservation = service.$status.sink { if $0 == .failed { failed.fulfill() } }
        service.installAvailableUpdate()
        await fulfillment(of: [failed], timeout: 2)
        XCTAssertEqual(saveCalls, 1)
        XCTAssertNotNil(service.errorDescription)
        XCTAssertEqual(service.availableUpdate, update)
        failureObservation.cancel()

        canSave = true
        service.installAvailableUpdate()
        let choice = await installation.value
        XCTAssertEqual(choice, .install)
        XCTAssertEqual(saveCalls, 2)
        XCTAssertEqual(service.status, .installing)
    }

    @MainActor func testCheckFailureIsNotReportedAsLatestVersion() async {
        let service = WeiBeiUpdateService(startsUpdater: false)
        await service.showUpdateNotFoundWithError(URLError(.notConnectedToInternet))
        XCTAssertEqual(service.status, .failed)
        XCTAssertNotNil(service.errorDescription)
    }
}
