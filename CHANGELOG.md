# Changelog

## [3.7.1]

- Fixed: the `@query` component now includes its leading `?`, as RFC 9421 requires.
- Fixed: the `@target-uri` component no longer includes the user information of the URL, such as `user:password@`, which URLSession never sends.
- Fixed: if the pins cannot be read, the connection relies on OS trust, as in 3.5.x. In 3.7.0 the package refused the connection.

## [3.7.0] - 2026-11-28

Entries marked **Breaking** need a source change.

### Changed
- Uses Approov iOS SDK 3.7.0, which requires iOS 12.0 or later. The minimum iOS version is now 12.0.
- **Breaking:** With CocoaPods, add this pod and the Approov SDK pod from GitHub to your `Podfile`, as the [README](README.md#cocoapods) shows. The CocoaPods trunk does not have version 3.7.0 of either pod.
- **Breaking:** A mutator hook that throws an error that is not in `NSURLErrorDomain` fails the request with an `NSURLErrorDomain` error (`NSURLErrorUnknown`) that names the hook. Your error is its underlying error. An `NSURLErrorDomain` error you throw reaches your app unchanged. The standard decisions still give the `approov` error.
- A failed secure string fetch no longer fails the request. The status name replaces the placeholder, such as `Api-Key: REJECTED`, so a backend that checks the value must expect it. A value that is not a secure string key (`UNKNOWN_KEY`) is left as your app wrote it, as in 3.5.x.
- A failed token fetch only affects requests to your Approov API domains, the hosts in your pin set. Requests to other hosts are sent unchanged.
- A request that goes ahead after a failed token fetch, such as on `NO_APPROOV_SERVICE`, carries the token header with an empty token after any prefix, and the trace header. If message signing is on, the request is signed. In 3.5.x the token header was left out. approov-service-urlsession does the same.
- With `setUseApproovStatusIfNoToken:YES` the token header holds the status name, such as `NO_NETWORK`, and network failures proceed instead of failing.
- A request that is not https goes out as your app wrote it. If the token fetch gives `BAD_URL` and the service mutator lets the request continue, the package adds no token, status, trace header, secure string or signature.
- APIs added with `approov api -add <domain> -noApproovToken` receive their secure strings.
- The service mutator is asked about every request: `handleInterceptorShouldProcessRequest` decides the exclusions, and `handleInterceptorProcessedRequest` is called when message signing is off too.
- The loggable token is logged at debug level only, and request logs show the host, not the URL.
- **Breaking:** A required body digest that cannot be generated, or an unsupported signature algorithm, fails the request with an `NSURLErrorDomain` error instead of an `approov` error.
- A missing install or account signature is logged as a warning once per process, and a request sent unsigned as an error once per process. Later occurrences are logged at debug level. If one signature cannot be produced, the request is sent with the other.
- Message signatures take their `created` and `expires` times from the Approov servers' clock.
- `ApproovDefaultMessageSigning` is a subclass of `NSObject`, so that Objective-C can use it.
- A connection that fails the certificate check fails with `NSURLErrorServerCertificateUntrusted` instead of `NSURLErrorCancelled`.
- Pins are matched to a host regardless of case or a trailing dot. A domain with no pins and no Managed Trust Roots connects on OS trust with a warning. Pins that cannot be read refuse the connection.
- Each redirect is protected afresh for its target: the package removes what it added and fetches a token for the target URL. See [redirects](ADVANCED.md#redirects).
- On a redirect, the package does not substitute the query parameters of the follow-up URL, because the server chose that URL. The exception is a follow-up URL that is the same as the URL of your request. Header substitution on a redirect does not change.
- Each redirect of a task uses the service mutator and the message signing mode that the task started with. If you set a different mutator while the task runs, the change applies to the next task.
- **Breaking:** While Approov is enabled, a task whose own `task.delegate` implements `URLSession:didReceiveChallenge:completionHandler:` or the redirect callback fails before it connects. Give that delegate to the session instead.
- WebSockets are not supported. The package checks a WebSocket connection, but adds no token to it. See [WebSockets](ADVANCED.md#websockets).

### Added
- The standard mutators `.CLOSE_FAILURE`, the default, which keeps the 3.5.x decisions, and `.ALWAYS_PROCEED`, which never aborts a request. Install one with `ApproovService.setServiceMutator(.ALWAYS_PROCEED)`, or `[ApproovService setServiceMutator:ApproovAlwaysProceedMutator.shared]` in Objective-C.
- The names shared by all Approov packages: `setTokenHeader:prefix:`, `getTokenHeader`, `getTokenPrefix`, `setTraceIDHeader:`, `getTraceIDHeader`, `getUseApproovStatusIfNoToken`, `isApproovServiceEnabled`, `isApproovProtectionEnabled`, `setInstallAttributes:error:`, `setServiceMutator:` and `getServiceMutator`.
- `getServerAdjustedCurrentTimeMS`, the current time adjusted to the Approov servers' clock where the Approov SDK provides it, otherwise the device clock.
- `getSubstitutionHeaders` and `getSubstitutionQueryParams`.
- `ApproovDefaultMessageSigning.combined()` and `combined(decisions:)` give a signer that adds both the install and the account signature and makes the decisions you pass, for example `ApproovService.setServiceMutator(ApproovDefaultMessageSigning.combined(decisions: .ALWAYS_PROCEED))`. In Objective-C, use `[ApproovDefaultMessageSigning combined]` or `combinedWithDecisions:`. See [message signing](ADVANCED.md#message-signing).
- `ApproovMessageSigningModeInstallAndAccount` and `SignatureParametersFactory.setUseInstallAndAccountMessageSigning()` add the account signature to the install signature.

### Deprecated
- `setApproovTokenHeader:`, `getApproovTokenHeader`, `setApproovTokenPrefix:`, `getApproovTokenPrefix`, `setApproovTraceIDHeader:`, `getApproovTraceIDHeader` and `setInstallAttrsInToken:`. Use the shared names above.
- `ApproovServiceMutatorDefault`. Use `.DEFAULT`, as in `ApproovService.setServiceMutator(.DEFAULT)`.

### Removed
- **Breaking:** `prefetch` and `setProceedOnNetworkFailure:`, which had no effect.

### Fixed
- `getLastARC` makes no token fetch of its own. It gives the ARC of the most recent fetch of the package.
- Requests in flight at once with different binding header values each receive a token bound to their own value.
- Query parameter substitution matches the key as written, substitutes every occurrence, and keeps the placeholder when the URL cannot carry the value.
- An exclusion pattern that is not a valid regular expression is logged as an error and not added.
- A task wrapped through a proxy is protected. A task that cannot be unwrapped, or whose request cannot be updated, fails with an error instead of being sent without Approov.
- One failed request no longer leaves its task suspended, and a task without a completion handler reports the real error, not `NSURLErrorCancelled`. The session and its other tasks are not affected.
- Calling `initialize` again no longer lets a task that is created or started meanwhile go out without Approov.
- A request sent again from `task.currentRequest` is protected afresh and its secret is never used as a key.
- A body redirected with 307 or 308 keeps its `Content-Digest`.
- Your session delegate now receives the WebSocket open and close callbacks.
- A session delegate that does not implement `URLSession:didBecomeInvalidWithError:` or `URLSessionDidFinishEventsForBackgroundURLSession:` no longer stops the app when the session becomes invalid or finishes its background events.
- The signed target URI is the URL as it is sent, without the fragment. It keeps the percent-encoding and an explicit default port, which URLSession sends in the `Host` header, so do not write `:443` or `:80` in your request URLs. A URL with no path is signed with the path `/`. `@authority` leaves out a default port and keeps any other. A host factory matches the host without regard to case or port.

## [3.5.5] - 2026-08-19

### Fixed

- Wire the secure-string substitution decisions to the service mutator. `handleInterceptorHeaderSubstitutionResult` and `handleInterceptorQueryParamSubstitutionResult` were declared on `ApproovServiceMutator` with default implementations but had **no call sites**: the Objective-C interceptor decided substitution with hardcoded status logic, so a custom mutator could not influence it at all. Both hooks are now reachable through `ApproovServiceMutatorBridgeProtocol` and are consulted per substitution. A mutator returning true substitutes, a mutator that throws fails the request with its own error, and a mutator returning false skips that substitution **for any status**, matching `approov-service-okhttp` and `approov-service-urlsession`, which have no post-mutator fallback at all. This is behaviour preserving without a custom mutator: the default mutator only declines without throwing for `UNKNOWN_KEY`, whose branch was already a no-op, so the typed errors this API has always produced are unchanged. A skip on a status the default policy would have failed on is logged at error level, since the placeholder is then transmitted unsubstituted with no error raised.
- Fix the default mutator's substitution policy for `NO_NETWORK`, `POOR_NETWORK` and `MITM_DETECTED`. The (previously unreachable) defaults returned `true`, which would have substituted from a result carrying no secure string and, for `MITM_DETECTED`, proceeded after the SDK reported interception. They now throw, matching `approov-service-urlsession` and `approov-service-okhttp`. This is why the hooks had to be wired and the defaults corrected in the same change: connecting them alone would have turned dead code into a live fail-open.

- Never emit an empty or prefix-only Approov token header. With no token available and `setUseApproovStatusIfNoToken` disabled, the header was still set to the prefix plus an empty string, producing `Approov-Token: Bearer ` or an empty value. It is now omitted; the status fallback remains the supported way to give the backend evidence that Approov ran.
- Never emit an empty trace-ID header. The guard tested `result.traceID != nil`, but the SDK returns an empty string when no trace ID is available, so an empty-valued header could be sent. It now tests the value's length. Regression test added and negative-checked.
- Log at error level whenever `updateRequestWithApproov` returns a request without applying Approov processing. Eight such returns wrote only to the `error` out-parameter, so a caller passing `NULL` — permitted by the `_Nullable` annotation — received an unprotected request with no error and, at three of the sites, no log at any level. Rejections were the worst case: an attestation rejection silently produced an unmodified request. The `error` writes are also now braced, since the un-braced two-line bodies were one edit away from letting a log statement escape the guard.
- Restored the telemetry regression test dropped in `c5f1d60`. It no longer needs an new test-fixture accessor: the fixture already emits the user property as the `user_property` token claim, so the test decodes the issued token and asserts a versioned `approov-service-nsurlsession/…` identifier, which is what actually reaches an attestation rather than what the source contains.

- Message signing now conforms to the fail-open policy. Every signature-build failure — building the signature base, retrieving or decoding the install/account signature, decoding the ES256 ASN.1/DER signature, or serializing the signature headers — now logs at error and proceeds **unsigned** instead of aborting the request, since the backend is the enforcement point. Only a **required body digest** that cannot be generated or serialized, and an **unsupported or missing signature algorithm**, still fail closed. A **non-required** body digest that cannot be generated or serialized now also fails open, and any signature headers already present on the request (`Signature`, `Signature-Input`, `Signature-Base-Digest`) plus any `Content-Digest` this layer added are removed on every fail-open path, so a request that proceeds unsigned carries no stale or uncovered signing artifacts.
- `setUserProperty` reported the bare `"approov-service-nsurlsession"` lock object instead of a versioned telemetry string; it now reports `approov-service-nsurlsession/<version>` (stamped from the release tag), so the active service-layer version is visible in server logs.
- `updateRequestWithApproov:...error:` wrote through the `error` out-parameter without a nil check in the header/query secure-string substitution paths; a caller passing `NULL` (permitted by the `_Nullable` annotation) would crash on a rejection or network failure. All such writes are now guarded.
- The CocoaPods pod failed to compile with Xcode 27 on iOS and watchOS: `'approov_service_nsurlsession/approov_service_nsurlsession.h' file not found`. The Swift-generated `approov_service_nsurlsession-Swift.h` imports the module's umbrella header by that name, which CocoaPods does not generate. Added `approov_service_nsurlsession.h` as that umbrella header. Swift Package Manager builds were not affected.

### Documentation

- Corrected the initialization failure contract in `REFERENCE.md`, which contradicted itself and the code in four places. `initialize:comment:error:` returns **before** any service-layer state is touched when the SDK reports a real failure or the Swift bridge cannot be found, so the previous state survives: a layer that was protecting traffic keeps protecting it, and a layer in empty-config bypass mode stays in bypass mode with `isInitialized` true and `isApproovEnabled` false. Only a first-ever initialization failure leaves the layer uninitialized. The document previously also stated the opposite ("leaves the service layer uninitialized"), including for a failed upgrade out of bypass mode, which must remain intact.

### CI

- **Replace the release-time version stamping with a merge gate.** main now carries the released version rather than a `dev` placeholder, because the placeholder compiled `approov-service-nsurlsession/dev` into every non-release build, so the backend could not tell which version a device ran. The new `verify-version` job refuses any change whose CHANGELOG top entry is not a bare `## [x.y.z]` heading — which is what stops `[UNRELEASED]` reaching main — and requires the podspec, `Package.swift`, the compiled telemetry string and both README dependency snippets to carry that same version. It also rejects a version below the newest tag, and rejects reusing an existing tag when anything under `Sources/`, `Package.swift` or the podspec changed; a docs- or CI-only change may reuse the current version, and there is then nothing new to tag.
- **Tagging is manual.** Merging to main never tags. To release, a maintainer runs the `Build and Test` workflow on main with the version to tag; the `tag-release` job re-runs `build-and-test` and `verify-version`, then tags that commit. It fails, rather than skipping, when run from any branch other than main, when the requested version differs from the CHANGELOG top entry, or when the tag already exists. There is no stamping commit, so a tag cannot point at unstamped content.

- **Note on scope:** SPM consumes tags directly, so a SwiftPM release is complete once `tag-release` has tagged and pushed. Publishing the podspec to CocoaPods trunk is **deliberately not** automated: CocoaPods is end of life, so it is supported manually with a `pod trunk push` from the release tag. Swift Package Manager is the supported integration path going forward.

### Documentation

- `README.md` gains the two mandatory sections it was missing (`Manifest / Project Changes` and `Initializing ApproovService`), and the initialization example now shows the **empty-config bypass fallback** on failure, without which a failed initialization leaves the layer uninitialized rather than in bypass mode. Added the bundled Approov SDK badge and switched the SwiftPM badge to a live tag version.
- Corrected the hybrid Swift/Objective-C snippet: both `initialize` overloads are `void` with a trailing `NSError**`, so Swift imports them as **throwing** - the previously documented `error:` argument form does not exist.
- `REFERENCE.md` corrected on two contracts it described backwards: initialization state is reset only **after** SDK success, so a failed call leaves the previous state (including bypass mode) intact; and message-signing failures are fail-open as described above, rather than propagated as request failures.

- GitHub-style README: added status badges and an `initialize` failure-handling example (correlation/session id + `getDeviceID` logging on success, unprotected fallback on failure) and a note that initialization must succeed before any protected request. Documented the same on the `initialize` method.


## [3.5.4] - 2026-05-28

### Added

- Added automatic HTTP message signing support for protected NSURLSession requests.
- Added configurable message signing modes for install and account signatures (`ApproovMessageSigningModeDisabled`, `ApproovMessageSigningModeInstall`, `ApproovMessageSigningModeAccount`).
- Added optional and required request body digest handling for message signing via `setMessageSigningBodyDigestEnabled:` and `setMessageSigningBodyDigestRequired:`.
- Added Swift `ApproovServiceMutatorBridge` for custom mutator support, message signing integration, and pinning decision delegation.
- Added status-token fallback support via `setUseApproovStatusIfNoToken:`, allowing configured non-token Approov statuses to be sent in the token header when no token is available.
- Added `isInitialized` and `isApproovEnabled` to distinguish bypass mode (initialized but no SDK protection) from active Approov protection.
- Added service-layer logging controls: `setLoggingLevel:` / `getLoggingLevel` with levels `ApproovLogLevelOff`, `ApproovLogLevelError`, `ApproovLogLevelWarning`, `ApproovLogLevelInfo` (default), and `ApproovLogLevelDebug`.
- Added `getAccountMessageSignature:` and `getInstallMessageSignature:` for explicit per-key-type signing.
- Added `setApproovTraceIDHeader:` / `getApproovTraceIDHeader` for trace ID header control.

### Changed

- Simplified `initialize:comment:error:` — removed all service-layer re-initialization guards (`reinit`/`options:` comment prefix checks, same-config short-circuit, different-config early error). The service layer now forwards the config to the platform SDK and only resets internal state on success.
- Restores the empty-config reinitialization bypass guard (ignoring empty config after valid config).
- Automatically resets the custom service mutator back to the default mutator on any successful initialization.
- Moved Swift support files out of the legacy `ApproovURLSession` folder into `ApproovNSURLSessionSwift`.
- Updated package source paths to reflect the current Swift support folder layout.
- Updated REFERENCE.md with request lifecycle, mutator behavior, message signing, logging, pinning, and initialization contract documentation.

### Deprecated

- `setProceedOnNetworkFailure:` is now a no-op and logs a deprecation warning. Network failure behavior should be controlled via `ApproovServiceMutatorBridge`. The method is retained for source compatibility only.
- `getMessageSignature:` is deprecated in favour of `getAccountMessageSignature:` or `getInstallMessageSignature:`.
- `prefetch` is obsolete; the native SDK manages prefetching automatically after initialization.

### Fixed

- Fixed `initialize:comment:error:` to correctly capture and log the platform SDK boolean return (`NO` = already initialized with same config, treated as success).
- Fixed `setProceedOnNetworkFailure:` behavior: network failures are now always fail-closed. Callers relying on the old allow-through behavior must migrate to a custom `ApproovServiceMutator`.
- Fixed message signing: signing is now skipped for non-success token fetch paths. Signing requires token artifacts (the public key for install signing; the `mksid` for account signing) that are only available on a successful token fetch. A backend receiving a request with no Approov token has no key material to verify any signature.
- Fixed message-signing error propagation so required body digest failures and other non-SDK signing construction errors fail the request instead of silently forwarding it unsigned.
- Fixed `setApproovTokenPrefix:` so passing `nil` is normalized to an empty prefix rather than producing a `(null)` token header prefix.
- Fixed service-layer behavior so allowed failure/status responses can be surfaced consistently when token generation does not return a normal Approov token.
- Fixed logging behavior so NSURLSession exposes the same practical log level controls as the URLSession service layer.
- Fixed Swift support packaging after removing the legacy `ApproovURLSession` folder.
- Fixed RSA-3072 SPKI header construction: `rsa2048SPKIHeader` bytes were incorrectly used instead of `rsa3072SPKIHeader`, producing corrupt SPKI data for any RSA-3072 certificate and causing silent pinning failures for that key type.
- Fixed substitution header loop reading `prefix` from the original unlocked `substitutionHeaders` dictionary instead of from the already-captured thread-safe copy `subsHeaders`, eliminating a potential data race during concurrent `addSubstitutionHeader:` calls.
- Fixed `ApproovSessionTaskObserver`: replaced five `NSLog` calls with the appropriate `ApproovLog*` macros (`ApproovLogError`, `ApproovLogWarning`, `ApproovLogDebug`) so session task lifecycle events respect the configured service-layer log level rather than always emitting to the system log.
