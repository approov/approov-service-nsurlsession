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

#import <Foundation/Foundation.h>
#import <XCTest/XCTest.h>

@import ApproovNSURLSessionObjC;
@import MiniSDKTestSupport;

// the account configuration every test initializes with
static NSString *const Session370AccountConfig = @"#test-account#mAxOF0ekJUOC36J5XWmVmVipOcUoEdMjhPSp2FVtyTo=";

// a pin that matches no certificate
static NSString *const Session370WrongPin = @"AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=";

// Session370Delegate is the app's session delegate, recording how its tasks complete and whether it was told the
// session became invalid
@interface Session370Delegate : NSObject <NSURLSessionDataDelegate>
@property (atomic) BOOL invalidated;
@property (atomic, strong) NSError *completionError;
@property (atomic, strong) XCTestExpectation *completed;
@end

@implementation Session370Delegate

- (void)URLSession:(NSURLSession *)session didBecomeInvalidWithError:(NSError *)error {
    self.invalidated = YES;
}

- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task didCompleteWithError:(NSError *)error {
    self.completionError = error;
    [self.completed fulfill];
}

@end

// Session370SilentDelegate is an app session delegate that implements none of the optional delegate methods
@interface Session370SilentDelegate : NSObject <NSURLSessionDelegate>
@end

@implementation Session370SilentDelegate
@end

// Session370TrustDecidingDelegate is a task delegate that would decide server trust for its task
@interface Session370TrustDecidingDelegate : NSObject <NSURLSessionTaskDelegate>
@property (atomic) BOOL challenged;
@end

@implementation Session370TrustDecidingDelegate

- (void)URLSession:(NSURLSession *)session didReceiveChallenge:(NSURLAuthenticationChallenge *)challenge
 completionHandler:(void (^)(NSURLSessionAuthChallengeDisposition, NSURLCredential *))completionHandler {
    self.challenged = YES;
    completionHandler(NSURLSessionAuthChallengePerformDefaultHandling, nil);
}

@end

// Session370RedirectDecidingDelegate is a task delegate that would decide the redirects of its task
@interface Session370RedirectDecidingDelegate : NSObject <NSURLSessionTaskDelegate>
@end

@implementation Session370RedirectDecidingDelegate

- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task
willPerformHTTPRedirection:(NSHTTPURLResponse *)response newRequest:(NSURLRequest *)request
 completionHandler:(void (^)(NSURLRequest *))completionHandler {
    completionHandler(request);
}

@end

// Session370WebSocketListener is the app's session delegate, hearing that its WebSocket opened and closed
API_AVAILABLE(ios(13.0), macos(10.15))
@interface Session370WebSocketListener : NSObject <NSURLSessionWebSocketDelegate>
@property (atomic, strong) XCTestExpectation *opened;
@property (atomic, strong) XCTestExpectation *closed;
@end

@implementation Session370WebSocketListener

- (void)URLSession:(NSURLSession *)session webSocketTask:(NSURLSessionWebSocketTask *)webSocketTask
didOpenWithProtocol:(NSString *)protocol {
    [self.opened fulfill];
}

- (void)URLSession:(NSURLSession *)session webSocketTask:(NSURLSessionWebSocketTask *)webSocketTask
  didCloseWithCode:(NSURLSessionWebSocketCloseCode)closeCode reason:(NSData *)reason {
    [self.closed fulfill];
}

@end

// Session370ExposingTaskWrapper stands in for a proxy that forwards to the task it wraps and exposes it
@interface Session370ExposingTaskWrapper : NSProxy
@property (nonatomic, strong) NSURLSessionTask *inner;
- (instancetype)initWithTask:(NSURLSessionTask *)task;
- (NSURLSessionTask *)wrappedTask;
@end

@implementation Session370ExposingTaskWrapper

- (instancetype)initWithTask:(NSURLSessionTask *)task {
    self.inner = task;
    return self;
}

- (NSURLSessionTask *)wrappedTask {
    return self.inner;
}

- (NSMethodSignature *)methodSignatureForSelector:(SEL)selector {
    return [self.inner methodSignatureForSelector:selector];
}

- (void)forwardInvocation:(NSInvocation *)invocation {
    [invocation invokeWithTarget:self.inner];
}

@end

// Session370HidingTaskWrapper stands in for a proxy that hides the task it wraps
@interface Session370HidingTaskWrapper : NSObject
@property (atomic) BOOL cancelled;
- (void)cancel;
@end

@implementation Session370HidingTaskWrapper

- (void)cancel {
    self.cancelled = YES;
}

@end

// Session370BridgeHook passes every call to the real bridge, and runs a block once just before
// resetServiceMutator, which initialize calls after it has reset the configuration
@interface Session370BridgeHook : NSProxy
- (instancetype)initWithTarget:(id)target beforeReset:(void (^)(void))beforeReset;
@end

@implementation Session370BridgeHook {
    id _target;
    void (^_beforeReset)(void);
}

- (instancetype)initWithTarget:(id)target beforeReset:(void (^)(void))beforeReset {
    _target = target;
    _beforeReset = [beforeReset copy];
    return self;
}

- (NSMethodSignature *)methodSignatureForSelector:(SEL)selector {
    return [_target methodSignatureForSelector:selector];
}

- (BOOL)respondsToSelector:(SEL)selector {
    return [_target respondsToSelector:selector];
}

- (BOOL)conformsToProtocol:(Protocol *)protocol {
    return [_target conformsToProtocol:protocol];
}

- (void)forwardInvocation:(NSInvocation *)invocation {
    if (invocation.selector == @selector(resetServiceMutator) && _beforeReset != nil) {
        void (^beforeReset)(void) = _beforeReset;
        _beforeReset = nil;
        beforeReset();
    }
    [invocation invokeWithTarget:_target];
}

@end

/// The session and task behaviour of 3.7.0: a refused connection reports
/// NSURLErrorServerCertificateUntrusted; pins are looked up per host without regard to case or a trailing
/// dot; a listed host with no pins and no Managed Trust Roots connects on OS trust with one warning; pins that
/// cannot be read refuse the connection; a task delegate that would decide server trust or redirects fails its
/// task; a task wrapped through a proxy is observed through the task it wraps; one failed request fails alone
/// and reports its real error; and the app's delegate hears the WebSocket callbacks.
@interface Session370Tests : XCTestCase
@property (nonatomic, strong) NSMutableArray<NSString *> *warnings;
@end

@implementation Session370Tests

- (void)setUp {
    [super setUp];
    self.warnings = [NSMutableArray array];
    [MiniSDKAttesterProxyController reset];
    [MiniSDKAttesterProxyController resetSdkForTesting];
    [ApproovService clearMutatorBridgeOverrideForTesting];
    [ApproovService resetForTesting];
    [ApproovService setLoggingLevel:ApproovLogLevelOff];
}

- (void)tearDown {
    [ApproovService setLogSinkForTesting:nil];
    [ApproovService setLoggingLevel:ApproovLogLevelInfo];
    [ApproovService resetForTesting];
    [MiniSDKAttesterProxyController reset];
    [super tearDown];
}

#pragma mark - Helpers

- (NSURL *)targetURL {
    NSString *value = [NSProcessInfo processInfo].environment[@"TESTING_REPLY_URL"];
    XCTAssertNotNil(value, @"TESTING_REPLY_URL environment variable is not set");
    return [NSURL URLWithString:value];
}

// initializes the package with the test account, after loading a scenario that protects the target host
// with the given pins, or with the default scenario if there are none
- (void)initializeWithPins:(NSString *)pinsJSON {
    if (pinsJSON != nil) {
        NSString *caseName = [NSString stringWithFormat:@"pins-%@", NSUUID.UUID.UUIDString.lowercaseString];
        NSString *scenario = [NSString stringWithFormat:
            @"{\"activeCase\": \"%@\", \"cases\": {\"%@\": {\"protectedDomains\": [\"%@\"], "
            @"\"pins\": {\"public-key-sha256\": %@}}}}", caseName, caseName, [self targetURL].host, pinsJSON];
        [MiniSDKAttesterProxyController loadScenarioJSON:scenario];
    }
    NSError *error = nil;
    [ApproovService initialize:Session370AccountConfig comment:nil error:&error];
    XCTAssertNil(error);
    XCTAssertTrue([ApproovService isApproovEnabled]);
}

// sends a request with a completion handler through a new session and returns the error it completed with
- (NSError *)send {
    NSURLSession *session = [ApproovNSURLSession sessionWithConfiguration:
        [NSURLSessionConfiguration ephemeralSessionConfiguration]];
    XCTestExpectation *done = [self expectationWithDescription:@"request"];
    __block NSError *result = nil;
    [[session dataTaskWithURL:[self targetURL] completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        result = error;
        [done fulfill];
    }] resume];
    [self waitForExpectations:@[done] timeout:20];
    [session invalidateAndCancel];
    return result;
}

// collects the warnings the package writes
- (void)collectWarnings {
    [ApproovService setLoggingLevel:ApproovLogLevelWarning];
    NSMutableArray<NSString *> *warnings = self.warnings;
    [ApproovService setLogSinkForTesting:^(ApproovLogLevel level, NSString *line) {
        if (level == ApproovLogLevelWarning) {
            @synchronized(warnings) {
                [warnings addObject:line];
            }
        }
    }];
}

- (NSUInteger)warningCountNaming:(NSString *)text {
    @synchronized(self.warnings) {
        NSUInteger count = 0;
        for (NSString *line in self.warnings) {
            if ([line containsString:text] && [line containsString:@"OS trust"]) {
                count += 1;
            }
        }
        return count;
    }
}

// sets the result of the next token fetch of the test SDK
- (void)nextTokenFetch:(NSString *)status {
    [MiniSDKAttesterProxyController setNextAttestationDirectiveJSON:[NSString stringWithFormat:
        @"{\"operation\": \"fetchApproovToken\", \"response\": {\"status\": \"%@\"}}", status]];
}

// the value of a request header the echo worker saw
- (NSString *)headerFromReplyData:(NSData *)data key:(NSString *)key {
    if (data == nil) {
        return nil;
    }
    id object = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    NSDictionary *headers = [object isKindOfClass:[NSDictionary class]] ? object[@"headers"] : nil;
    if (![headers isKindOfClass:[NSDictionary class]]) {
        return nil;
    }
    id value = headers[key.lowercaseString] ?: headers[key];
    if ([value isKindOfClass:[NSArray class]]) {
        value = [(NSArray *)value firstObject];
    }
    return [value isKindOfClass:[NSString class]] ? value : nil;
}

#pragma mark - Pinning

- (void)testARefusedConnectionIsAnUntrustedCertificate {
    [self initializeWithPins:[NSString stringWithFormat:@"{\"%@\": [\"%@\"]}", [self targetURL].host, Session370WrongPin]];
    NSError *error = [self send];
    XCTAssertEqualObjects(error.domain, NSURLErrorDomain);
    XCTAssertEqual(error.code, NSURLErrorServerCertificateUntrusted, @"%@", error);
}

- (void)testARefusedConnectionIsAnUntrustedCertificateForADelegateTask {
    [self initializeWithPins:[NSString stringWithFormat:@"{\"%@\": [\"%@\"]}", [self targetURL].host, Session370WrongPin]];
    Session370Delegate *delegate = [[Session370Delegate alloc] init];
    delegate.completed = [self expectationWithDescription:@"task completed"];
    NSURLSession *session = [ApproovNSURLSession sessionWithConfiguration:[NSURLSessionConfiguration ephemeralSessionConfiguration]
                                                                 delegate:delegate delegateQueue:nil];
    [[session dataTaskWithURL:[self targetURL]] resume];
    [self waitForExpectations:@[delegate.completed] timeout:20];
    [session invalidateAndCancel];
    XCTAssertEqualObjects(delegate.completionError.domain, NSURLErrorDomain);
    XCTAssertEqual(delegate.completionError.code, NSURLErrorServerCertificateUntrusted, @"%@", delegate.completionError);
}

- (void)testPinsAreLookedUpWithoutCaseOrTrailingDot {
    // the exact key carries no pins, so only the normalised match brings in the pin that fails
    NSString *key = [[self targetURL].host.uppercaseString stringByAppendingString:@"."];
    [self initializeWithPins:[NSString stringWithFormat:@"{\"%@\": [\"%@\"]}", key, Session370WrongPin]];
    NSError *error = [self send];
    XCTAssertEqual(error.code, NSURLErrorServerCertificateUntrusted, @"%@", error);
}

- (void)testNoPinsAndNoTrustRootsConnectOnOSTrustWithOneWarning {
    // the host is listed with no pins of its own, and the Managed Trust Roots are empty
    NSString *host = [self targetURL].host;
    [self initializeWithPins:[NSString stringWithFormat:@"{\"*\": [], \"%@\": []}", host]];
    [self collectWarnings];
    XCTAssertNil([self send]);
    XCTAssertNil([self send]);
    XCTAssertEqual([self warningCountNaming:host.lowercaseString], 1u, @"%@", self.warnings);
}

- (void)testPinsThatCannotBeReadLetTheConnectionProceedOnOSTrust {
    [self initializeWithPins:nil];
    [MiniSDKAttesterProxyController setPinsUnavailable:YES];
    XCTAssertNil([self send]);
}

- (void)testAFailedPinFetchLetsTheConnectionProceedOnOSTrust {
    [self initializeWithPins:nil];
    [MiniSDKAttesterProxyController setNextPinningDirectiveJSON:@"{\"operation\": \"getPins\", \"shouldFail\": true}"];
    XCTAssertNil([self send]);
}

#pragma mark - Task delegates

// resumes a task with the given task delegate and returns the error it completed with
- (NSError *)sendWithTaskDelegate:(id<NSURLSessionTaskDelegate>)taskDelegate API_AVAILABLE(ios(15.0), macos(12.0)) {
    NSURLSession *session = [ApproovNSURLSession sessionWithConfiguration:
        [NSURLSessionConfiguration ephemeralSessionConfiguration]];
    XCTestExpectation *done = [self expectationWithDescription:@"request"];
    __block NSError *result = nil;
    NSURLSessionDataTask *task = [session dataTaskWithURL:[self targetURL]
                                        completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        result = error;
        [done fulfill];
    }];
    task.delegate = taskDelegate;
    [task resume];
    [self waitForExpectations:@[done] timeout:20];
    [session invalidateAndCancel];
    return result;
}

- (void)testATaskDelegateThatDecidesServerTrustFailsItsTask {
    if (@available(iOS 15.0, macOS 12.0, *)) {
        [self initializeWithPins:nil];
        Session370TrustDecidingDelegate *taskDelegate = [[Session370TrustDecidingDelegate alloc] init];
        NSError *error = [self sendWithTaskDelegate:taskDelegate];
        XCTAssertEqualObjects(error.domain, @"approov", @"%@", error);
        XCTAssertFalse(taskDelegate.challenged, @"the task delegate decided server trust");
    } else {
        XCTSkip(@"task delegates need iOS 15");
    }
}

- (void)testATaskDelegateThatDecidesRedirectsFailsItsTask {
    if (@available(iOS 15.0, macOS 12.0, *)) {
        [self initializeWithPins:nil];
        NSError *error = [self sendWithTaskDelegate:[[Session370RedirectDecidingDelegate alloc] init]];
        XCTAssertEqualObjects(error.domain, @"approov", @"%@", error);
    } else {
        XCTSkip(@"task delegates need iOS 15");
    }
}

- (void)testATaskDelegateIsLeftAloneWithoutApproov {
    if (@available(iOS 15.0, macOS 12.0, *)) {
        NSError *initError = nil;
        [ApproovService initialize:@"" comment:nil error:&initError];
        XCTAssertNil(initError);
        XCTAssertNil([self sendWithTaskDelegate:[[Session370TrustDecidingDelegate alloc] init]]);
    } else {
        XCTSkip(@"task delegates need iOS 15");
    }
}

#pragma mark - Wrapped tasks

- (void)testObservableTaskOfAGenuineTaskIsTheTaskItself {
    NSURLSession *session = [NSURLSession sessionWithConfiguration:[NSURLSessionConfiguration ephemeralSessionConfiguration]];
    NSURLSessionTask *task = [session dataTaskWithURL:[self targetURL]];
    XCTAssertTrue([ApproovSessionTaskObserver observableTask:task] == task);
    [session invalidateAndCancel];
}

- (void)testObservableTaskUnwrapsAWrapperThatExposesItsTask {
    NSURLSession *session = [NSURLSession sessionWithConfiguration:[NSURLSessionConfiguration ephemeralSessionConfiguration]];
    NSURLSessionTask *inner = [session dataTaskWithURL:[self targetURL]];
    Session370ExposingTaskWrapper *wrapper = [[Session370ExposingTaskWrapper alloc] initWithTask:inner];
    XCTAssertTrue([ApproovSessionTaskObserver observableTask:(NSURLSessionTask *)wrapper] == inner);
    [session invalidateAndCancel];
}

- (void)testObservableTaskIsNilForAWrapperThatHidesItsTask {
    Session370HidingTaskWrapper *wrapper = [[Session370HidingTaskWrapper alloc] init];
    XCTAssertNil([ApproovSessionTaskObserver observableTask:(NSURLSessionTask *)wrapper]);
}

- (void)testAnUnobservableTaskIsCancelledAndFailsWithAnError {
    [self initializeWithPins:nil];
    Session370HidingTaskWrapper *wrapper = [[Session370HidingTaskWrapper alloc] init];
    __block NSError *received = nil;
    [ApproovService interceptSessionTask:(NSURLSessionTask *)wrapper
                           sessionConfig:[NSURLSessionConfiguration ephemeralSessionConfiguration]
                       completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        received = error;
    }];
    XCTAssertTrue(wrapper.cancelled, @"an unobservable task must be cancelled");
    XCTAssertEqualObjects(received.domain, @"approov");
    XCTAssertTrue([received.localizedDescription containsString:@"Session370HidingTaskWrapper"], @"%@", received);
}

- (void)testAWrappedTaskIsSentWithAnApproovToken {
    [self initializeWithPins:nil];
    NSURLSessionConfiguration *configuration = [NSURLSessionConfiguration ephemeralSessionConfiguration];
    NSURLSession *session = [NSURLSession sessionWithConfiguration:configuration
        delegate:[[ApproovPinningURLSessionDelegate alloc] initWithDelegate:nil] delegateQueue:nil];
    XCTestExpectation *done = [self expectationWithDescription:@"request"];
    __block NSData *receivedData = nil;
    __block NSError *receivedError = nil;
    CompletionHandlerType handler = [ApproovSessionTaskObserver gatedCompletionHandler:
        ^(NSData *data, NSURLResponse *response, NSError *error) {
        receivedData = data;
        receivedError = error;
        [done fulfill];
    }];
    NSURLSessionDataTask *inner = [session dataTaskWithURL:[self targetURL] completionHandler:handler];
    Session370ExposingTaskWrapper *wrapper = [[Session370ExposingTaskWrapper alloc] initWithTask:inner];
    [ApproovService interceptSessionTask:(NSURLSessionTask *)wrapper sessionConfig:configuration completionHandler:handler];
    [(NSURLSessionTask *)wrapper resume];
    [self waitForExpectations:@[done] timeout:20];
    [session invalidateAndCancel];
    XCTAssertNil(receivedError);
    XCTAssertNotNil([self headerFromReplyData:receivedData key:@"Approov-Token"], @"the wrapped task was sent without a token");
}

#pragma mark - Failed requests

- (void)testAFailedTaskReportsItsErrorAndDoesNotInvalidateTheSession {
    [self initializeWithPins:nil];
    Session370Delegate *delegate = [[Session370Delegate alloc] init];
    delegate.completed = [self expectationWithDescription:@"failed task completed"];
    NSURLSession *session = [ApproovNSURLSession sessionWithConfiguration:[NSURLSessionConfiguration ephemeralSessionConfiguration]
                                                                 delegate:delegate delegateQueue:nil];
    [self nextTokenFetch:@"REJECTED"];
    [[session dataTaskWithURL:[self targetURL]] resume];
    [self waitForExpectations:@[delegate.completed] timeout:20];
    XCTAssertEqualObjects(delegate.completionError.domain, @"approov", @"the delegate did not get the real error: %@",
        delegate.completionError);

    // the session stays valid and its next request goes out
    delegate.completed = [self expectationWithDescription:@"next task completed"];
    [[session dataTaskWithURL:[self targetURL]] resume];
    [self waitForExpectations:@[delegate.completed] timeout:20];
    XCTAssertNil(delegate.completionError);
    XCTAssertFalse(delegate.invalidated, @"one failed request told the app its session became invalid");
    [session invalidateAndCancel];
}

- (void)testAFailedTaskWithACompletionHandlerIsCancelledAfterTheHandler {
    [self initializeWithPins:nil];
    NSURLSession *session = [ApproovNSURLSession sessionWithConfiguration:
        [NSURLSessionConfiguration ephemeralSessionConfiguration]];
    XCTestExpectation *done = [self expectationWithDescription:@"request"];
    __block NSUInteger calls = 0;
    __block NSError *received = nil;
    [self nextTokenFetch:@"REJECTED"];
    NSURLSessionDataTask *task = [session dataTaskWithURL:[self targetURL]
                                        completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        calls += 1;
        received = error;
        [done fulfill];
    }];
    [task resume];
    [self waitForExpectations:@[done] timeout:20];
    XCTestExpectation *settled = [self expectationWithDescription:@"cancellation delivered"];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [settled fulfill];
    });
    [self waitForExpectations:@[settled] timeout:5];
    XCTAssertEqualObjects(received.domain, @"approov", @"%@", received);
    XCTAssertEqual(calls, 1u, @"the completion handler was called more than once");
    XCTAssertNotEqual(task.state, NSURLSessionTaskStateSuspended, @"the failed task was left suspended");
    [session invalidateAndCancel];
}

#pragma mark - Initialize again

- (void)testATaskResumedWhileInitializeRunsAgainIsProtected {
    [self initializeWithPins:nil];
    NSURLSession *session = [ApproovNSURLSession sessionWithConfiguration:[NSURLSessionConfiguration ephemeralSessionConfiguration]];
    XCTestExpectation *done = [self expectationWithDescription:@"request"];
    __block NSString *token = nil;
    __block NSError *failure = nil;
    NSURLSessionDataTask *task = [session dataTaskWithURL:[self targetURL]
                                        completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        token = [self headerFromReplyData:data key:@"Approov-Token"];
        failure = error;
        [done fulfill];
    }];

    // the task is resumed from inside the second initialize, after it has reset the configuration
    Session370BridgeHook *hook = [[Session370BridgeHook alloc] initWithTarget:[ApproovService mutatorBridge]
                                                                  beforeReset:^{ [task resume]; }];
    [ApproovService setMutatorBridgeOverrideForTesting:(id<ApproovServiceMutatorBridgeProtocol>)hook];
    NSError *error = nil;
    [ApproovService initialize:Session370AccountConfig comment:nil error:&error];
    XCTAssertNil(error);
    [self waitForExpectations:@[done] timeout:20];
    [ApproovService clearMutatorBridgeOverrideForTesting];
    [session invalidateAndCancel];

    XCTAssertNil(failure);
    XCTAssertTrue(token.length > 0, @"the task resumed while initialize ran again was sent without a token");
}

- (void)testADelegateWithoutOptionalMethodsOutlivesItsSession {
    [self initializeWithPins:nil];
    Session370SilentDelegate *delegate = [[Session370SilentDelegate alloc] init];
    NSURLSession *session = [ApproovNSURLSession sessionWithConfiguration:[NSURLSessionConfiguration ephemeralSessionConfiguration]
                                                                 delegate:delegate delegateQueue:nil];
    [session invalidateAndCancel];

    // the session tells its delegate that it became invalid shortly after, which must not reach a delegate that
    // does not implement that callback
    XCTestExpectation *settled = [[XCTestExpectation alloc] initWithDescription:@"settled"];
    settled.inverted = YES;
    (void)[XCTWaiter waitForExpectations:@[settled] timeout:1];
}

#pragma mark - WebSockets

- (void)testTheAppsWebSocketDelegateHearsOpenAndClose {
    if (@available(iOS 13.0, macOS 10.15, *)) {
        [self initializeWithPins:nil];
        NSString *base = [self targetURL].absoluteString;
        NSURL *url = [NSURL URLWithString:[base stringByReplacingOccurrencesOfString:@"https://" withString:@"wss://"]];
        Session370WebSocketListener *listener = [[Session370WebSocketListener alloc] init];
        listener.opened = [self expectationWithDescription:@"opened"];
        NSURLSession *session = [ApproovNSURLSession sessionWithConfiguration:[NSURLSessionConfiguration ephemeralSessionConfiguration]
                                                                     delegate:listener delegateQueue:nil];
        [MiniSDKAttesterProxyController clearCallLog];
        NSURLSessionWebSocketTask *task = [session webSocketTaskWithURL:url];
        [task resume];
        [self waitForExpectations:@[listener.opened] timeout:20];

        // a WebSocket is pinned only: no token is fetched for its upgrade request
        for (NSString *call in [MiniSDKAttesterProxyController callLog]) {
            XCTAssertFalse([call hasPrefix:@"fetchApproovTokenAndWait:"], @"a token was fetched for a WebSocket: %@", call);
        }

        // a close the app started is reported once the server answers it, which the echo worker may not do,
        // so the close is only waited for briefly
        listener.closed = [[XCTestExpectation alloc] initWithDescription:@"closed"];
        [task cancelWithCloseCode:NSURLSessionWebSocketCloseCodeNormalClosure reason:nil];
        (void)[XCTWaiter waitForExpectations:@[listener.closed] timeout:5];
        [session invalidateAndCancel];
    } else {
        XCTSkip(@"WebSockets need iOS 13");
    }
}

@end
