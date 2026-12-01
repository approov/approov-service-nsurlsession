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

/// The standard mutators and the request contract of 3.7.0: the decisions of CLOSE_FAILURE and
/// ALWAYS_PROCEED, listed hosts, secure strings on a protected channel, the status names, the last ARC,
/// token binding, logging and the errors a request can fail with.
final class RequestPath370Tests: XCTestCase {
    private var base: String!
    private var targetURL: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        base = try testTargetURLString()
        targetURL = try XCTUnwrap(URL(string: base))
        try startProtectedTest()
    }

    override func tearDown() {
        endProtectedTest()
        super.tearDown()
    }

    private func request(_ url: String, header: String? = nil, value: String? = nil) throws -> URLRequest {
        var request = URLRequest(url: try XCTUnwrap(URL(string: url)))
        if let header {
            request.setValue(value, forHTTPHeaderField: header)
        }
        return request
    }

    private func define(_ key: String, _ value: String) throws {
        _ = try ApproovService.fetchSecureString(key, newDef: value)
    }

    private func secureStringFetches() -> [String] {
        return MiniSDKAttesterProxyController.callLog().filter { $0.hasPrefix("fetchSecureStringAndWait:") }
    }

    // MARK: standard mutators

    func testTheDefaultIsCloseFailure() {
        XCTAssertEqual(String(describing: ApproovService.getServiceMutator()), "ApproovServiceMutator.CLOSE_FAILURE")
        ApproovService.setServiceMutator(.ALWAYS_PROCEED)
        XCTAssertEqual(String(describing: ApproovService.getServiceMutator()), "ApproovServiceMutator.ALWAYS_PROCEED")
        ApproovService.setServiceMutator(nil)
        XCTAssertEqual(String(describing: ApproovService.getServiceMutator()), "ApproovServiceMutator.CLOSE_FAILURE")
        ApproovService.setServiceMutator(.DEFAULT)
        XCTAssertEqual(String(describing: ApproovService.getServiceMutator()), "ApproovServiceMutator.CLOSE_FAILURE")
        ApproovService.setServiceMutator(.CLOSE_FAILURE)
        XCTAssertEqual(String(describing: ApproovService.getServiceMutator()), "ApproovServiceMutator.CLOSE_FAILURE")
    }

    func testInitializeReinstatesTheDefaultMutator() throws {
        ApproovService.setServiceMutator(.ALWAYS_PROCEED)
        var initError: NSError?
        ApproovService.initialize(testAccountConfig, comment: nil, error: &initError)
        XCTAssertNil(initError)
        XCTAssertEqual(String(describing: ApproovService.getServiceMutator()), "ApproovServiceMutator.CLOSE_FAILURE")
    }

    func testCloseFailureProceedsOnNoApproovServiceWithAnEmptyToken() {
        nextTokenFetch("NO_APPROOV_SERVICE", token: "")
        let outcome = protect(URLRequest(url: targetURL))
        XCTAssertNil(outcome.error)
        XCTAssertEqual(outcome.request?.value(forHTTPHeaderField: "Approov-Token"), "", "the empty token header was not sent")
    }

    func testCloseFailureAbortsANetworkFailureUnlessTheStatusIsSent() {
        nextTokenFetch("NO_NETWORK", token: "")
        let aborted = protect(URLRequest(url: targetURL))
        XCTAssertEqual(aborted.error?.domain, "approov")
        XCTAssertEqual(aborted.error?.userInfo["type"] as? String, "network")
        ApproovService.setUseApproovStatusIfNoToken(true)
        nextTokenFetch("NO_NETWORK", token: "")
        let proceeding = protect(URLRequest(url: targetURL))
        XCTAssertNil(proceeding.error)
        XCTAssertEqual(proceeding.request?.value(forHTTPHeaderField: "Approov-Token"), "NO_NETWORK")
    }

    func testCloseFailureAbortsARejectionEitherWay() {
        nextTokenFetch("REJECTED", token: "")
        XCTAssertEqual(protect(URLRequest(url: targetURL)).error?.userInfo["type"] as? String, "general")
        ApproovService.setUseApproovStatusIfNoToken(true)
        nextTokenFetch("REJECTED", token: "")
        XCTAssertEqual(protect(URLRequest(url: targetURL)).error?.userInfo["type"] as? String, "general")
    }

    func testAlwaysProceedNeverAborts() {
        ApproovService.setServiceMutator(.ALWAYS_PROCEED)
        for status in ["REJECTED", "NO_NETWORK", "MITM_DETECTED", "INTERNAL_ERROR"] {
            nextTokenFetch(status, token: "")
            let outcome = protect(URLRequest(url: targetURL))
            XCTAssertNil(outcome.error, status)
            XCTAssertEqual(outcome.request?.value(forHTTPHeaderField: "Approov-Token"), "", status)
        }
        ApproovService.setUseApproovStatusIfNoToken(true)
        nextTokenFetch("REJECTED", token: "")
        XCTAssertEqual(protect(URLRequest(url: targetURL)).request?.value(forHTTPHeaderField: "Approov-Token"), "REJECTED")
    }

    func testAlwaysProceedIsAvailableToObjectiveC() throws {
        let mutatorClass: AnyClass = try XCTUnwrap(NSClassFromString("ApproovAlwaysProceedMutator"))
        let shared = (mutatorClass as AnyObject).perform(NSSelectorFromString("shared"))?.takeUnretainedValue()
        ApproovService.__setServiceMutator(shared)
        XCTAssertEqual(String(describing: ApproovService.getServiceMutator()), "ApproovServiceMutator.ALWAYS_PROCEED")
        // an object that is not a mutator changes nothing
        ApproovService.__setServiceMutator(NSObject())
        XCTAssertEqual(String(describing: ApproovService.getServiceMutator()), "ApproovServiceMutator.ALWAYS_PROCEED")
    }

    func testNeitherAddsAHeaderForAnUnknownURL() {
        for mutator in [ApproovCloseFailureMutator.DEFAULT, ApproovAlwaysProceedMutator.ALWAYS_PROCEED] as [ApproovServiceMutator] {
            ApproovService.setServiceMutator(mutator)
            nextTokenFetch("UNKNOWN_URL", token: "")
            let outcome = protect(URLRequest(url: targetURL))
            XCTAssertNil(outcome.error)
            XCTAssertNil(outcome.request?.value(forHTTPHeaderField: "Approov-Token"), String(describing: mutator))
        }
    }

    func testNeitherAbortsOnASecureStringFailure() throws {
        ApproovService.addSubstitutionHeader("Api-Key", requiredPrefix: nil)
        let placeholder = try request(base, header: "Api-Key", value: "api-key-placeholder")
        for mutator in [ApproovCloseFailureMutator.DEFAULT, ApproovAlwaysProceedMutator.ALWAYS_PROCEED] as [ApproovServiceMutator] {
            ApproovService.setServiceMutator(mutator)
            for status in ["REJECTED", "NO_NETWORK", "INTERNAL_ERROR"] {
                nextSecureStringFetch(status)
                let outcome = protect(placeholder)
                XCTAssertNil(outcome.error, "\(mutator) \(status)")
                XCTAssertEqual(outcome.request?.value(forHTTPHeaderField: "Api-Key"), status)
            }
        }
    }

    // MARK: listed hosts

    func testAFailureForAnUnlistedHostGoesOutUntouched() throws {
        let original = try request("https://unlisted.example.com/a")
        for mutator in [ApproovCloseFailureMutator.CLOSE_FAILURE, ApproovAlwaysProceedMutator.ALWAYS_PROCEED] as [ApproovServiceMutator] {
            ApproovService.setServiceMutator(mutator)
            nextTokenFetch("NO_NETWORK", token: "")
            let outcome = protect(original)
            XCTAssertNil(outcome.error, String(describing: mutator))
            XCTAssertEqual(outcome.request, original)
        }
    }

    func testACustomMutatorMayAbortAnUnlistedHost() throws {
        final class OwnHostsOnly: ApproovServiceMutator {
            func handleInterceptorFetchTokenResult(_ approovResults: ApproovTokenFetchResult, url: String) throws -> Bool {
                if approovResults.status == .noNetwork {
                    throw URLError(.notConnectedToInternet)
                }
                return true
            }
        }
        ApproovService.setServiceMutator(OwnHostsOnly())
        nextTokenFetch("NO_NETWORK", token: "")
        let outcome = protect(try request("https://unlisted.example.com/a"))
        XCTAssertEqual(outcome.error?.domain, NSURLErrorDomain)
        XCTAssertEqual(outcome.error?.code, NSURLErrorNotConnectedToInternet)
    }

    func testEveryHostIsUnlistedWhileThePinsCannotBeRead() throws {
        MiniSDKAttesterProxyController.setPinsUnavailable(true)
        nextTokenFetch("NO_NETWORK", token: "")
        let outcome = protect(try request(base + "/a"))
        XCTAssertNil(outcome.error)
        XCTAssertNil(outcome.request?.value(forHTTPHeaderField: "Approov-Token"))
    }

    func testAListedHostIsMatchedWithoutCaseOrTrailingDot() throws {
        let host = try XCTUnwrap(targetURL.host)
        nextTokenFetch("NO_NETWORK", token: "")
        let outcome = protect(try request("https://" + host.uppercased() + "./a"))
        XCTAssertEqual(outcome.error?.userInfo["type"] as? String, "network", "a listed host is decided by the mutator")
    }

    // MARK: secure strings

    func testAFailureCarriesNoSecureString() throws {
        ApproovService.setServiceMutator(.ALWAYS_PROCEED)
        ApproovService.addSubstitutionHeader("Api-Key", requiredPrefix: nil)
        nextTokenFetch("REJECTED", token: "")
        MiniSDKAttesterProxyController.clearCallLog()
        let outcome = protect(try request(base + "/a", header: "Api-Key", value: "api-key"))
        XCTAssertEqual(outcome.request?.value(forHTTPHeaderField: "Api-Key"), "api-key")
        XCTAssertEqual(secureStringFetches(), [])
    }

    func testASecretsOnlyAPIGetsItsSecureStringsAndNoToken() throws {
        try define("own-key", "secret-value")
        ApproovService.addSubstitutionHeader("Api-Key", requiredPrefix: nil)
        nextTokenFetch("UNPROTECTED_URL", token: "")
        let outcome = protect(try request(base + "/a", header: "Api-Key", value: "own-key"))
        XCTAssertNil(outcome.error)
        XCTAssertEqual(outcome.request?.value(forHTTPHeaderField: "Api-Key"), "secret-value")
        XCTAssertNil(outcome.request?.value(forHTTPHeaderField: "Approov-Token"))
    }

    func testCleartextGetsNoSecureStringAndAWarning() throws {
        let log = LogCollector(level: .warning)
        ApproovService.setServiceMutator(.ALWAYS_PROCEED)
        ApproovService.addSubstitutionHeader("Api-Key", requiredPrefix: nil)
        let cleartext = base.replacingOccurrences(of: "https://", with: "http://") + "/a"
        MiniSDKAttesterProxyController.clearCallLog()
        let outcome = protect(try request(cleartext, header: "Api-Key", value: "api-key"))
        XCTAssertNil(outcome.error)
        XCTAssertEqual(outcome.request?.value(forHTTPHeaderField: "Api-Key"), "api-key")
        XCTAssertEqual(secureStringFetches(), [])
        XCTAssertTrue(log.lines(at: .warning).contains { $0.contains("Api-Key") }, "no warning: \(log.all())")
    }

    // MARK: cleartext

    // sets the next token fetch to BAD_URL, the status the SDK gives for a URL that is not https, with a trace ID
    private func nextBadURLFetch() {
        MiniSDKAttesterProxyController.setNextAttestationDirectiveJSON(
            "{\"operation\": \"fetchApproovToken\", \"response\": {\"status\": \"BAD_URL\", \"token\": \"\", \"traceID\": \"bad-url-trace\"}}")
    }

    func testABadURLRequestThatProceedsGoesOutAsTheAppWroteIt() throws {
        defer { ApproovService.setMessageSigningMode(.disabled) }
        ApproovService.addSubstitutionHeader("Api-Key", requiredPrefix: nil)
        let cleartext = base.replacingOccurrences(of: "https://", with: "http://") + "/a"
        var original = try request(cleartext, header: "Api-Key", value: "api-key")
        original.httpMethod = "POST"
        original.httpBody = Data("{\"a\":1}".utf8)
        let signingSetups: [(String, () -> Void)] = [
            ("no signing", {
                ApproovService.setMessageSigningMode(.disabled)
                ApproovService.setServiceMutator(.ALWAYS_PROCEED)
            }),
            ("signing mode", {
                ApproovService.setMessageSigningMode(.installAndAccount)
                ApproovService.setServiceMutator(.ALWAYS_PROCEED)
            }),
            ("combined signer", {
                ApproovService.setMessageSigningMode(.disabled)
                ApproovService.setServiceMutator(ApproovDefaultMessageSigning.combined(decisions: .ALWAYS_PROCEED))
            }),
        ]
        for (name, install) in signingSetups {
            install()
            for sendsStatus in [false, true] {
                let label = "\(name), status in the token header: \(sendsStatus)"
                ApproovService.setUseApproovStatusIfNoToken(sendsStatus)
                nextBadURLFetch()
                MiniSDKAttesterProxyController.clearCallLog()
                let outcome = protect(original)
                XCTAssertNil(outcome.error, label)
                let sent = try XCTUnwrap(outcome.request, label)
                XCTAssertEqual(sent.url, original.url, label)
                XCTAssertEqual(sent.httpMethod, original.httpMethod, label)
                XCTAssertEqual(sent.httpBody, original.httpBody, label)
                XCTAssertEqual(sent.allHTTPHeaderFields ?? [:], original.allHTTPHeaderFields ?? [:], label)
                XCTAssertNil(ApproovRequestPath.protectionRecord(of: sent), label)
                XCTAssertEqual(secureStringFetches(), [], label)
            }
        }
    }

    func testCloseFailureStillFailsABadURLRequest() throws {
        let cleartext = base.replacingOccurrences(of: "https://", with: "http://") + "/a"
        for sendsStatus in [false, true] {
            ApproovService.setUseApproovStatusIfNoToken(sendsStatus)
            nextBadURLFetch()
            let outcome = protect(try request(cleartext))
            XCTAssertEqual(outcome.error?.domain, "approov", "status in the token header: \(sendsStatus)")
            XCTAssertEqual(outcome.error?.userInfo["type"] as? String, "general", "status in the token header: \(sendsStatus)")
        }
    }

    func testAFailedFetchWritesItsStatusAfterThePrefix() throws {
        ApproovService.addSubstitutionHeader("Authorization", requiredPrefix: "Bearer ")
        final class Recorder: ApproovServiceMutator {
            var recorded: [String] = ["unset"]
            func handleInterceptorProcessedRequest(_ request: URLRequest, changes: ApproovRequestMutations) throws -> URLRequest {
                recorded = changes.getSubstitutionHeaderKeys()
                return request
            }
        }
        let recorder = Recorder()
        ApproovService.setServiceMutator(recorder)
        nextSecureStringFetch("REJECTED")
        let outcome = protect(try request(base + "/a", header: "Authorization", value: "Bearer some-key"))
        XCTAssertNil(outcome.error)
        XCTAssertEqual(outcome.request?.value(forHTTPHeaderField: "Authorization"), "Bearer REJECTED")
        XCTAssertEqual(recorder.recorded, [], "a written status is not a substitution")
    }

    func testAValueThatIsNotAKeyIsLeftUntouched() throws {
        ApproovService.addSubstitutionHeader("Authorization", requiredPrefix: "Bearer ")
        ApproovService.addSubstitutionQueryParam("k")
        let outcome = protect(try request(base + "/a?k=not-a-key", header: "Authorization", value: "Bearer user-session-token"))
        XCTAssertNil(outcome.error)
        XCTAssertEqual(outcome.request?.value(forHTTPHeaderField: "Authorization"), "Bearer user-session-token")
        XCTAssertEqual(outcome.request?.url?.absoluteString, base + "/a?k=not-a-key")
    }

    func testAValueAHeaderCannotCarryKeepsThePlaceholder() throws {
        let log = LogCollector(level: .warning)
        try define("own-key", "line\r\nbreak")
        ApproovService.addSubstitutionHeader("Api-Key", requiredPrefix: nil)
        let outcome = protect(try request(base + "/a", header: "Api-Key", value: "own-key"))
        XCTAssertNil(outcome.error)
        XCTAssertEqual(outcome.request?.value(forHTTPHeaderField: "Api-Key"), "own-key")
        XCTAssertTrue(log.lines(at: .warning).contains { $0.contains("Api-Key") }, "no warning: \(log.all())")
        XCTAssertFalse(log.all().contains { $0.contains("break") }, "the value was logged")
    }

    func testEveryQueryOccurrenceHasItsOwnOutcome() throws {
        try define("key1", "s3cret+1")
        ApproovService.addSubstitutionQueryParam("k")
        let outcome = protect(try request(base + "/a?z=%2F&k=key1&other=1&k=missing#frag"))
        XCTAssertNil(outcome.error)
        XCTAssertEqual(outcome.request?.url?.absoluteString, base + "/a?z=%2F&k=s3cret+1&other=1&k=missing#frag")
    }

    func testAQueryKeyIsALiteralNotAPattern() throws {
        try define("key-a", "value-a")
        ApproovService.addSubstitutionQueryParam("a(")
        ApproovService.addSubstitutionQueryParam("k.y")
        let outcome = protect(try request(base + "/a?kxy=key-a&a(=key-a"))
        XCTAssertNil(outcome.error)
        XCTAssertEqual(outcome.request?.url?.absoluteString, base + "/a?kxy=key-a&a(=value-a")
    }

    func testAValueAQueryCannotCarryKeepsThePlaceholder() throws {
        try define("key1", "a&b=c")
        ApproovService.addSubstitutionQueryParam("k")
        let outcome = protect(try request(base + "/a?k=key1"))
        XCTAssertNil(outcome.error)
        XCTAssertEqual(outcome.request?.url?.absoluteString, base + "/a?k=key1")
    }

    func testATokenAHeaderCannotCarryIsAnSDKProblem() throws {
        nextTokenFetch("SUCCESS", token: "bad\\r\\ntoken")
        let outcome = protect(try request(base + "/a"))
        XCTAssertEqual(outcome.error?.domain, NSURLErrorDomain)
        let message = outcome.error?.localizedDescription ?? ""
        XCTAssertTrue(message.contains("Approov-Token") && message.contains("SDK token"), message)
        XCTAssertFalse(message.contains("bad"), "the value was quoted")
    }

    // MARK: status names and messages

    func testTheTokenHeaderCarriesTheStatusName() {
        ApproovService.setTokenHeader("Authorization", prefix: "Bearer ")
        ApproovService.setUseApproovStatusIfNoToken(true)
        nextTokenFetch("NO_APPROOV_SERVICE", token: "")
        XCTAssertEqual(protect(URLRequest(url: targetURL)).request?.value(forHTTPHeaderField: "Authorization"),
                       "Bearer NO_APPROOV_SERVICE")
    }

    func testTheTokenFailureShowsTheURLWithoutUserInfoQueryOrFragment() throws {
        let host = try XCTUnwrap(targetURL.host)
        let url = try XCTUnwrap(URL(string: "https://user:password@\(host):8443/v1/items?api_key=query-secret#part"))
        nextTokenFetch("NO_NETWORK", token: "")
        XCTAssertEqual(protect(URLRequest(url: url)).error?.localizedDescription,
                       "Approov token fetch for https://\(host):8443/v1/items: NO_NETWORK")
    }

    func testTheLoggableURLKeepsOnlySchemeHostPortAndPath() {
        XCTAssertEqual(ApproovRequestPath.loggableURL("https://u:p@Example.com:443/a/b?k=v#f"), "https://Example.com/a/b")
        XCTAssertEqual(ApproovRequestPath.loggableURL("http://example.com:8080/a%20b?k=v"), "http://example.com:8080/a%20b")
        XCTAssertEqual(ApproovRequestPath.loggableURL("ftp://example.com/a?k=v"), "(URL not shown)")
    }

    // MARK: errors

    func testTheAppsOwnURLErrorIsUnchanged() {
        final class Throwing: ApproovServiceMutator {
            func handleInterceptorFetchTokenResult(_ approovResults: ApproovTokenFetchResult, url: String) throws -> Bool {
                throw URLError(.notConnectedToInternet)
            }
        }
        ApproovService.setServiceMutator(Throwing())
        let outcome = protect(URLRequest(url: targetURL))
        XCTAssertEqual(outcome.error?.domain, NSURLErrorDomain)
        XCTAssertEqual(outcome.error?.code, NSURLErrorNotConnectedToInternet)
    }

    func testAnyOtherHookErrorIsAURLErrorNamingTheHook() throws {
        struct AppError: Error {}
        final class Throwing: ApproovServiceMutator {
            let error: Error
            init(_ error: Error) { self.error = error }
            func handleInterceptorFetchTokenResult(_ approovResults: ApproovTokenFetchResult, url: String) throws -> Bool {
                throw error
            }
        }
        for thrown in [AppError() as Error, ApproovServiceError.permanentError(message: "app's own")] {
            ApproovService.setServiceMutator(Throwing(thrown))
            let error = try XCTUnwrap(protect(URLRequest(url: targetURL)).error)
            XCTAssertEqual(error.domain, NSURLErrorDomain)
            XCTAssertEqual(error.code, NSURLErrorUnknown)
            XCTAssertTrue(error.localizedDescription.contains("handleInterceptorFetchTokenResult"), error.localizedDescription)
            XCTAssertNotNil(error.userInfo[NSUnderlyingErrorKey], "the original is not underlying")
        }
    }

    func testAStandardDecisionKeepsTheApproovError() {
        final class Delegating: ApproovServiceMutator {
            func handleInterceptorFetchTokenResult(_ approovResults: ApproovTokenFetchResult, url: String) throws -> Bool {
                return try ApproovCloseFailureMutator.CLOSE_FAILURE.handleInterceptorFetchTokenResult(approovResults, url: url)
            }
        }
        for mutator in [ApproovCloseFailureMutator.CLOSE_FAILURE, Delegating()] as [ApproovServiceMutator] {
            ApproovService.setServiceMutator(mutator)
            nextTokenFetch("NO_NETWORK", token: "")
            let error = protect(URLRequest(url: targetURL)).error
            XCTAssertEqual(error?.domain, "approov", String(describing: mutator))
            XCTAssertEqual(error?.code, 499)
            XCTAssertEqual(error?.userInfo["type"] as? String, "network")
        }
    }

    // MARK: shared names

    func testTokenAndTraceIDHeaderSharedNames() {
        XCTAssertEqual(ApproovService.getTokenHeader(), "Approov-Token")
        XCTAssertEqual(ApproovService.getTokenPrefix(), "")
        ApproovService.setTokenHeader("Authorization", prefix: "Bearer ")
        XCTAssertEqual(ApproovService.getTokenHeader(), "Authorization")
        XCTAssertEqual(ApproovService.getTokenPrefix(), "Bearer ")
        ApproovService.setTokenHeader("Approov-Token", prefix: nil)
        XCTAssertEqual(ApproovService.getTokenPrefix(), "")
        XCTAssertEqual(ApproovService.getTraceIDHeader(), "Approov-TraceID")
        ApproovService.setTraceIDHeader("X-Trace")
        XCTAssertEqual(ApproovService.getTraceIDHeader(), "X-Trace")
        ApproovService.setTraceIDHeader(nil)
        XCTAssertEqual(ApproovService.getTraceIDHeader(), "")
    }

    func testInitializeResetsTheSharedSettings() {
        ApproovService.setTokenHeader("Authorization", prefix: "Bearer ")
        ApproovService.setTraceIDHeader(nil)
        ApproovService.setUseApproovStatusIfNoToken(true)
        var initError: NSError?
        ApproovService.initialize(testAccountConfig, comment: nil, error: &initError)
        XCTAssertNil(initError)
        XCTAssertEqual(ApproovService.getTokenHeader(), "Approov-Token")
        XCTAssertEqual(ApproovService.getTokenPrefix(), "")
        XCTAssertEqual(ApproovService.getTraceIDHeader(), "Approov-TraceID")
        XCTAssertFalse(ApproovService.getUseApproovStatusIfNoToken())
    }

    func testEnabledSharedNamesMatchTheirAliases() {
        XCTAssertTrue(ApproovService.isApproovServiceEnabled())
        XCTAssertTrue(ApproovService.isApproovProtectionEnabled())
        XCTAssertEqual(ApproovService.isApproovServiceEnabled(), ApproovService.isInitialized())
        XCTAssertEqual(ApproovService.isApproovProtectionEnabled(), ApproovService.isApproovEnabled())
    }

    func testSetInstallAttributesAndServerTimeWorkWhenProtected() throws {
        XCTAssertNoThrow(try ApproovService.setInstallAttributes("signed.install.attributes"))
        XCTAssertGreaterThan(try ApproovService.getServerAdjustedCurrentTimeMS(), 0)
    }

    func testACustomMutatorCanReadTheChanges() {
        final class Recorder: ApproovServiceMutator {
            var tokenHeader: String?
            var traceHeader: String?
            func handleInterceptorProcessedRequest(_ request: URLRequest, changes: ApproovRequestMutations) throws -> URLRequest {
                tokenHeader = changes.getTokenHeaderKey()
                traceHeader = changes.getTraceIDHeaderKey()
                return request
            }
        }
        let recorder = Recorder()
        ApproovService.setServiceMutator(recorder)
        XCTAssertNil(protect(URLRequest(url: targetURL)).error)
        XCTAssertEqual(recorder.tokenHeader, "Approov-Token")
        XCTAssertEqual(recorder.traceHeader, "Approov-TraceID")
    }

    // MARK: last ARC

    func testGetLastARCMakesNoFetch() {
        MiniSDKAttesterProxyController.clearCallLog()
        XCTAssertEqual(ApproovService.getLastARC(), "", "no fetch has been made since initialization")
        XCTAssertEqual(MiniSDKAttesterProxyController.callLog(), [])
    }

    func testGetLastARCFollowsTheMostRecentFetch() {
        nextTokenFetch("SUCCESS", arc: "ARCREQUEST")
        _ = protect(URLRequest(url: targetURL))
        XCTAssertEqual(ApproovService.getLastARC(), "ARCREQUEST")
        nextTokenFetch("REJECTED", arc: "ARCREJECTED")
        XCTAssertThrowsError(try ApproovService.fetchToken(targetURL.absoluteString))
        XCTAssertEqual(ApproovService.getLastARC(), "ARCREJECTED", "a direct method's fetch is the most recent")
        var initError: NSError?
        ApproovService.initialize(testAccountConfig, comment: nil, error: &initError)
        XCTAssertEqual(ApproovService.getLastARC(), "", "initialization clears the last ARC")
    }

    func testAFailedFetchIsNotCached() {
        ApproovService.setServiceMutator(.ALWAYS_PROCEED)
        nextTokenFetch("NO_NETWORK", token: "")
        _ = protect(URLRequest(url: targetURL))
        MiniSDKAttesterProxyController.clearCallLog()
        _ = protect(URLRequest(url: targetURL))
        XCTAssertEqual(MiniSDKAttesterProxyController.callLog().filter { $0.hasPrefix("fetchApproovTokenAndWait:") }.count, 1)
    }

    // MARK: binding

    private func payClaim(_ jwt: String) -> String? {
        let parts = jwt.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else {
            return nil
        }
        var padded = String(parts[1]).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        padded.append(String(repeating: "=", count: (4 - padded.count % 4) % 4))
        guard let data = Data(base64Encoded: padded),
              let claims = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return nil
        }
        return claims["pay"] as? String
    }

    private func pay(_ value: String) -> String {
        return ApproovDefaultMessageSigning.sha256(data: Data(value.utf8)).base64EncodedString()
    }

    func testConcurrentRequestsEachGetATokenBoundToTheirOwnValue() throws {
        ApproovService.setBindingHeader("Authorization")
        let count = 10
        let requests = try (0..<count).map { try request(base + "/binding", header: "authorization", value: "Bearer value-\($0)") }
        var tokens = [String?](repeating: nil, count: count)
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: count) { index in
            let token = protect(requests[index]).request?.value(forHTTPHeaderField: "Approov-Token")
            lock.lock()
            tokens[index] = token
            lock.unlock()
        }
        for index in 0..<count {
            let token = try XCTUnwrap(tokens[index], "no token for request \(index)")
            XCTAssertEqual(payClaim(token), pay("Bearer value-\(index)"), "request \(index) got another request's binding")
        }
    }

    // MARK: logging

    func testTheLoggableTokenIsOnlyLoggedAtDebug() {
        let log = LogCollector(level: .info)
        _ = protect(URLRequest(url: targetURL))
        XCTAssertFalse(log.all().contains { $0.contains("token for") }, "a per-request token line at INFO")
        ApproovService.setLoggingLevel(.debug)
        _ = protect(URLRequest(url: targetURL))
        XCTAssertTrue(log.lines(at: .debug).contains { $0.contains("token for") })
    }
}
