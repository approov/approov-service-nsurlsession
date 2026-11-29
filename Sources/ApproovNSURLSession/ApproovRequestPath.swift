// MIT License
//
// Copyright (c) 2016-present, Approov Ltd.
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

import Approov
import Foundation
#if canImport(ApproovNSURLSessionObjC)
import ApproovNSURLSessionObjC
#endif

// ApproovLog writes the log lines of the Swift part of the package, at the level set with
// ApproovService.setLoggingLevel
enum ApproovLog {
    // receives every line written, with its level, for tests, protected by sinkLock
    private static let sinkLock = NSLock()
    private static var _sink: ((ApproovLogLevel, String) -> Void)?
    static var sink: ((ApproovLogLevel, String) -> Void)? {
        get { sinkLock.lock(); defer { sinkLock.unlock() }; return _sink }
        set { sinkLock.lock(); defer { sinkLock.unlock() }; _sink = newValue }
    }

    /**
     * Writes one line of the log, if the logging level allows its level.
     *
     * @param level is the severity of the line
     * @param message is the line, built only if it is written
     */
    static func log(_ level: ApproovLogLevel, _ message: @autoclosure () -> String) {
        guard ApproovService.shouldLog(at: level) else {
            return
        }
        let line = message()
        sink?(level, line)
        NSLog("%@", line)
    }
}

// ApproovRequestPathError gives the errors of the request path that are not standard decisions
enum ApproovRequestPathError {

    /**
     * Creates the error for a configuration error of the app's, such as a required body digest that
     * cannot be generated, which is logged. The message must never quote a value that could be a token
     * or a secure string.
     *
     * @param message is the description of the error
     * @return URLError for the error
     */
    static func configuration(_ message: String) -> URLError {
        ApproovLog.log(.error, "ApproovService: " + message)
        return URLError(.unknown, userInfo: [NSLocalizedDescriptionKey: "ApproovService: " + message])
    }

    /**
     * Creates the error for a value the Approov SDK issued, such as a token, that a header cannot carry,
     * which is logged. The header is named but never the value.
     *
     * @param what is the description of the value, such as "token"
     * @param header is the header that cannot carry it
     * @return URLError for the error
     */
    static func sdkValue(_ what: String, header: String) -> URLError {
        return configuration("Approov header \(header): invalid character in SDK \(what)")
    }

    /**
     * Creates the error for an error thrown by a service mutator hook that is neither a URL loading
     * error nor a standard decision, which is logged naming the hook.
     *
     * @param hook is the name of the hook
     * @param error is the error the hook threw, which becomes the underlying error
     * @return URLError for the error
     */
    static func hookFailure(_ hook: String, _ error: Error) -> URLError {
        let message = "ApproovServiceMutator.\(hook) failed: \(error.localizedDescription)"
        ApproovLog.log(.error, "ApproovService: " + message)
        return URLError(.unknown, userInfo: [NSLocalizedDescriptionKey: "ApproovService: " + message,
                                             NSUnderlyingErrorKey: error as NSError])
    }

    /**
     * Calls a service mutator hook on the request path. A URL loading error is the app's own abort and
     * is thrown unchanged. A standard decision made during the call is thrown as the NSError the package
     * has always given. Any other error, including an ApproovServiceError the app's own code threw, is
     * thrown as a hookFailure.
     *
     * @param hook is the name of the hook
     * @param call is the call to the hook
     * @return the result of the hook
     * @throws Error if the hook threw
     */
    static func callHook<T>(_ hook: String, _ call: () throws -> T) throws -> T {
        return try callHook(hook, call, standardDecision: { throw $0.approovNSError })
    }

    /**
     * Calls a service mutator hook as callHook does, except that a standard decision thrown during the
     * call is ignored, for a request where the standard decisions do not apply.
     *
     * @param hook is the name of the hook
     * @param call is the call to the hook
     * @return the result of the hook, or nil if it threw a standard decision
     * @throws Error if the hook threw anything else
     */
    static func callHookIgnoringStandardDecisions<T>(_ hook: String, _ call: () throws -> T) throws -> T? {
        return try callHook(hook, { try call() as T? }, standardDecision: { _ in nil })
    }

    // calls a hook, passing a standard decision it throws to standardDecision
    private static func callHook<T>(_ hook: String, _ call: () throws -> T,
                                    standardDecision: (ApproovServiceError) throws -> T) throws -> T {
        let decisions = ApproovStandardDecisions()
        do {
            return try ApproovStandardDecisions.withCurrent(decisions, call)
        } catch let approovError as ApproovServiceError {
            if decisions.contains(approovError) {
                return try standardDecision(approovError)
            }
            throw hookFailure(hook, approovError)
        } catch {
            if (error as NSError).domain == NSURLErrorDomain {
                throw error
            }
            throw hookFailure(hook, error)
        }
    }
}

// ApproovStandardDecisions records the errors the standard decisions throw during one hook call, so that
// they can be told apart from an error the app's own code throws
final class ApproovStandardDecisions {
    // the thread dictionary key of the record of the current hook call
    private static let key = "io.approov.service.nsurlsession.ApproovStandardDecisions"

    // the decisions made, guarded by lock
    private let lock = NSLock()
    private var made: [String] = []

    /**
     * Runs a hook call with this record as the current one on this thread.
     *
     * @param decisions is the record for the call
     * @param call is the hook call
     * @return the result of the call
     * @throws Error if the call threw
     */
    static func withCurrent<T>(_ decisions: ApproovStandardDecisions, _ call: () throws -> T) rethrows -> T {
        let dictionary = Thread.current.threadDictionary
        let previous = dictionary[key]
        dictionary[key] = decisions
        defer { dictionary[key] = previous }
        return try call()
    }

    /**
     * Records an error as a standard decision made in the current hook call. Outside a hook call it is
     * only returned.
     *
     * @param error is the standard decision
     * @return the error to be thrown
     */
    static func made(_ error: ApproovServiceError) -> ApproovServiceError {
        (Thread.current.threadDictionary[key] as? ApproovStandardDecisions)?.record(error)
        return error
    }

    // records a standard decision
    private func record(_ error: ApproovServiceError) {
        lock.lock()
        defer { lock.unlock() }
        made.append(String(reflecting: error))
    }

    /**
     * Determines whether an error is one of the standard decisions made in this call, with the same case
     * and values.
     *
     * @param error is the error to be checked
     * @return true if the error is a standard decision, false otherwise
     */
    func contains(_ error: ApproovServiceError) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return made.contains(String(reflecting: error))
    }
}

// ApproovRequestPath adds Approov protection to a request: the token, the trace ID, the secure strings and,
// through the service mutator, any message signature
enum ApproovRequestPath {
    // the lock held while a request sets its token binding value and fetches its token
    static let bindingLock = NSLock()

    /**
     * Gets the name of a token fetch status, as the Android SDK names it, for the token header,
     * error messages and logs. A status this table does not know keeps the SDK's own text.
     *
     * @param status is the token fetch status
     * @return the status name, such as "NO_NETWORK"
     */
    static func statusName(_ status: ApproovTokenFetchStatus) -> String {
        switch status {
        case .success: return "SUCCESS"
        case .noNetwork: return "NO_NETWORK"
        case .mitmDetected: return "MITM_DETECTED"
        case .poorNetwork: return "POOR_NETWORK"
        case .noApproovService: return "NO_APPROOV_SERVICE"
        case .badURL: return "BAD_URL"
        case .unknownURL: return "UNKNOWN_URL"
        case .unprotectedURL: return "UNPROTECTED_URL"
        case .notInitialized: return "NOT_INITIALIZED"
        case .rejected: return "REJECTED"
        case .disabled: return "DISABLED"
        case .unknownKey: return "UNKNOWN_KEY"
        case .badKey: return "BAD_KEY"
        case .badPayload: return "BAD_PAYLOAD"
        case .internalError: return "INTERNAL_ERROR"
        @unknown default: return Approov.string(from: status)
        }
    }

    /**
     * Gets the form of a URL that may be logged or put in an error message: scheme, host, any port that is
     * not the default for the scheme, and path, without the user info, query or fragment, which may carry
     * personal data or a secure string. A string that is not an http or https URL is not shown.
     *
     * @param url is the URL string
     * @return the loggable form of the URL
     */
    static func loggableURL(_ url: String) -> String {
        guard var components = URLComponents(string: url),
              let scheme = components.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = components.host, !host.isEmpty else {
            return "(URL not shown)"
        }
        components.user = nil
        components.password = nil
        components.query = nil
        components.fragment = nil
        if components.port == (scheme == "https" ? 443 : 80) {
            components.port = nil
        }
        return components.string ?? "(URL not shown)"
    }

    /**
     * Determines whether a host is listed, a key of the SDK pin set other than the Managed Trust Roots
     * key "*", compared without regard to case or a trailing dot. While the pins cannot be read, or the
     * pin set is empty, no host is listed.
     *
     * @param host is the request host
     * @return true if the host is listed, false otherwise
     */
    static func isListedHost(_ host: String?) -> Bool {
        guard let host = host, let pins = Approov.getPins("public-key-sha256") else {
            return false
        }
        let wanted = normalisedHost(host)
        return pins.keys.contains { $0 != "*" && normalisedHost($0) == wanted }
    }

    // a host as pins are looked up: lower case, with no trailing dot
    static func normalisedHost(_ host: String) -> String {
        var normalised = host.lowercased()
        if normalised.hasSuffix(".") {
            normalised.removeLast()
        }
        return normalised
    }

    // true if a header can carry the value unchanged: tab and printable ASCII only
    static func isHeaderCarriable(_ value: String) -> Bool {
        return value.unicodeScalars.allSatisfy { $0 == "\t" || ($0.value >= 0x20 && $0.value <= 0x7E) }
    }

    // a header value from the request and session headers, matched without regard to case
    private static func headerValue(_ header: String, in headers: [String: String]) -> String? {
        if let value = headers[header] {
            return value
        }
        return headers.first { $0.key.caseInsensitiveCompare(header) == .orderedSame }?.value
    }

    /**
     * Fetches the token for a request, bound to the value of the token binding header if the request
     * carries it. The SDK holds one binding value for the process, so the value is set and the token is
     * fetched under bindingLock, as otherwise two requests that bind different values can each get a
     * token bound to the value of the other. Requests without a binding value do not take the lock.
     *
     * @param url is the URL to fetch the token for
     * @param bindingValue is the value of the binding header, or nil if the request does not carry it
     * @return the token fetch result
     */
    private static func fetchToken(for url: URL, bindingValue: String?) -> ApproovTokenFetchResult {
        guard let bindingValue else {
            return Approov.fetchTokenAndWait(url.absoluteString)
        }
        bindingLock.lock()
        defer { bindingLock.unlock() }
        Approov.setDataHashInToken(bindingValue)
        return Approov.fetchTokenAndWait(url.absoluteString)
    }

    /**
     * Adds Approov protection to a request, with the decisions of the given mutator. The request comes
     * back unchanged if the mutator excludes it, if it goes to a host where a failure leaves it untouched,
     * or if it is not https or its token fetch gives BAD_URL.
     *
     * @param request is the request to protect
     * @param sessionConfig gives any session headers, used to find the binding and substitution headers
     * @param mutator is the service mutator that makes the decisions
     * @param signer is the signer of the message signing mode, or nil if the mode does not sign
     * @param substitutesQuery is false if the query parameters must not be substituted
     * @param recordARC records the ARC of each fetch
     * @return the protected request
     * @throws Error if the request must not be sent
     */
    static func protect(_ request: URLRequest, sessionConfig: URLSessionConfiguration?,
                        mutator: ApproovServiceMutator, signer: ApproovServiceMutator?,
                        substitutesQuery: Bool = true, recordARC: (String) -> Void) throws -> URLRequest {
        // a request the package already protected, sent again, is first put back as the app wrote it, so
        // that a substituted secret is never looked up as a key and nothing is added twice
        let request = stripProtection(request)
        guard let url = request.url else {
            ApproovLog.log(.info, "ApproovService: no url provided")
            return request
        }
        if try !ApproovRequestPathError.callHook("handleInterceptorShouldProcessRequest", {
            try mutator.handleInterceptorShouldProcessRequest(request)
        }) {
            ApproovLog.log(.debug, "ApproovService: excluded, forwarding: \(url.host ?? "")")
            return request
        }

        // get all of the headers including those from the session configuration
        var allHeaders: [String: String] = [:]
        for (key, value) in sessionConfig?.httpAdditionalHeaders ?? [:] {
            if let key = key as? String, let value = value as? String {
                allHeaders[key] = value
            }
        }
        for (key, value) in request.allHTTPHeaderFields ?? [:] {
            allHeaders[key] = value
        }

        // fetch the Approov token, bound to the value of the binding header if the request carries it
        let bindHeader = ApproovService.getBindingHeader()
        let bindingValue = bindHeader.isEmpty ? nil : headerValue(bindHeader, in: allHeaders)
        let approovResult = fetchToken(for: url, bindingValue: bindingValue)
        recordARC(approovResult.arc)
        ApproovLog.log(.debug, "ApproovService: token for \(url.host ?? ""): \(approovResult.loggableToken())")
        if approovResult.isConfigChanged {
            Approov.fetchConfig()
            ApproovLog.log(.info, "ApproovService: dynamic configuration update received")
        }

        // a protected channel, which may carry secrets, is a token-protected API (SUCCESS) or a
        // secrets-only API (UNPROTECTED_URL) reached over https; any status but these and UNKNOWN_URL is a
        // failure status, which says nothing about the host, so there the pin set decides
        let status = approovResult.status
        let isHTTPS = url.scheme?.lowercased() == "https"
        let isFailure = status != .success && status != .unprotectedURL && status != .unknownURL
        let isProtectedChannel = isHTTPS && (status == .success || status == .unprotectedURL)

        // a failure for a host that is not listed goes out untouched: a standard decision is ignored, and
        // only the app's own throw aborts it
        if isFailure && !isListedHost(url.host) {
            _ = try ApproovRequestPathError.callHookIgnoringStandardDecisions("handleInterceptorFetchTokenResult") {
                try mutator.handleInterceptorFetchTokenResult(approovResult, url: url.absoluteString)
            }
            warnOfPlaceholdersLeft(in: request, url: url, headers: allHeaders, isHTTPS: isHTTPS, status: status)
            return request
        }
        let shouldAddToken = try ApproovRequestPathError.callHook("handleInterceptorFetchTokenResult") {
            try mutator.handleInterceptorFetchTokenResult(approovResult, url: url.absoluteString)
        }
        if !isProtectedChannel {
            warnOfPlaceholdersLeft(in: request, url: url, headers: allHeaders, isHTTPS: isHTTPS, status: status)
        }
        if !isHTTPS || status == .badURL {
            // a request that is not https goes out as the app wrote it: no token, trace header, secure
            // string or signature is sent in cleartext
            return request
        }
        if !shouldAddToken && !isProtectedChannel {
            // nothing to add: a host not added to Approov, or a request the mutator sends without headers
            return request
        }

        var updated = request
        let changes = ApproovRequestMutations()
        // the token and trace headers, holding the status name after a failure status if it is to be sent
        if shouldAddToken && status != .unknownURL && status != .unprotectedURL {
            let tokenHeader = ApproovService.getTokenHeader()
            let tokenPrefix = ApproovService.getTokenPrefix()
            let token = (approovResult.token.isEmpty && ApproovService.getUseApproovStatusIfNoToken())
                ? statusName(status) : approovResult.token
            if token.isEmpty {
                // no token and no status to send: the header is left out rather than sent empty
                ApproovLog.log(.info, "ApproovService: no Approov token available, omitting the \(tokenHeader) header")
            } else {
                guard isHeaderCarriable(tokenPrefix) else {
                    throw ApproovRequestPathError.configuration("Approov header \(tokenHeader): invalid character in the token prefix")
                }
                guard isHeaderCarriable(token) else {
                    throw ApproovRequestPathError.sdkValue("token", header: tokenHeader)
                }
                updated.setValue(tokenPrefix + token, forHTTPHeaderField: tokenHeader)
                changes.setTokenHeaderKey(tokenHeader)
            }
            let traceHeader = ApproovService.getTraceIDHeader()
            let traceID = approovResult.traceID
            if !traceHeader.isEmpty, !traceID.isEmpty {
                guard isHeaderCarriable(traceID) else {
                    throw ApproovRequestPathError.sdkValue("trace ID", header: traceHeader)
                }
                updated.setValue(traceID, forHTTPHeaderField: traceHeader)
                changes.setTraceIDHeaderKey(traceHeader)
            }
        }

        // secure strings only on a protected channel, every placeholder ending as its value, its status
        // name, or as the app wrote it when the value cannot be carried or the mutator declined it
        if isProtectedChannel {
            try substituteHeaders(&updated, headers: allHeaders, mutator: mutator, changes: changes, recordARC: recordARC)
            if substitutesQuery {
                try substituteQueryParams(&updated, mutator: mutator, changes: changes, recordARC: recordARC)
            }
        }

        // the processed request callback, then the signer of the message signing mode
        updated = try ApproovRequestPathError.callHook("handleInterceptorProcessedRequest") {
            try mutator.handleInterceptorProcessedRequest(updated, changes: changes)
        }
        if let signer {
            updated = try ApproovRequestPathError.callHook("handleInterceptorProcessedRequest") {
                try signer.handleInterceptorProcessedRequest(updated, changes: changes)
            }
        }
        return recordingProtection(of: request, in: updated)
    }

    // the request property holding what the package changed on a request, which never holds a value the
    // package installed, only its digest
    private static let protectionKey = "io.approov.service.nsurlsession.protection"

    // a digest of a header value as the network stack keeps it, trimmed of surrounding whitespace
    private static func headerDigest(_ value: String) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespaces)
        return ApproovDefaultMessageSigning.sha256(data: Data(trimmed.utf8)).base64EncodedString()
    }

    // a copy of a request with the protection record set, or removed when it is nil
    private static func settingProtection(_ record: [String: Any]?, on request: URLRequest) -> URLRequest {
        guard let mutable = (request as NSURLRequest).mutableCopy() as? NSMutableURLRequest else {
            return request
        }
        if let record {
            URLProtocol.setProperty(record, forKey: protectionKey, in: mutable)
        } else {
            URLProtocol.removeProperty(forKey: protectionKey, in: mutable)
        }
        return mutable as URLRequest
    }

    /**
     * Gets the record of what the package changed on a request it protected.
     *
     * @param request is the request
     * @return the record, or nil if the package did not protect the request
     */
    static func protectionRecord(of request: URLRequest?) -> [String: Any]? {
        guard let request else {
            return nil
        }
        return URLProtocol.property(forKey: protectionKey, in: request) as? [String: Any]
    }

    /**
     * Records on the protected request what the package changed from the app's request: each header it
     * added or changed, with the app's own value and a digest of the installed one, the URL before and
     * after query substitution, and any body set as data, with its method. The body is kept so that a 307
     * or 308 follow-up, which carries the body as a stream, can be given its body again as data.
     *
     * @param original is the request as the app made it
     * @param protected is the request the package protected
     * @return the protected request carrying the record
     */
    private static func recordingProtection(of original: URLRequest, in protected: URLRequest) -> URLRequest {
        let before = original.allHTTPHeaderFields ?? [:]
        var headers: [[String: Any]] = []
        for (name, value) in protected.allHTTPHeaderFields ?? [:] {
            let appValue = before.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value
            if appValue == value {
                continue
            }
            var entry: [String: Any] = ["name": name, "installed": headerDigest(value)]
            if let appValue {
                entry["app"] = appValue
            }
            headers.append(entry)
        }
        var record: [String: Any] = ["headers": headers]
        if let originalURL = original.url, let protectedURL = protected.url, originalURL != protectedURL {
            record["originalURL"] = originalURL.absoluteString
            record["protectedURL"] = protectedURL.absoluteString
        }
        if headers.isEmpty && record["protectedURL"] == nil {
            return protected
        }
        if let body = original.httpBody {
            record["body"] = body
            record["method"] = original.httpMethod ?? "GET"
        }
        return settingProtection(record, on: protected)
    }

    /**
     * Gets the body of a protected attempt for its redirect follow-up, if the follow-up carries the body
     * as a stream and keeps the method, as a 307 or 308 follow-up does. The stream itself is never read.
     *
     * @param record is the record of the attempt that was redirected
     * @param followUp is the follow-up request
     * @return the body of the attempt, or nil if the follow-up does not carry it as a stream
     */
    static func redirectBody(from record: [String: Any]?, for followUp: URLRequest) -> Data? {
        guard let record, let body = record["body"] as? Data, let method = record["method"] as? String,
              followUp.httpBody == nil, followUp.httpBodyStream != nil,
              (followUp.httpMethod ?? "GET") == method else {
            return nil
        }
        return body
    }

    /**
     * Strips what the package added to a request it protected. A header still holding the value the
     * package installed is restored to the app's own value, or removed if the app had none, while a header
     * the app changed since is kept. A substituted query is restored to the app's placeholder only if the
     * URL is still the one the protection was applied to. Any other URL is left exactly as it is.
     *
     * @param request is the request, which may be a later attempt of a protected request
     * @param record is the record of the protection, by default the one the request carries
     * @return the request without the package's protection
     */
    static func stripProtection(_ request: URLRequest, record: [String: Any]? = nil) -> URLRequest {
        guard let record = record ?? protectionRecord(of: request) else {
            return request
        }
        var stripped = request
        for entry in record["headers"] as? [[String: Any]] ?? [] {
            guard let name = entry["name"] as? String, let installed = entry["installed"] as? String,
                  let current = stripped.value(forHTTPHeaderField: name), headerDigest(current) == installed else {
                continue
            }
            stripped.setValue(entry["app"] as? String, forHTTPHeaderField: name)
        }
        if let protectedURL = record["protectedURL"] as? String, stripped.url?.absoluteString == protectedURL,
           let originalURL = (record["originalURL"] as? String).flatMap({ URL(string: $0) }) {
            stripped.url = originalURL
        }
        return settingProtection(nil, on: stripped)
    }

    /**
     * Logs a warning for each substitution header or query parameter a request carries that will go out
     * as the app wrote it because the request is not https or its token fetch returned BAD_URL. The field
     * is named, never its value.
     */
    private static func warnOfPlaceholdersLeft(in request: URLRequest, url: URL, headers: [String: String],
                                               isHTTPS: Bool, status: ApproovTokenFetchStatus) {
        guard !isHTTPS || status == .badURL else {
            return
        }
        let reason = isHTTPS ? "BAD_URL" : "not https"
        for (header, _) in ApproovService.getSubstitutionHeaders() where headerValue(header, in: headers) != nil {
            ApproovLog.log(.warning, "ApproovService: secure string header \(header) not substituted: \(reason)")
        }
        let present = Set(queryOccurrences(in: url.absoluteString).map { $0.name })
        for key in ApproovService.getSubstitutionQueryParams() where present.contains(key) {
            ApproovLog.log(.warning, "ApproovService: secure string query parameter \(key) not substituted: \(reason)")
        }
    }

    /**
     * Substitutes the secure strings named by the substitution headers of a request on a protected
     * channel. A SUCCESS the mutator accepts replaces the placeholder if a header can carry the value,
     * otherwise the placeholder stays with a warning; a SUCCESS the mutator declines leaves it; UNKNOWN_KEY
     * leaves the value as the app wrote it, as in 3.5.x, since it is not a secure string key; any other
     * status replaces it with the status name after the prefix.
     */
    private static func substituteHeaders(_ request: inout URLRequest, headers: [String: String],
                                          mutator: ApproovServiceMutator, changes: ApproovRequestMutations,
                                          recordARC: (String) -> Void) throws {
        var substituted: [String] = []
        for (header, prefix) in ApproovService.getSubstitutionHeaders() {
            guard let value = headerValue(header, in: headers), value.hasPrefix(prefix), value.count > prefix.count else {
                continue
            }
            let key = String(value.dropFirst(prefix.count))
            let result = Approov.fetchSecureStringAndWait(key, nil)
            recordARC(result.arc)
            ApproovLog.log(.debug, "ApproovService: header substitution: \(header), \(statusName(result.status)), ARC: \(result.arc)")
            let accepted = try ApproovRequestPathError.callHook("handleInterceptorHeaderSubstitutionResult") {
                try mutator.handleInterceptorHeaderSubstitutionResult(result, header: header)
            }
            if result.status == .success {
                guard accepted, let secret = result.secureString else {
                    continue
                }
                if isHeaderCarriable(secret) {
                    request.setValue(prefix + secret, forHTTPHeaderField: header)
                    substituted.append(header)
                } else {
                    ApproovLog.log(.warning, "ApproovService: secure string header \(header) not substituted: the value cannot be carried in a header")
                }
            } else if result.status == .unknownKey {
                // not a secure string key, so the value is the app's own and is left as it is
            } else {
                request.setValue(prefix + statusName(result.status), forHTTPHeaderField: header)
            }
        }
        if !substituted.isEmpty {
            changes.setSubstitutionHeaderKeys(substituted)
        }
    }

    // an occurrence of a query parameter: its name and the range of its value in the URL string, both
    // as they are written in the URL
    struct QueryOccurrence {
        let name: String
        let value: Range<String.Index>
    }

    /**
     * Finds every query parameter in a URL string as it is written, without decoding or re-encoding it.
     *
     * @param urlString is the URL string
     * @return the occurrences in order
     */
    static func queryOccurrences(in urlString: String) -> [QueryOccurrence] {
        guard let queryStart = urlString.firstIndex(of: "?") else {
            return []
        }
        let queryEnd = urlString[queryStart...].firstIndex(of: "#") ?? urlString.endIndex
        var occurrences: [QueryOccurrence] = []
        var fieldStart = urlString.index(after: queryStart)
        while fieldStart <= queryEnd {
            let fieldEnd = urlString[fieldStart..<queryEnd].firstIndex(of: "&") ?? queryEnd
            if let equals = urlString[fieldStart..<fieldEnd].firstIndex(of: "=") {
                let name = String(urlString[fieldStart..<equals])
                occurrences.append(QueryOccurrence(name: name, value: urlString.index(after: equals)..<fieldEnd))
            }
            if fieldEnd == queryEnd {
                break
            }
            fieldStart = urlString.index(after: fieldEnd)
        }
        return occurrences
    }

    // the value of the query occurrence at a position, as written, if the URL still has the same
    // occurrences with the same name there
    private static func readBack(of name: String, at position: Int, count: Int, in urlString: String) -> String? {
        let found = queryOccurrences(in: urlString)
        guard found.count == count, found[position].name == name else {
            return nil
        }
        return String(urlString[found[position].value])
    }

    /**
     * Substitutes the secure strings named by every occurrence of each substitution query parameter of a
     * request on a protected channel, each with its own outcome as for headers. A value is used only if
     * the URL carries it unchanged: the candidate URL must parse and give the value back, as written or
     * percent-decoded, in the same place. The key is matched as a literal string, and nothing else in
     * the URL is changed.
     */
    private static func substituteQueryParams(_ request: inout URLRequest, mutator: ApproovServiceMutator,
                                              changes: ApproovRequestMutations,
                                              recordARC: (String) -> Void) throws {
        guard let original = request.url?.absoluteString else {
            return
        }
        let keys = ApproovService.getSubstitutionQueryParams()
        var urlString = original
        var substituted: [String] = []
        var index = 0
        while true {
            let occurrences = queryOccurrences(in: urlString)
            guard index < occurrences.count else {
                break
            }
            let occurrence = occurrences[index]
            index += 1
            guard keys.contains(occurrence.name) else {
                continue
            }
            let written = String(urlString[occurrence.value])
            guard !written.isEmpty else {
                continue
            }
            let result = Approov.fetchSecureStringAndWait(written.removingPercentEncoding ?? written, nil)
            recordARC(result.arc)
            ApproovLog.log(.debug, "ApproovService: query parameter substitution: \(occurrence.name), \(statusName(result.status)), ARC: \(result.arc)")
            let accepted = try ApproovRequestPathError.callHook("handleInterceptorQueryParamSubstitutionResult") {
                try mutator.handleInterceptorQueryParamSubstitutionResult(result, queryKey: occurrence.name)
            }
            let replacement: String
            if result.status == .success {
                guard accepted, let secret = result.secureString else {
                    continue
                }
                replacement = secret
            } else if result.status == .unknownKey {
                // not a secure string key, so the value is the app's own and is left as it is
                continue
            } else {
                replacement = statusName(result.status)
            }
            var candidate = urlString
            candidate.replaceSubrange(occurrence.value, with: replacement)
            guard let carried = URL(string: candidate)?.absoluteString,
                  readBack(of: occurrence.name, at: index - 1, count: occurrences.count, in: carried)
                    .map({ $0 == replacement || $0.removingPercentEncoding == replacement }) == true else {
                ApproovLog.log(.warning, "ApproovService: secure string query parameter \(occurrence.name) not substituted: the value cannot be carried in the URL")
                continue
            }
            urlString = carried
            if result.status == .success {
                substituted.append(occurrence.name)
            }
        }
        if urlString != original, let url = URL(string: urlString) {
            request.url = url
            changes.setSubstitutionQueryParamResults(originalURL: original, substitutionQueryParamKeys: substituted)
        }
    }
}

// the forms of the ApproovService methods that take or return Swift types
public extension ApproovService {
    /**
     * Sets the service mutator that makes the decisions of the package, such as .ALWAYS_PROCEED or a
     * signer from ApproovDefaultMessageSigning. Passing nil reinstates the default, .CLOSE_FAILURE.
     * Initialization reinstates the default too.
     *
     * @param mutator is the service mutator, or nil for the default
     */
    static func setServiceMutator(_ mutator: ApproovServiceMutator?) {
        __setServiceMutator(mutator)
    }

    /**
     * Gets the service mutator that makes the decisions of the package.
     *
     * @return the service mutator (never nil)
     */
    static func getServiceMutator() -> ApproovServiceMutator {
        return ApproovServiceMutatorBridge.shared.serviceMutator
    }

    /**
     * Gets the current time corrected to the Approov servers' clock, in milliseconds since the epoch.
     * Message signatures take their created and expires times from it. If the Approov SDK gives no time,
     * it is the device clock.
     *
     * @return the current time in milliseconds, adjusted to the Approov servers' clock
     * @throws ApproovServiceError if Approov protection is not enabled
     */
    static func getServerAdjustedCurrentTimeMS() throws -> Int64 {
        if !isApproovEnabled() {
            ApproovLog.log(.error, "ApproovService: getServerAdjustedCurrentTimeMS: SDK not initialized")
            throw ApproovServiceError.permanentError(message: "getServerAdjustedCurrentTimeMS: SDK not initialized")
        }
        return ApproovServiceMutatorBridge.serverAdjustedTimeMS()
    }
}
