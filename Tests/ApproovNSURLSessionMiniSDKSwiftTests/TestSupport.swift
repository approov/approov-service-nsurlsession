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
import Approov
import MiniSDKTestSupport
@testable import ApproovNSURLSession
import ApproovNSURLSessionObjC

// the account configuration every test initializes with, the same in all suites as the test SDK refuses
// a second initialization with a different configuration
let testAccountConfig = "#test-account#mAxOF0ekJUOC36J5XWmVmVipOcUoEdMjhPSp2FVtyTo="

// the protected test URL that CI gives
func testTargetURLString() throws -> String {
    return try XCTUnwrap(ProcessInfo.processInfo.environment["TESTING_REPLY_URL"], "TESTING_REPLY_URL must be set")
}

/**
 * Starts a test as a new app process would: the test SDK and the package are reset and the package is
 * initialized with the test account, with logging off.
 */
func startProtectedTest() throws {
    ApproovLog.sink = nil
    MiniSDKAttesterProxyController.reset()
    MiniSDKAttesterProxyController.resetSdkForTesting()
    ApproovService.setLoggingLevel(.off)
    var initError: NSError?
    ApproovService.initialize(testAccountConfig, comment: nil, error: &initError)
    if let initError {
        throw initError
    }
    XCTAssertTrue(ApproovService.isApproovEnabled())
}

// ends a test, putting back the default service mutator and the default logging
func endProtectedTest() {
    ApproovLog.sink = nil
    ApproovService.setServiceMutator(nil)
    ApproovService.setLoggingLevel(.info)
    MiniSDKAttesterProxyController.reset()
}

// the outcome of protecting a request: the request to send, or the error that stops it
struct ProtectOutcome {
    let request: URLRequest?
    let error: NSError?
}

// protects a request as updateRequestWithApproov does, with the error visible to Swift
func protect(_ request: URLRequest, sessionConfig: URLSessionConfiguration? = nil) -> ProtectOutcome {
    do {
        return ProtectOutcome(request: try ApproovServiceMutatorBridge.shared.protectRequest(request, sessionConfig: sessionConfig),
                              error: nil)
    } catch {
        return ProtectOutcome(request: nil, error: error as NSError)
    }
}

// sets the result of the next token fetch of the test SDK
func nextTokenFetch(_ status: String, token: String? = nil, arc: String? = nil) {
    var response = "\"status\": \"\(status)\""
    if let token {
        response += ", \"token\": \"\(token)\""
    }
    if let arc {
        response += ", \"arc\": \"\(arc)\""
    }
    MiniSDKAttesterProxyController.setNextAttestationDirectiveJSON(
        "{\"operation\": \"fetchApproovToken\", \"response\": {\(response)}}")
}

// sets the result of the next secure string fetch of the test SDK
func nextSecureStringFetch(_ status: String) {
    MiniSDKAttesterProxyController.setNextAttestationDirectiveJSON(
        "{\"operation\": \"fetchSecureString\", \"response\": {\"status\": \"\(status)\"}}")
}

// collects the log lines the Swift part of the package writes
final class LogCollector {
    private let lock = NSLock()
    private var lines: [(ApproovLogLevel, String)] = []

    init(level: ApproovLogLevel) {
        ApproovService.setLoggingLevel(level)
        ApproovLog.sink = { [weak self] level, line in
            guard let self else { return }
            self.lock.lock()
            self.lines.append((level, line))
            self.lock.unlock()
        }
    }

    // the lines written at a level
    func lines(at level: ApproovLogLevel) -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return lines.filter { $0.0 == level }.map { $0.1 }
    }

    // the levels of the lines that contain a text, in the order they were written
    func levels(containing text: String) -> [ApproovLogLevel] {
        lock.lock()
        defer { lock.unlock() }
        return lines.filter { $0.1.contains(text) }.map { $0.0 }
    }

    // every line written
    func all() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return lines.map { $0.1 }
    }
}
