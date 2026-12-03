# Advanced Options

A standard integration needs nothing from this document. You add the dependency, initialize, and use an `ApproovNSURLSession`, as the [README](README.md) shows. The options below change the defaults. Every method is in [REFERENCE.md](REFERENCE.md).

## What each request carries

What the package adds to a request depends on the kind of host and on the result of the token fetch for the request:

| Request goes to | Token fetch result | What the package adds |
| :--- | :--- | :--- |
| an API domain you added to Approov | `SUCCESS` | the token header, and the trace header when the SDK gives a trace ID. Your secure strings, or the [status of each one that could not be fetched](#secure-strings). The signatures, if you turned on [message signing](#message-signing). A checked connection. |
| a secrets-only domain, added with `approov api -add <domain> -noApproovToken` | `UNPROTECTED_URL` | your secure strings, or the status of each one that could not be fetched. A checked connection. No token, trace header or signatures. |
| a host not added to Approov | `UNKNOWN_URL` | nothing. The connection relies on OS trust. |
| a host added to Approov | a failure status | depends on the [service mutator](#what-happens-by-default) |
| a host not added to Approov | a failure status | nothing |

The headers your backend may receive:

* `Approov-Token` carries the Approov token. If no token could be fetched and the request goes ahead, the header holds an empty token after any prefix, or the [status name](#sending-the-status-in-the-token-header).
* `Signature` and `Signature-Input` carry the signatures, if you turned on [message signing](#message-signing). `Content-Digest` carries the body digest that they cover.
* `Approov-TraceID` is an optional debug header. Your backend passes it through unchanged.

## What happens by default

The package processes a task when your app first calls `resume` on it. It does not process a request before `initialize`, in [bypass mode](#bypass-initialization), to `localhost`, or to an [excluded URL](#excluding-urls). For every other request it fetches an Approov token for the request URL, then applies the decisions of the installed [service mutator](#service-mutators). There are two standard mutators:

* `ApproovCloseFailureMutator.shared` (`.CLOSE_FAILURE` in Swift) keeps the 3.5.x token decisions. It is the default. Each `initialize` that succeeds and `setServiceMutator:nil` put it back. Swift also names it `.DEFAULT`.
* `ApproovAlwaysProceedMutator.shared` (`.ALWAYS_PROCEED`) never fails a request because of its token fetch. Your backend then decides.

```objectivec
[ApproovService setServiceMutator:ApproovAlwaysProceedMutator.shared];
```

| Token fetch status, for a host added to Approov | `CLOSE_FAILURE` (default) | `ALWAYS_PROCEED` |
| :--- | :--- | :--- |
| `SUCCESS` | proceeds with the token, any trace header, the secure strings and any signatures | same |
| `UNPROTECTED_URL` | proceeds with the secure strings only | same |
| `NO_APPROOV_SERVICE` | proceeds with an empty token and any trace header, or the status | same |
| `NO_NETWORK`, `POOR_NETWORK`, `MITM_DETECTED` | fails with an error of type `network`, which the user can retry. With `setUseApproovStatusIfNoToken:YES` it proceeds with the status instead | proceeds with an empty token, or the status |
| `BAD_URL`, for a URL that is not https | fails with an error of type `general` | proceeds as your app wrote it, with no token, status, trace header, secure strings or signatures |
| any other status, such as `REJECTED` | fails with an error of type `general` | proceeds with an empty token, or the status |

A failure status for a host not added to Approov, or before the app has its first Approov configuration, sends the request unchanged. No standard mutator fails it. A request that goes ahead after a failed token fetch has no secure strings. If message signing is on, it is signed, and the signature covers the token header as sent.

Under either mutator, these still fail the request:

* a TLS connection that fails the check
* an abort that your own hooks ask for
* a message signing configuration error

### Sending the status in the token header

With `[ApproovService setUseApproovStatusIfNoToken:YES]`, a request that proceeds without a token carries the status name, such as `NO_NETWORK`, after any prefix. Under `CLOSE_FAILURE` the network statuses then proceed instead of failing, and `REJECTED` still fails. Without it, the token header holds an empty token after any prefix.

### Errors your app can see

A request that fails reports its error to the completion handler, or to your delegate's `URLSession:task:didCompleteWithError:`:

* A `CLOSE_FAILURE` decision gives an `NSError` with the domain `approov` and a `type` of `network` or `general`, as in 3.5.x. Its message names the status and the URL without user info, query or fragment, for example `Approov token fetch for https://api.example.com/v1/items: NO_NETWORK`.
* An `NSURLErrorDomain` error that your own mutator throws reaches your app unchanged.
* If your mutator throws any other error, the package gives an `NSURLErrorDomain` error with code `NSURLErrorUnknown`. Its message names the hook. Your error is in its `userInfo` under `NSUnderlyingErrorKey`.
* A message signing configuration error gives an `NSURLErrorDomain` error. This is a required body digest that cannot be generated, or an unsupported algorithm.
* A connection that fails the check fails with `NSURLErrorServerCertificateUntrusted`.

A failed request fails alone. The session and its other tasks are not affected.

## Message signing

The package can add RFC 9421 message signatures to every request that carries the Approov token header. Message signing is **off by default**. Turn it on with one of these calls, after `initialize`:

```objectivec
// the install signature, and the account signature too
[ApproovService setMessageSigningMode:ApproovMessageSigningModeInstallAndAccount];
// or a signer that also makes the decisions you choose
[ApproovService setServiceMutator:[ApproovDefaultMessageSigning combinedWithDecisions:ApproovAlwaysProceedMutator.shared]];
```

```swift
ApproovService.setServiceMutator(ApproovDefaultMessageSigning.combined(decisions: .ALWAYS_PROCEED))
```

* `setMessageSigningMode:` signs with the install signature (`ApproovMessageSigningModeInstall`), the account signature (`ApproovMessageSigningModeAccount`), or both. The signer runs after the service mutator, so it signs under any decisions.
* `combined` and `combinedWithDecisions:` return a signer that adds both signatures and makes the decisions you pass, or the default decisions. You install it as the service mutator, so another `setServiceMutator:` or an `initialize` removes it. Pass decisions that do not sign. If you pass a signer, only its decisions are used. A mutator of your own that calls another signer gets every request signed twice.

The install signature, `ecdsa-p256-sha256`, uses a key unique to the app installation, held in the Secure Enclave. Its dictionary member is `install`. Your backend can check it only if the Approov token carries the install public key: turn that on with `approov policy -setInstallPubKey on`. The account signature, `hmac-sha256`, uses a shared account key. Its member is `account`. If one signature cannot be produced, the request goes ahead with the other, or unsigned. The package logs a missing signature as a warning once per process. It logs a request sent unsigned as an error once per process. It logs later ones at debug level.

The default signature covers:

* the request method and target URI, exactly as the request is sent, without the fragment
* the token header, and the trace header when the package added one
* the `Authorization`, `Content-Length` and `Content-Type` headers, when present
* a SHA-256 `Content-Digest` of the body, when the body is in `HTTPBody`. A streamed body is not digested. A [307 or 308 redirect](#redirects) keeps its digest.
* a `created` time and a 15 second `expires`, from [getServerAdjustedCurrentTimeMS:](REFERENCE.md#getserveradjustedcurrenttimems), which follows the Approov servers' clock

Do not write a default port (`:443` for `https`, `:80` for `http`) in your request URLs. URLSession sends it, and the target URI is signed with it. A backend or edge that drops the default port, such as Cloudflare's `request.url`, then cannot rebuild the signed value. A non-default port, such as `:8443`, is fine.

`setMessageSigningBodyDigestRequired:YES` fails a request whose digest cannot be generated. To change the other choices, give a signer a factory from Swift, as [SignatureParametersFactory](REFERENCE.md#signatureparametersfactory) shows.

Your backend verifies the signatures as [Installation Message Signing](https://docs.approov.io/operations/message-signing/installation/) and [Account Message Signing](https://docs.approov.io/operations/message-signing/account/) describe.

## Header names

By default, the token goes in `Approov-Token` with no prefix, and the trace ID in `Approov-TraceID`. Change them when your backend expects the token in another header:

```objectivec
[ApproovService setTokenHeader:@"Authorization" prefix:@"Bearer "];
[ApproovService setTraceIDHeader:nil];   // no trace header
```

The 3.5.x names, such as `setApproovTokenHeader:`, still work and are deprecated.

## Bypass initialization

Initialize with `""` instead of the account ID to start the package in bypass mode. `isApproovServiceEnabled` is then `YES` and `isApproovProtectionEnabled` is `NO`. Requests go out with no Approov processing and no connection check beyond OS trust. Before any `initialize`, requests go out the same way.

A later `initialize` with the account ID turns Approov on, if the SDK accepts it. Once protection is on, the package ignores an `initialize` with `""`.

The package finds its Swift part, `ApproovServiceMutatorBridge`, at runtime. `initialize` with an account ID sets an error of type `general` and leaves the package uninitialized if the class is not in the app. This happens when the Swift target is not linked, when dead code stripping removes it, or when its `@objc(ApproovServiceMutatorBridge)` name is changed.

## Initialize, then configure

Call `initialize` once and check its error. Then make every configuration call your app needs. Each `initialize` that succeeds resets these settings to their defaults: the token, trace and binding headers, `setUseApproovStatusIfNoToken:`, message signing, the substitutions, the exclusions and the service mutator. It also clears `getLastARC`. It keeps the logging level.

## Token binding

[Token binding](https://docs.approov.io/backend-integration/token-binding/) ties the Approov token to the value of a header on the request, typically an OAuth `Authorization` header.

```objectivec
[ApproovService setBindingHeader:@"Authorization"];
```

The package reads the value from the request, or else from the session configuration's `HTTPAdditionalHeaders`, and matches the header name without regard to case. The SDK holds one binding value for the whole app, so the package sets the value and fetches the token in one locked step. Each token then carries the value of its own request. Do not mix `setBindingHeader:` with `setDataHashInToken:`.

## Secure strings

[Secure strings](https://docs.approov.io/backend-integration/secure-strings/) let you remove API keys and other secrets from your app. You put a key in a request header or query parameter, and the package replaces it with the secret before the request is sent.

```objectivec
[ApproovService addSubstitutionHeader:@"X-Api-Key" requiredPrefix:nil];
[ApproovService addSubstitutionQueryParam:@"api_key"];
```

The package substitutes only on an https request to a secrets-only domain, or to an API domain after a successful token fetch. If a fetch fails, the value is replaced by the status name, such as `REJECTED`, and the request goes ahead. A value that is not a secure string key (`UNKNOWN_KEY`) is left as your app wrote it. The package substitutes every occurrence of a query parameter, and changes nothing else in the URL. It leaves a key as written, with a warning, on a cleartext request and when a header or the URL cannot carry the secret unchanged.

## Excluding URLs

Requests whose URL matches an exclusion regular expression are sent without a token fetch. The expression is not anchored. Use `^` and `$` to match the whole URL. Connection checks still apply.

```objectivec
[ApproovService addExclusionURLRegex:@"^https://api\\.example\\.com/health.*"];
```

The default `handleInterceptorShouldProcessRequest` applies the exclusions. A mutator that overrides it drops them, unless it calls `ApproovCloseFailureMutator.CLOSE_FAILURE.handleInterceptorShouldProcessRequest(request)`.

## Connection validation

An `ApproovNSURLSession` checks the TLS connection to each domain you added to Approov, matched without regard to case or a trailing dot. The OS first evaluates the certificate chain. The package then compares the public key of each certificate in that chain with the pins for the domain. If the domain has no pins, it uses the Managed Trust Roots. With neither, the connection relies on OS trust, and the package logs one warning for each host. If the pins cannot be read, the package logs an error and the connection relies on OS trust. A connection that fails the check fails with `NSURLErrorServerCertificateUntrusted`.

`handlePinningShouldProcessRequest` on a mutator can turn the check off. The package checks a connection once, when it is opened, so the answer applies to every request that uses the connection.

### WebSockets

WebSockets are not supported. A WebSocket connection to your domain is checked, but no token or secure string is added to it. Your session delegate receives the WebSocket open and close callbacks.

### Custom authentication challenges

The package answers server trust challenges. Every other challenge, such as a client certificate, goes to your session delegate. While Approov protection is on, the package fails a task before it connects if the task's own `task.delegate` implements `URLSession:didReceiveChallenge:completionHandler:` or `URLSession:task:willPerformHTTPRedirection:newRequest:completionHandler:`. The task fails with an error of type `general`. Give that delegate to the session instead.

## Redirects

A redirect is protected again for its target. The package removes what it added to the previous request: the token, trace and signature headers, and the secure strings. So none of them reaches another host. Then it processes the follow-up as a new request, with a token fetch for the target URL. The server chose the follow-up URL. So the package does not substitute its query parameters, unless that URL is the same as the URL of your request. On a 307 or 308 redirect the follow-up keeps its body and has its `Content-Digest` again.

The package follows a redirect unchanged when it did not change the first request. So a host not added to Approov that redirects into one of your API domains sends the follow-up without protection. Add every domain your app calls.

## Service mutators

A service mutator, an `ApproovServiceMutator`, holds the package's decisions. It has one method for each decision, and the package asks the installed mutator at each decision point. The protocol is Swift, so you write your own mutator in Swift. Every method has a default, the `CLOSE_FAILURE` decision, so implement only what you need.

```swift
final class MyMutator: ApproovServiceMutator {
    func handleInterceptorFetchTokenResult(_ approovResults: ApproovTokenFetchResult, url: String) throws -> Bool {
        return try ApproovAlwaysProceedMutator.ALWAYS_PROCEED.handleInterceptorFetchTokenResult(approovResults, url: url)
    }
}
ApproovService.setServiceMutator(MyMutator())
```

| Hook | Decides |
| :--- | :--- |
| `handleInterceptorShouldProcessRequest` | whether the package processes a request at all |
| `handleInterceptorFetchTokenResult` | given the token fetch result, whether to send the request with its Approov headers, send it without them, or abort it |
| `handleInterceptorHeaderSubstitutionResult`, `handleInterceptorQueryParamSubstitutionResult` | whether to apply a secure string substitution |
| `handleInterceptorProcessedRequest` | final changes to the processed request. A signer from `ApproovDefaultMessageSigning` signs here |
| `handlePinningShouldProcessRequest` | whether the connection check applies to a request |

To fail a request on your own terms, throw an `NSURLErrorDomain` error (a `URLError`) from a hook. The direct methods, such as `fetchToken:error:`, do not ask the mutator.

## Diagnostics

The package writes a line for each token fetch and each secure string fetch at debug level, which is off by default:

```objectivec
[ApproovService setLoggingLevel:ApproovLogLevelDebug];
```

The lines appear in the Xcode console. `ApproovLogLevelOff` silences the package. The package never logs a token. It logs the [loggable form](https://docs.approov.io/core-concepts/approov-tokens/architecture-and-security/#loggable-tokens) of the result and the host of the request, for example:

```
ApproovService: token for api.example.com: {"did":"...","exp":1757400000,"arc":"IXPSB7TRK26LXE3M", ...}
```

The `arc` claim, the [Attestation Response Code](https://docs.approov.io/app-integration/frontend/attestation/#attestation-response-code), tells why attestation gave that result. `getLastARC` returns the ARC of the most recent fetch, without a fetch of its own.
