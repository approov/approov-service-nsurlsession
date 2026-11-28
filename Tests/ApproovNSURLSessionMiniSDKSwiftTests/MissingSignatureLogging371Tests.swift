// MIT License
//
// Copyright (c) 2026-present, Approov Ltd.
//
// Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated documentation files
// (the "Software"), to deal in the Software without restriction, including without limitation the rights to use, copy, modify, merge,
// publish, distribute, sublicense, and/or sell copies of the Software, and to permit persons to whom the Software is furnished to do so,
// subject to the following conditions:
//
// The above copyright notice and this permission notice shall be included in all copies or substantial portions of the Software.
//
// THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF
// MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR
// ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH
// THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.

import XCTest
import Foundation
import Approov
import MiniSDKTestSupport
@testable import ApproovNSURLSession
import ApproovNSURLSessionObjC

/// A signature that cannot be produced is left out, and the line saying so is written once per process
/// at a higher level, then at debug level.
final class MissingSignatureLogging371Tests: XCTestCase {
    private var base: String!
    private var log: LogCollector!

    override func setUpWithError() throws {
        try super.setUpWithError()
        base = try testTargetURLString()
        try startProtectedTest()
        ApproovDefaultMessageSigning.resetMissingSignatureLogsForTesting()
        log = LogCollector(level: .debug)
    }

    override func tearDown() {
        endProtectedTest()
        ApproovDefaultMessageSigning.resetMissingSignatureLogsForTesting()
        super.tearDown()
    }

    // sends one request with a signer for both signatures, the given ones being unavailable
    @discardableResult
    private func send(installMissing: Bool, accountMissing: Bool) throws -> URLRequest {
        var signer = ApproovDefaultMessageSigning().setDefaultFactory(
            ApproovDefaultMessageSigning.generateDefaultSignatureParametersFactory().setUseInstallAndAccountMessageSigning())
        if installMissing { signer = signer.setInstallMessageSignatureProviderForTesting { _ in "not-base64" } }
        if accountMissing { signer = signer.setAccountMessageSignatureProviderForTesting { _ in "not-base64" } }
        ApproovService.setServiceMutator(signer)
        let outcome = protect(URLRequest(url: try XCTUnwrap(URL(string: base + "/a"))))
        XCTAssertNil(outcome.error, String(describing: outcome.error))
        return try XCTUnwrap(outcome.request)
    }

    func testAMissingInstallSignatureWarnsOnceThenLogsAtDebug() throws {
        let request = try send(installMissing: true, accountMissing: false)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Signature")?.hasPrefix("account="), true)
        try send(installMissing: true, accountMissing: false)
        XCTAssertEqual(log.levels(containing: "install message signature unavailable, signed without it"), [.warning, .debug])
        XCTAssertTrue(log.levels(containing: "account message signature").isEmpty)
    }

    func testAMissingAccountSignatureWarnsOnceThenLogsAtDebug() throws {
        try send(installMissing: false, accountMissing: true)
        try send(installMissing: false, accountMissing: true)
        XCTAssertEqual(log.levels(containing: "account message signature unavailable, signed without it"), [.warning, .debug])
        XCTAssertTrue(log.levels(containing: "install message signature").isEmpty)
    }

    func testBothMissingLogsAnErrorOnceThenDebugAndSendsUnsigned() throws {
        let request = try send(installMissing: true, accountMissing: true)
        XCTAssertNil(request.value(forHTTPHeaderField: "Signature"))
        try send(installMissing: true, accountMissing: true)
        let text = "no message signature could be produced, proceeding unsigned: install signature unavailable: account signature unavailable"
        XCTAssertEqual(log.levels(containing: text), [.error, .debug])
        XCTAssertTrue(log.levels(containing: "signed without it").isEmpty)
    }

    func testResetRestoresTheFirstTimeBehaviour() throws {
        try send(installMissing: true, accountMissing: false)
        try send(installMissing: true, accountMissing: false)
        ApproovDefaultMessageSigning.resetMissingSignatureLogsForTesting()
        try send(installMissing: true, accountMissing: false)
        XCTAssertEqual(log.levels(containing: "install message signature unavailable, signed without it"), [.warning, .debug, .warning])
    }

    func testTheMissingLinesFollowTheLoggingLevel() throws {
        ApproovService.setLoggingLevel(.error)
        try send(installMissing: true, accountMissing: false)
        XCTAssertTrue(log.levels(containing: "install message signature").isEmpty, "a warning was written at the error level")
    }
}
