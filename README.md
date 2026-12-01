# Approov Package for NSURLSession

![SwiftPM](https://img.shields.io/github/v/tag/approov/approov-service-nsurlsession?label=SwiftPM&logo=swift&logoColor=white)
![CocoaPods](https://img.shields.io/cocoapods/v/approov-service-nsurlsession?logo=cocoapods&logoColor=white)
![Platforms](https://img.shields.io/badge/iOS-12%2B%20%7C%20watchOS%209%2B-000000?logo=apple&logoColor=white)
![Approov SDK](https://img.shields.io/badge/Approov%20SDK-3.7.0-6f42c1?logo=apple&logoColor=white)
![Message Signing](https://img.shields.io/badge/Message%20Signing-RFC%209421-1f6feb)
![Build](https://github.com/approov/approov-service-nsurlsession/actions/workflows/build_and_test.yml/badge.svg)

This package adds [Approov](https://www.approov.io) to an iOS or watchOS app that uses `NSURLSession` from Objective-C. After you initialize it, the package adds an Approov token to each request that your app sends to your API domains through an `ApproovNSURLSession`. The token, a signed JWT, provides proof of attestation. Your backend checks it to decide whether to accept or reject the request.

The package also checks the TLS connection to each of your API domains. A request goes ahead only if both the operating system and the [Managed Trust Roots](https://docs.approov.io/security-configuration/dynamic-pinning/#managed-trust-roots) configuration in your Approov account trust the connection. [Connection validation](ADVANCED.md#connection-validation) has the details.

A Swift app that uses `URLSession` uses [approov-service-urlsession](https://github.com/approov/approov-service-urlsession) instead.

## BEFORE YOU START

You need:

* an Approov account, trial or paid, and its account ID
* your API domains [added to Approov](https://docs.approov.io/getting-started/add-api-domains/). The package adds a token only to requests to these domains.

Then follow the steps below:

1. [Add the dependency](#adding-the-dependency).
2. [Initialize](#initializing) `ApproovService` with your account ID.
3. [Make your requests](#making-requests) through an `ApproovNSURLSession`.
4. [Look in the debug log](ADVANCED.md#diagnostics) to see that each request has a token.
5. [Register your app and check tokens on your backend](#next-steps). Until your backend checks the token, your API is not protected.

Optional features are in [ADVANCED.md](ADVANCED.md). Every method is in [REFERENCE.md](REFERENCE.md).

## ADDING THE DEPENDENCY

### Swift Package Manager

In Xcode, choose `File > Add Package Dependencies...`, enter `https://github.com/approov/approov-service-nsurlsession.git`, choose the dependency rule `Up to Next Major Version` from `3.7.0`, and add the `ApproovNSURLSession` product to your app target.

In a `Package.swift`:

```swift
dependencies: [
    .package(url: "https://github.com/approov/approov-service-nsurlsession.git", from: "3.7.0")
]
```

### CocoaPods

CocoaPods is end of life. Use Swift Package Manager for a new integration. For an existing one, add both pods to your `Podfile` and run `pod install`. The pods come from GitHub, not from the CocoaPods trunk:

```ruby
platform :ios, '12.0'
use_frameworks!
pod 'approov-service-nsurlsession', :git => 'https://github.com/approov/approov-service-nsurlsession.git', :tag => '3.7.0'
pod 'approov-ios-sdk', :git => 'https://github.com/approov/approov-ios-sdk.git', :tag => '3.7.0'
```

The package supports iOS 12 or later and watchOS 9 or later. It needs no `Info.plist` keys and no App Transport Security exceptions. Do not add `NSPinnedDomains`: the package applies the pins from your Approov account.

## INITIALIZING

Initialize `ApproovService` once, when your app starts, with your Approov account ID. Do this before your app sends its first request. A request sent before `initialize` goes out without Approov protection.

```objectivec
#import "ApproovNSURLSession.h"

NSError *error = nil;
// your Approov account ID, from your onboarding email or "approov sdk -getConfigString"
[ApproovService initialize:@"<your-approov-account-id>" error:&error];
if (error != nil) {
    // the value passed was not a valid account ID; run without Approov rather than not at all
    NSLog(@"Approov account ID rejected; starting in bypass mode: %@", error.localizedDescription);
    [ApproovService initialize:@"" error:nil];
} else if ([ApproovService isApproovProtectionEnabled]) {
    NSLog(@"Approov initialized; deviceID=%@", [ApproovService getDeviceID]);
}
// then configure, after initialize (which resets the configuration), for example:
// [ApproovService setTokenHeader:@"Authorization" prefix:@"Bearer "];
```

About this example:

* `initialize` sets `error` if the account ID is incomplete or changed. The example then starts the package in **bypass mode**, by initializing with `""`. In bypass mode the package sends requests without Approov protection.
* The package finds its Swift part at runtime. If your build strips it, `initialize` sets `error` and the package stays uninitialized. See [bypass initialization](ADVANCED.md#bypass-initialization).
* Make your configuration calls after `initialize`. Each `initialize` resets the configuration to its defaults. See [initialize, then configure](ADVANCED.md#initialize-then-configure).

From Swift, pass the error the same way: `ApproovService.initialize("<your-approov-account-id>", error: &error)`. If your app also uses approov-service-urlsession, both packages have an `ApproovService` class. Write `ApproovNSURLSessionObjC.ApproovService` for this package.

## MAKING REQUESTS

Use an `ApproovNSURLSession` wherever you would create an `NSURLSession`. It has the same class methods and task methods:

```objectivec
NSURLSession *session = [ApproovNSURLSession sessionWithConfiguration:NSURLSessionConfiguration.defaultSessionConfiguration];
NSURLSessionDataTask *task = [session dataTaskWithURL:[NSURL URLWithString:@"https://api.example.com/shapes"]
                                    completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
    // ...
}];
[task resume];
```

The package adds the protection when your app first calls `resume` on the task. Give your delegate to the session. While Approov protection is on, the package fails a task whose own `task.delegate` handles server trust or redirects. See [custom authentication challenges](ADVANCED.md#custom-authentication-challenges).

## CUSTOMIZING THE BEHAVIOUR

[ADVANCED.md](ADVANCED.md) explains how the package behaves and how to customize it:

* [What happens by default](ADVANCED.md#what-happens-by-default) when the package cannot fetch a token. By default, a request fails if the device has a network problem.
* [Service mutators](ADVANCED.md#service-mutators), which change those decisions, for example `[ApproovService setServiceMutator:ApproovAlwaysProceedMutator.shared]`
* [Message signing](ADVANCED.md#message-signing), which you turn on with one call. Your backend can check the install signature only if the Approov token carries the install public key. Turn that on for your account with `approov policy -setInstallPubKey on` (see [installation message signing](https://docs.approov.io/operations/message-signing/installation/)).
* [Header names](ADVANCED.md#header-names), [secure strings](ADVANCED.md#secure-strings), [token binding](ADVANCED.md#token-binding), [excluding URLs](ADVANCED.md#excluding-urls) and [redirects](ADVANCED.md#redirects)
* [Diagnostics](ADVANCED.md#diagnostics)

## NEXT STEPS

1. [Register your app's signing certificate](https://docs.approov.io/getting-started/add-app-signing-certificates/), so that your release builds pass attestation.
2. [Check tokens on your backend](https://docs.approov.io/getting-started/integrate-backend/), and signatures if you turned on message signing. This is the step that protects your API.
3. [Go live](https://docs.approov.io/getting-started/go-live/). Monitor first, then let your backend reject requests without a valid token.

## UPGRADING FROM 3.5.x

Read the [changelog](CHANGELOG.md) for the full list of changes. Test your app and backend together.

### Code changes

* `prefetch` and `setProceedOnNetworkFailure:` are removed. Use `[ApproovService setServiceMutator:ApproovAlwaysProceedMutator.shared]` to go ahead on network failures.
* A mutator hook that throws an error that is not in `NSURLErrorDomain`, and a message signing configuration error, now fail the request with an `NSURLErrorDomain` error. Check the error domain, not only the `approov` domain.
* A `task.delegate` that you assign directly to a task and that handles server trust or redirects now makes the task fail before it connects. Give that delegate to the session instead.
