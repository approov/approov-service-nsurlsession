import Approov
import Foundation
#if canImport(ApproovNSURLSessionObjC)
import ApproovNSURLSessionObjC
#endif

// ApproovRequestDecisions holds the service mutator and the signer of the message signing mode that decide a
// request, kept with a task so that every redirect of the task is decided as the task was
final class ApproovRequestDecisions: NSObject {
    let mutator: ApproovServiceMutator
    let signer: ApproovServiceMutator?

    init(mutator: ApproovServiceMutator, signer: ApproovServiceMutator?) {
        self.mutator = mutator
        self.signer = signer
    }
}

// ApproovServiceMutatorBridge gives the Objective-C part of the package the parts written in Swift: the
// service mutator, the request path and message signing
@objc(ApproovServiceMutatorBridge) public class ApproovServiceMutatorBridge: NSObject, ApproovServiceMutatorBridgeProtocol {
    @objc public static let shared = ApproovServiceMutatorBridge()

    // the state below is protected by lock
    private let lock = NSLock()
    private var _serviceMutator: ApproovServiceMutator = ApproovCloseFailureMutator.shared
    private var modeSigner: ApproovDefaultMessageSigning?
    private var lastARC = ""

    private override init() {
        super.init()
    }

    // the service mutator that makes the decisions, CLOSE_FAILURE unless the app sets another
    public var serviceMutator: ApproovServiceMutator {
        get { lock.lock(); defer { lock.unlock() }; return _serviceMutator }
        set { lock.lock(); defer { lock.unlock() }; _serviceMutator = newValue }
    }

    /**
     * Sets the service mutator from ApproovService.setServiceMutator. Nil reinstates CLOSE_FAILURE. An
     * object that is not a service mutator is refused with an error log and nothing changes.
     *
     * @param mutator is the service mutator, or nil for the default
     */
    @objc public func setServiceMutatorObject(_ mutator: Any?) {
        guard let mutator else {
            serviceMutator = ApproovCloseFailureMutator.shared
            ApproovLog.log(.debug, "ApproovService: applied ApproovServiceMutator.CLOSE_FAILURE")
            return
        }
        guard let serviceMutator = mutator as? ApproovServiceMutator else {
            ApproovLog.log(.error, "ApproovService: setServiceMutator: \(type(of: mutator)) is not an ApproovServiceMutator, mutator not changed")
            return
        }
        self.serviceMutator = serviceMutator
        ApproovLog.log(.debug, "ApproovService: applied \(String(describing: serviceMutator))")
    }

    // gets the service mutator for ApproovService.getServiceMutator
    @objc public func serviceMutatorObject() -> Any {
        return serviceMutator
    }

    // reinstates the default service mutator and clears the last ARC, on initialization
    @objc public func resetServiceMutator() {
        lock.lock()
        defer { lock.unlock() }
        _serviceMutator = ApproovCloseFailureMutator.shared
        lastARC = ""
    }

    /**
     * Sets the signer for the message signing mode of ApproovService.setMessageSigningMode. The signer
     * signs after the service mutator, unless the service mutator is a signer itself.
     *
     * @param mode is the ApproovMessageSigningMode value
     * @param bodyDigestEnabled is true to add a body digest
     * @param bodyDigestRequired is true if the request must fail when the body digest cannot be added
     */
    @objc public func configureMessageSigningMode(_ mode: Int, bodyDigestEnabled: Bool, bodyDigestRequired: Bool) {
        var signer: ApproovDefaultMessageSigning?
        if mode != ApproovMessageSigningMode.disabled.rawValue {
            let factory = ApproovDefaultMessageSigning.generateDefaultSignatureParametersFactory()
            if mode == ApproovMessageSigningMode.account.rawValue {
                _ = factory.setUseAccountMessageSigning()
            } else if mode == ApproovMessageSigningMode.installAndAccount.rawValue {
                _ = factory.setUseInstallAndAccountMessageSigning()
            } else {
                _ = factory.setUseInstallMessageSigning()
            }
            do {
                if bodyDigestEnabled {
                    _ = try factory.setBodyDigestConfig(ApproovDefaultMessageSigning.DIGEST_SHA256,
                                                        required: bodyDigestRequired)
                } else {
                    _ = try factory.setBodyDigestConfig(nil, required: false)
                }
            } catch {
                ApproovLog.log(.error, "ApproovService: error configuring body digest: \(error.localizedDescription)")
            }
            signer = ApproovDefaultMessageSigning().setDefaultFactory(factory)
        }
        lock.lock()
        defer { lock.unlock() }
        modeSigner = signer
    }

    // records the ARC of the most recent fetch, which an empty ARC clears
    @objc public func recordLastARC(_ arc: String?) {
        lock.lock()
        defer { lock.unlock() }
        lastARC = arc ?? ""
    }

    // gets the ARC of the most recent fetch for ApproovService.getLastARC
    @objc public func getLastARC() -> String {
        lock.lock()
        defer { lock.unlock() }
        return lastARC
    }

    // whether the device clock warning has been written in this process, protected by clockLock
    private static let clockLock = NSLock()
    private static var deviceClockWarned = false

    /**
     * Gets the current time from the Approov SDK, corrected to the Approov servers' clock. If the SDK
     * gives no time, because it is not initialized, the result is the device clock, with one warning.
     *
     * @return the current time in milliseconds since the epoch
     */
    static func serverAdjustedTimeMS() -> Int64 {
        let time = Approov.getServerAdjustedCurrentTimeMS()
        if time > 0 {
            return time
        }
        clockLock.lock()
        let firstUse = !deviceClockWarned
        deviceClockWarned = true
        clockLock.unlock()
        if firstUse {
            ApproovLog.log(.warning, "ApproovService: the Approov servers' time is unavailable, using the device clock")
        }
        return Int64(Date().timeIntervalSince1970 * 1000)
    }

    // gets the server adjusted time for ApproovService.getServerAdjustedCurrentTimeMS
    @objc public func serverAdjustedCurrentTimeMS() -> Int64 {
        return ApproovServiceMutatorBridge.serverAdjustedTimeMS()
    }

    // the decisions of the current service mutator and message signing mode
    private func decisionsNow() -> ApproovRequestDecisions {
        lock.lock()
        defer { lock.unlock() }
        let signer: ApproovServiceMutator? = (_serviceMutator is ApproovDefaultMessageSigning) ? nil : modeSigner
        return ApproovRequestDecisions(mutator: _serviceMutator, signer: signer)
    }

    /**
     * Gets the decisions of the current service mutator and message signing mode, which a task keeps when
     * it starts so that its redirects are decided as the task was.
     *
     * @return the decisions, an ApproovRequestDecisions
     */
    @objc public func currentDecisions() -> Any {
        return decisionsNow()
    }

    /**
     * Adds Approov protection to a request for ApproovService.updateRequestWithApproov, with the current
     * service mutator.
     *
     * @param request is the request to protect
     * @param sessionConfig gives any session headers
     * @return the protected request
     * @throws Error if the request must not be sent
     */
    @objc public func protectRequest(_ request: URLRequest, sessionConfig: URLSessionConfiguration?) throws -> URLRequest {
        return try protect(request, sessionConfig: sessionConfig, decisions: nil, substitutesQuery: true)
    }

    /**
     * Adds Approov protection to the request of a task, with the decisions the task keeps.
     *
     * @param request is the request to protect
     * @param sessionConfig gives any session headers
     * @param decisions is the result of currentDecisions, or nil for the current decisions
     * @return the protected request
     * @throws Error if the request must not be sent
     */
    @objc public func protectRequest(_ request: URLRequest, sessionConfig: URLSessionConfiguration?,
                                     decisions: Any?) throws -> URLRequest {
        return try protect(request, sessionConfig: sessionConfig, decisions: decisions, substitutesQuery: true)
    }

    /**
     * Adds Approov protection to the follow-up of a redirect, for the redirect callback. The server chose
     * the query of the follow-up, so its values are not substituted, unless the follow-up URL is the URL
     * of the app's own request.
     *
     * @param request is the follow-up request, without what the package added to the attempt that was redirected
     * @param original is the request the task started with
     * @param sessionConfig gives any session headers
     * @param decisions is the result of currentDecisions the task keeps, or nil for the current decisions
     * @return the protected follow-up
     * @throws Error if the follow-up must not be sent
     */
    @objc public func protectRedirect(_ request: URLRequest, original: URLRequest?,
                                      sessionConfig: URLSessionConfiguration?, decisions: Any?) throws -> URLRequest {
        let appURL = original.flatMap { ApproovRequestPath.stripProtection($0).url }
        let substitutesQuery = appURL != nil && request.url?.absoluteString == appURL?.absoluteString
        return try protect(request, sessionConfig: sessionConfig, decisions: decisions, substitutesQuery: substitutesQuery)
    }

    // adds Approov protection to a request with the given decisions, or the current ones
    private func protect(_ request: URLRequest, sessionConfig: URLSessionConfiguration?, decisions: Any?,
                         substitutesQuery: Bool) throws -> URLRequest {
        let decided = (decisions as? ApproovRequestDecisions) ?? decisionsNow()
        return try ApproovRequestPath.protect(request, sessionConfig: sessionConfig, mutator: decided.mutator,
                                              signer: decided.signer, substitutesQuery: substitutesQuery,
                                              recordARC: { self.recordLastARC($0) })
    }

    /**
     * Gets the follow-up of a redirect without what the package added to the attempt that was redirected,
     * for the redirect callback. A 307 or 308 follow-up gets the body of that attempt back as data.
     *
     * @param request is the follow-up request
     * @param previous is the attempt that was redirected, the task's current request
     * @param restoreBody is NO for an upload task, which sends its own body
     * @return the stripped follow-up, or nil if the package did not protect the attempt
     */
    @objc public func redirectFollowUp(_ request: URLRequest, previous: URLRequest?, restoreBody: Bool) -> URLRequest? {
        guard let record = ApproovRequestPath.protectionRecord(of: previous) ?? ApproovRequestPath.protectionRecord(of: request) else {
            return nil
        }
        var followUp = ApproovRequestPath.stripProtection(request, record: record)
        if restoreBody, let body = ApproovRequestPath.redirectBody(from: record, for: followUp) {
            followUp.httpBody = body
        }
        return followUp
    }

    @objc public func shouldProcessPinningRequest(_ request: URLRequest) -> Bool {
        return serviceMutator.handlePinningShouldProcessRequest(request)
    }
}
