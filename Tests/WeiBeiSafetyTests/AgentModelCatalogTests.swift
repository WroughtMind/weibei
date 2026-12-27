import Foundation
import XCTest
@testable import WeiBei
import WeiBeiCore

final class AgentModelCatalogTests: XCTestCase {
    @MainActor
    func testProbeReportsCertificateRejectionAndCanRetry() async {
        var reject = true
        let account = AgentAccountService(modelCatalogLoader: { _, _ in
            if reject { throw URLError(.serverCertificateUntrusted) }
            return .init(ids: ["model"], reasoningLevels: [:])
        })
        let result = await account.probeConnection(provider: .deepseek, baseURL: "", authMethod: .apiKey)
        XCTAssertEqual(result, .failure(.secureConnection(.certificateRejected)))
        XCTAssertTrue(account.modelListCanRetry)
        XCTAssertNotNil(account.modelListMessage)
        reject = false
        let retry = await account.probeConnection(provider: .deepseek, baseURL: "", authMethod: .apiKey)
        XCTAssertEqual(retry, .success(1))
        XCTAssertNil(account.modelListFailure)
    }

    @MainActor
    func testEmptyProbePublishesRetryableCatalogRatherThanAuthenticationFailure() async throws {
        let account = AgentAccountService(modelCatalogLoader: { _, _ in
            .init(ids: [], reasoningLevels: [:])
        })
        let result = await account.probeConnection(provider: .openaiCodex, baseURL: "", authMethod: .subscription)
        XCTAssertEqual(result, .success(0))
        XCTAssertNil(account.modelListFailure)
        XCTAssertNotNil(account.modelListMessage)
        XCTAssertTrue(account.modelListCanRetry)
        XCTAssertFalse(account.isRefreshingModels)
    }

    @MainActor
    func testOlderCatalogRequestCannotReplaceNewerConnectionCatalog() async throws {
        var pending: [CheckedContinuation<AgentAccountService.ModelCatalog, Error>] = []
        let account = AgentAccountService(modelCatalogLoader: { _, _ in
            try await withCheckedThrowingContinuation { pending.append($0) }
        })
        let old = Task { await account.probeConnection(provider: .openai, baseURL: "", authMethod: .apiKey) }
        let firstDeadline = Date().addingTimeInterval(5)
        while pending.count < 1 && Date() < firstDeadline { await Task.yield() }
        guard pending.count == 1 else { old.cancel(); return XCTFail("First synthetic catalog request did not start") }
        let current = Task { await account.probeConnection(provider: .anthropic, baseURL: "", authMethod: .apiKey) }
        let secondDeadline = Date().addingTimeInterval(5)
        while pending.count < 2 && Date() < secondDeadline { await Task.yield() }
        guard pending.count == 2 else {
            old.cancel(); current.cancel()
            pending[0].resume(throwing: CancellationError())
            return XCTFail("Second synthetic catalog request did not start")
        }
        pending[1].resume(returning: .init(ids: ["newer-model"], reasoningLevels: [:]))
        let currentResult = await current.value
        XCTAssertEqual(currentResult, .success(1))
        pending[0].resume(returning: .init(ids: ["obsolete-model"], reasoningLevels: [:]))
        let oldResult = await old.value
        XCTAssertEqual(oldResult, .failure(.superseded))
        XCTAssertEqual(account.models(provider: .anthropic), ["newer-model"])
        XCTAssertTrue(account.models(provider: .openai).isEmpty)
    }

    @MainActor
    func testSwitchingToCodexSupersedesAnotherProvidersPendingCatalog() async throws {
        var pending: [CheckedContinuation<AgentAccountService.ModelCatalog, Error>] = []
        let account = AgentAccountService(modelCatalogLoader: { _, _ in
            try await withCheckedThrowingContinuation { pending.append($0) }
        })
        account.refreshModels(provider: .openai, baseURL: "", authMethod: .apiKey)
        let firstDeadline = Date().addingTimeInterval(5)
        while pending.count < 1 && Date() < firstDeadline { await Task.yield() }
        guard pending.count == 1 else { return XCTFail("First synthetic request did not start") }
        account.refreshModels(provider: .openaiCodex, baseURL: "", authMethod: .subscription)
        let secondDeadline = Date().addingTimeInterval(5)
        while pending.count < 2 && Date() < secondDeadline { await Task.yield() }
        guard pending.count == 2 else {
            pending[0].resume(throwing: CancellationError())
            return XCTFail("The cold Codex lookup was incorrectly blocked by another provider")
        }
        pending[1].resume(returning: .init(ids: ["codex-model"], reasoningLevels: ["codex-model": ["low", "high"]]))
        let publishDeadline = Date().addingTimeInterval(5)
        while account.isRefreshingModels && Date() < publishDeadline { await Task.yield() }
        XCTAssertFalse(account.isRefreshingModels)
        pending[0].resume(returning: .init(ids: ["obsolete-openai-model"], reasoningLevels: [:]))
        await Task.yield()
        XCTAssertEqual(account.models(provider: .openaiCodex), ["codex-model"])
        XCTAssertEqual(account.reasoningLevels(provider: .openaiCodex, model: "codex-model"), ["low", "high"])
    }

}
