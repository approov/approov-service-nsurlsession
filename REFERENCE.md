# Reference

The public methods of `ApproovService`, and the classes you use with it. Import the package:

```objectivec
#import "ApproovNSURLSession.h"
```

In Swift, import both modules. The Swift module adds the forms of `setServiceMutator` and `getServerAdjustedCurrentTimeMS` that take Swift types:

```swift
import ApproovNSURLSession
import ApproovNSURLSessionObjC
```

A direct method that fails sets its `NSError` out-parameter. The error has the domain `approov`, code 499, and a `type` in its `userInfo`:

- `network`: a temporary networking issue. Offer a retry.
- `rejection`: attestation was rejected. `userInfo` holds `rejectionARC` and `rejectionReasons` when they are enabled.
- `general`: not retryable in normal flows.

What a request fails with is in [errors your app can see](ADVANCED.md#errors-your-app-can-see).

## initialize:error:

Initializes the package with your Approov account ID, from your onboarding email or `approov sdk -getConfigString`. Call it once, when your app starts. Each call that is not ignored resets the configuration to its defaults. This includes the header names, the status flag, the service mutator, message signing, substitutions, exclusions and the binding header. The logging level is kept.

```objectivec
NSError *error = nil;
[ApproovService initialize:@"<your-approov-account-id>" error:&error];
```

It sets `error` (type `general`) in these cases:

* the account ID is not valid
* the account ID is different from the one Approov already uses in this app
* the Swift part of the package (`ApproovServiceMutatorBridge`) is not in the app

 The configuration then does not change. `""` starts the package in bypass mode, without Approov protection. A later call with your account ID turns protection on. Once protection is on, a call with `""` is ignored.

`initialize:comment:error:` also passes a comment to Approov for [initialization options](https://docs.approov.io/direct-sdk-integration/initialization-options/#sdk-initialization-options).

## isApproovServiceEnabled

Returns whether the package is initialized, bypass mode included. `isInitialized` is the same, under its 3.5.x name.

## isApproovProtectionEnabled

Returns whether Approov protection is on: `NO` in bypass mode or before initialization. `isApproovEnabled` is the same, under its 3.5.x name.

## setTokenHeader:prefix:

Sets the header the Approov token is added on, and an optional prefix such as `@"Bearer "`. A `nil` prefix means none. The default is `Approov-Token` with no prefix. `getTokenHeader` and `getTokenPrefix` return them.

```objectivec
[ApproovService setTokenHeader:@"Authorization" prefix:@"Bearer "];
```

## setTraceIDHeader:

Sets the header that carries the optional Approov TraceID, a debug value. `nil` turns it off. The default is `Approov-TraceID`. `getTraceIDHeader` returns it, or `@""` if it is off.

```objectivec
[ApproovService setTraceIDHeader:nil];
```

## setUseApproovStatusIfNoToken:

When on, a request that proceeds without a token carries the token fetch status name, such as `NO_NETWORK`, in the token header. Under `CLOSE_FAILURE` it also lets network failures proceed. Off by default. `getUseApproovStatusIfNoToken` returns it. See [sending the status in the token header](ADVANCED.md#sending-the-status-in-the-token-header).

```objectivec
[ApproovService setUseApproovStatusIfNoToken:YES];
```

## Deprecated header names

The 3.5.x names still work and set the same values: `setApproovTokenHeader:`, `getApproovTokenHeader`, `setApproovTokenPrefix:`, `getApproovTokenPrefix`, `setApproovTraceIDHeader:` and `getApproovTraceIDHeader`.

## setLoggingLevel:

Sets the package's logging level: `ApproovLogLevelOff`, `ApproovLogLevelError`, `ApproovLogLevelWarning`, `ApproovLogLevelInfo` (the default) or `ApproovLogLevelDebug`. Every line the package writes follows it. The loggable token is written at debug level only. `getLoggingLevel` returns it.

```objectivec
[ApproovService setLoggingLevel:ApproovLogLevelDebug];
```

## setServiceMutator:

Installs a service mutator, which makes the request decisions. `ApproovCloseFailureMutator.shared` is the default and keeps the 3.5.x decisions. `ApproovAlwaysProceedMutator.shared` never fails a request because of its token fetch. A signer from `ApproovDefaultMessageSigning` adds message signing. `nil` reinstates the default. An object that is not an `ApproovServiceMutator` is logged as an error and changes nothing. `getServiceMutator` returns the mutator in force. See [service mutators](ADVANCED.md#service-mutators).

```objectivec
[ApproovService setServiceMutator:ApproovAlwaysProceedMutator.shared];
```

```swift
ApproovService.setServiceMutator(.ALWAYS_PROCEED)
```

## setDevKey:

Sets a [development key](https://approov.io/docs/latest/approov-usage-documentation/#using-a-development-key), so that a development build passes attestation.

## setBindingHeader:

Binds the Approov token to the value of a header your requests carry, such as `Authorization`. Only a hash of the value is sent to Approov. Do not mix it with `setDataHashInToken:`. `getBindingHeader` returns it.

```objectivec
[ApproovService setBindingHeader:@"Authorization"];
```

## setDataHashInToken:

Binds later tokens to the given data directly, instead of a header value. Only a hash of the data is sent to Approov.

## setInstallAttributes:error:

Sets an [install attributes token](https://approov.io/docs/latest/approov-usage-documentation/#application-installation-attributes), a signed JWT that is associated with this installation on later token fetches. It returns `NO` and sets `error` (`setInstallAttributes: SDK not initialized`) before initialization and in bypass mode. `setInstallAttrsInToken:` is deprecated.

## addSubstitutionHeader:requiredPrefix:

Names a header whose value, after the required prefix, is a [secure string](ADVANCED.md#secure-strings) key. The package replaces it with the secure string, or with the fetch status name if there is none. A value that is not a secure string key (`UNKNOWN_KEY`) is left as written. `removeSubstitutionHeader:` removes it, and `getSubstitutionHeaders` returns the headers mapped to their prefixes.

```objectivec
[ApproovService addSubstitutionHeader:@"Api-Key" requiredPrefix:nil];
[ApproovService addSubstitutionHeader:@"Authorization" requiredPrefix:@"Bearer "];
```

## addSubstitutionQueryParam:

Names a query parameter whose value is a secure string key. Every occurrence is substituted. `removeSubstitutionQueryParam:` removes it, and `getSubstitutionQueryParams` returns them.

```objectivec
[ApproovService addSubstitutionQueryParam:@"api_key"];
```

## addExclusionURLRegex:

Sends requests whose URL matches the pattern without any Approov processing. Their connections are still checked. A pattern that does not compile is logged as an error and not added. `removeExclusionURLRegex:` removes it.

```objectivec
[ApproovService addExclusionURLRegex:@"^https://example\\.com/unprotected/.*$"];
```

## precheck:

Checks whether the app passes attestation, for use in development. It needs secure strings to be enabled for the account. It sets `error` for a rejection, a network problem or another failure.

## getDeviceID

Returns the Approov device ID of this installation, or `nil` before initialization and in bypass mode. It is different for each app on a device, and may change when the app is reinstalled.

## fetchToken:error:

Fetches an Approov token for a URL, for a request the package cannot process. Never cache the token.

```objectivec
NSString *token = [ApproovService fetchToken:@"https://example.com/api" error:&error];
```

## getServerAdjustedCurrentTimeMS:

Returns the current time adjusted to the Approov servers' clock, in milliseconds since the epoch. If the Approov SDK does not provide it, it returns the device clock. Message signatures take their `created` and `expires` times from it. It returns 0 and sets `error` before initialization and in bypass mode. In Swift it is `try ApproovService.getServerAdjustedCurrentTimeMS()`.

## getAccountMessageSignature: and getInstallMessageSignature:

Sign a message with the account key, or with the install key, which is unique to the installation. They return `nil` if the key is not available. `getMessageSignature:` is deprecated and returns the account signature.

## fetchSecureString:newDef:error:

Fetches the secure string for a key. A non-`nil` `newDef` defines a value for this installation, and `@""` removes it. Never cache the value. It returns `nil` for a key that does not exist.

```objectivec
NSString *value = [ApproovService fetchSecureString:@"api_key" newDef:nil error:&error];
```

## fetchCustomJWT:error:

Fetches a custom JWT with the given JSON payload.

## getLastARC

Returns the [Attestation Response Code](https://approov.io/docs/latest/approov-usage-documentation/#attestation-response-code) of the most recent fetch the package made. This is a token, secure string or custom JWT fetch, for a request or a direct method. It makes no fetch of its own. It returns `@""` before the first fetch, if the fetch carried no ARC, or if ARC is not enabled.

## updateRequestWithApproov:sessionConfig:error:

Applies Approov protection to an `NSURLRequest` and returns the protected copy. If the request must not be sent, it sets `error` and returns the original request. The `HTTPAdditionalHeaders` of an optional session configuration are read for binding and substitution, and not added to the request. It may wait for a token fetch, so do not call it on the main thread. It does not check the connection.

## Message signing settings

`setMessageSigningMode:` turns message signing on for the signer of the package: `ApproovMessageSigningModeDisabled` (the default), `ApproovMessageSigningModeInstall`, `ApproovMessageSigningModeAccount` or `ApproovMessageSigningModeInstallAndAccount`. `setMessageSigningBodyDigestEnabled:` (default `YES`) adds a `Content-Digest` of the body, and `setMessageSigningBodyDigestRequired:` (default `NO`) fails a request whose digest cannot be generated. Each has a getter. See [message signing](ADVANCED.md#message-signing).

```objectivec
[ApproovService setMessageSigningMode:ApproovMessageSigningModeInstallAndAccount];
```

# ApproovNSURLSession

An `NSURLSession` that applies Approov protection to the tasks it creates. It has the class methods and task methods of `NSURLSession`. The package protects a task when your app first calls `resume` on it.

# Extension classes

These classes are in the Swift module `ApproovNSURLSession`. Objective-C code can use the members shown with an Objective-C form.

## ApproovServiceMutator

The Swift protocol of a service mutator. Every hook has a default, the `CLOSE_FAILURE` decision, so a mutator implements only the hooks it needs. A custom mutator is written in Swift. The standard mutators are `ApproovCloseFailureMutator.shared` (Swift `.CLOSE_FAILURE`, also `.DEFAULT`) and `ApproovAlwaysProceedMutator.shared` (Swift `.ALWAYS_PROCEED`). `ApproovServiceMutatorDefault` is deprecated. The hooks are listed in [service mutators](ADVANCED.md#service-mutators).

## ApproovRequestMutations

What the package changed on a request, passed to `handleInterceptorProcessedRequest`: `getTokenHeaderKey()`, `getTraceIDHeaderKey()`, `getSubstitutionHeaderKeys()`, `getSubstitutionQueryParamKeys()` and `getOriginalURL()`. A header or query parameter is listed only when it received a secure string.

## ApproovDefaultMessageSigning

The message signing mutator. `setDefaultFactory(_:)` sets the factory for every protected host, and `putHostFactory(hostName:factory:)` one for a single host. `generateDefaultSignatureParametersFactory()` returns the default factory. See [message signing](ADVANCED.md#message-signing).

| Member | Does |
|---|---|
| `combined()`, Objective-C `[ApproovDefaultMessageSigning combined]` | returns a new signer that adds both the install and the account signature. It makes the default decisions. Install it with `setServiceMutator` |
| `combined(decisions:)`, Objective-C `[ApproovDefaultMessageSigning combinedWithDecisions:]` | as `combined()`, but it makes the decisions of `decisions`, for example `.ALWAYS_PROCEED` |

## SignatureParametersFactory

Builds the signature parameters for each request:

| Method | Does |
|---|---|
| `setUseInstallMessageSigning()` | the install signature only (the default) |
| `setUseAccountMessageSigning()` | the account signature only |
| `setUseInstallAndAccountMessageSigning()` | both signatures |
| `setBodyDigestConfig(_:required:)` | the body digest algorithm, `DIGEST_SHA256` or `DIGEST_SHA512`, and whether it is required |
| `setAddCreated(_:)`, `setExpiresLifetime(_:)` | the `created` and `expires` parameters |
| `setAddApproovTokenHeader(_:)`, `setAddApproovTraceIDHeader(_:)` | whether the token and trace headers are covered |
| `addOptionalHeaders(_:)` | headers covered when present |

## ApproovServiceMutatorBridge

The Swift part of the package that `ApproovService` finds at runtime. Your app does not call it. `ApproovServiceMutatorBridge.shared.serviceMutator` is the same as `getServiceMutator` and `setServiceMutator`.
