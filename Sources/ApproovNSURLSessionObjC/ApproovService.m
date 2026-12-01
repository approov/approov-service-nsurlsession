// MIT License
//
// Copyright (c) 2016-present, Critical Blue Ltd.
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


#if __has_include(<Approov/Approov.h>)
#import <Approov/Approov.h>
#else
#import <Approov.h>
#endif
#import "ApproovService.h"
#import "ApproovSessionTaskObserver.h"
#import "ApproovPinningURLSessionDelegate.h"
#import "RSSwizzle.h"
#if __has_include(<approov_service_nsurlsession/approov_service_nsurlsession-Swift.h>)
#import <approov_service_nsurlsession/approov_service_nsurlsession-Swift.h>
#elif __has_include("approov_service_nsurlsession-Swift.h")
#import "approov_service_nsurlsession-Swift.h"
#endif
#import <stdarg.h>

static id<ApproovServiceMutatorBridgeProtocol> mutatorBridgeInstance = nil;
static dispatch_once_t mutatorBridgeOnceToken;

#ifdef APPROOV_TESTING
static BOOL mutatorBridgeOverrideActive = NO;
static id<ApproovServiceMutatorBridgeProtocol> mutatorBridgeOverride = nil;
#endif

// ApproovService provides a mediation layer to the underlying Approov SDK
@implementation ApproovService

+ (id<ApproovServiceMutatorBridgeProtocol> _Nullable)mutatorBridge {
#ifdef APPROOV_TESTING
    @synchronized(self) {
        if (mutatorBridgeOverrideActive) {
            return mutatorBridgeOverride;
        }
    }
#endif
    dispatch_once(&mutatorBridgeOnceToken, ^{
        Class bridgeClass = NSClassFromString(@"ApproovServiceMutatorBridge");
        if (bridgeClass) {
            #pragma clang diagnostic push
            #pragma clang diagnostic ignored "-Warc-performSelector-leaks"
            mutatorBridgeInstance = [bridgeClass performSelector:NSSelectorFromString(@"shared")];
            #pragma clang diagnostic pop
        }
    });
    return mutatorBridgeInstance;
}

// tag for logging
static const NSString *TAG = @"ApproovService";

// service layer logging level, defaulting to informational output for backward compatibility
static ApproovLogLevel loggingLevel = ApproovLogLevelInfo;

// header on which the Approov token is added
static NSString *approovTokenHeader = @"Approov-Token";

// Approov token custom prefix: any prefix to be added such as "Bearer "
static NSString *approovTokenPrefix = @"";

// optional Approov trace ID debug header
static NSString *approovTraceIDHeader = @"Approov-TraceID";

// bind header string
static NSString *bindingHeader = @"";

// map of headers that should have their values substituted for secure strings, mapped to their
// required prefixes
static NSMutableDictionary<NSString *, NSString *> *substitutionHeaders = nil;

// lock object used during initialization
static NSString *initializerLock = @"approov-service-nsurlsession";

// version telemetry reported to the Approov SDK via setUserProperty. The "dev" placeholder is
// stamped to the release version at tag time by the CI release job; main keeps "dev".
static NSString *const versionUserProperty = @"approov-service-nsurlsession/3.7.0";

// has the ApproovService been initialized already
static BOOL isInitialized = NO;

// is the Approov SDK active for request protection
static BOOL isApproovEnabled = NO;



// proceedOnNetworkFail has been removed; network failures are always fail-closed via the mutator

// if enabled and no Approov token is available, send the token fetch status in the token header
static BOOL useApproovStatusIfNoToken = NO;

// message signing is opt-in to preserve existing service layer behavior
static ApproovMessageSigningMode messageSigningMode = ApproovMessageSigningModeDisabled;

// when enabled, signed requests with replayable bodies include a Content-Digest header
static BOOL messageSigningBodyDigestEnabled = YES;

// when enabled, signed requests must include a Content-Digest header
static BOOL messageSigningBodyDigestRequired = NO;

// Set of URL regexs that should be excluded from any Approov protection, mapped to the compiled Pattern
static NSMutableSet<NSString *> *exclusionURLRegexs = nil;

// Set of query parameters that may be substituted, specified by the key name
static NSMutableSet<NSString *> *substitutionQueryParams = nil;

// session task observer for initating Approov protection when the task is initially resumed. It is created
// once, under initializerLock, before resume is swizzled, and never replaced or cleared, so the swizzled resume
// can read it without the lock and a task resumed while initialize runs again is still protected
static ApproovSessionTaskObserver *sessionTaskObserver;

// has NSURLSessionTask resume already been swizzled
static BOOL isSessionTaskSwizzled = NO;

#ifdef APPROOV_TESTING
// number of times NSURLSessionTask resume has actually been swizzled
static NSUInteger sessionTaskSwizzleCount = 0;

// receives every line written by the Objective-C part of the package, with its level, for tests
static void (^logSinkForTesting)(ApproovLogLevel, NSString *) = nil;
#endif

/**
 * Create an error resulting from using the Approov SDK.
 *
 * @param type is the type of error, should be "general" or "network"
 * @param message is the descriptive error message
 * @return the constructed error
 */
+ (NSError *)createErrorWithType:(NSString *)type message:(NSString *)message {
    NSMutableDictionary *userInfo = [[NSMutableDictionary alloc]init];
    [userInfo setValue:NSLocalizedString(message, nil) forKey:NSLocalizedDescriptionKey];
    [userInfo setValue:NSLocalizedString(message, nil) forKey:NSLocalizedFailureReasonErrorKey];
    [userInfo setValue:NSLocalizedString(message, nil) forKey:NSLocalizedRecoverySuggestionErrorKey];
    [userInfo setValue:NSLocalizedString(type, nil) forKey:@"type"];
    [userInfo setValue:NSLocalizedString(message, nil) forKey:@"message"];
    return [[NSError alloc] initWithDomain:@"approov" code:499 userInfo:userInfo];
}

/**
 * Create an error resulting from using the Approov SDK relating to a rejection.
 *
 * @param message is the descriptive error message
 * @param rejectionARC is the ARC for the failure
 * @param rejectionReasons is an optional list of reasons for the rejection
 * @return the constructed error
 */
+ (NSError *)createRejectionErrorWithMessage:(NSString *)message rejectionARC:(NSString *)rejectionARC
                   rejectionReasons:(NSString *)rejectionReasons {
    NSMutableDictionary *userInfo = [[NSMutableDictionary alloc]init];
    [userInfo setValue:NSLocalizedString(message, nil) forKey:NSLocalizedDescriptionKey];
    [userInfo setValue:NSLocalizedString(message, nil) forKey:NSLocalizedFailureReasonErrorKey];
    [userInfo setValue:NSLocalizedString(message, nil) forKey:NSLocalizedRecoverySuggestionErrorKey];
    [userInfo setValue:NSLocalizedString(@"rejection", nil) forKey:@"type"];
    [userInfo setValue:NSLocalizedString(message, nil) forKey:@"message"];
    [userInfo setValue:NSLocalizedString(rejectionARC, nil) forKey:@"rejectionARC"];
    [userInfo setValue:NSLocalizedString(rejectionReasons, nil) forKey:@"rejectionReasons"];
    return [[NSError alloc] initWithDomain:@"approov" code:499 userInfo:userInfo];
}

+ (void)setLoggingLevel:(ApproovLogLevel)level {
    @synchronized(initializerLock) {
        loggingLevel = level;
    }
    ApproovLogInfo(@"%@: setLoggingLevel %ld", TAG, (long)level);
}

+ (ApproovLogLevel)getLoggingLevel {
    @synchronized(initializerLock) {
        return loggingLevel;
    }
}

+ (BOOL)shouldLogAtLevel:(ApproovLogLevel)level {
    if ((level == ApproovLogLevelOff) || (level < ApproovLogLevelOff) || (level > ApproovLogLevelDebug)) {
        return NO;
    }
    @synchronized(initializerLock) {
        return loggingLevel >= level;
    }
}

+ (void)logWithLevel:(ApproovLogLevel)level format:(NSString *)format, ... {
    if (![ApproovService shouldLogAtLevel:level]) {
        return;
    }

    va_list args;
    va_start(args, format);
    NSString *message = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);
#ifdef APPROOV_TESTING
    void (^sink)(ApproovLogLevel, NSString *) = nil;
    @synchronized(initializerLock) {
        sink = logSinkForTesting;
    }
    if (sink != nil) {
        sink(level, message);
    }
#endif
    NSLog(@"%@", message);
}

/**
 * Swizzles the NSURLSessionTask resume method that is called when a task is to be transitioned
 * from its initial suspended state into the running state. This provides an opportunity to intercept (and
 * nullify) this inital call to initiate the Approov protection addition in a different thread so that the
 * calling thread is not blocked.
 */
+ (void)swizzleSessionTask {
    if (isSessionTaskSwizzled) {
        return;
    }
    RSSwizzleInstanceMethod(NSClassFromString(@"NSURLSessionTask"),
        @selector(resume),
        RSSWReturnType(void),
        RSSWArguments(),
        RSSWReplacement({
            if ((sessionTaskObserver == nil) ||
                [sessionTaskObserver shouldExecuteTaskResume:(NSURLSessionTask *)self])
                RSSWCallOriginal();
        }),
    0, NULL);
    isSessionTaskSwizzled = YES;
#ifdef APPROOV_TESTING
    sessionTaskSwizzleCount += 1;
#endif
}

/**
 * Initializes the ApproovService with the provided configuration string. The call is ignored if the
 * ApproovService has already been initialized with the same configuration string.
 *
 * @param configString is the string to be used for initialization
 * @param error is populated with an error if there was a problem during initialization, or nil if not required
 */
+ (void)initialize:(NSString * _Nonnull)configString error:(NSError **)error {
    [ApproovService initialize:configString comment:nil error:error];
}

+ (void)initialize:(NSString * _Nonnull)configString comment:(NSString *)comment error:(NSError **)error {
    @synchronized(initializerLock) {
        if (error != nil) {
            *error = nil;
        }

        // If we are already initialized with a valid config, ignore any subsequent
        // empty config initialization
        if (isInitialized && isApproovEnabled && (configString.length == 0)) {
            ApproovLogInfo(@"%@: ApproovService already initialized with a valid config; ignoring empty configuration", TAG);
            return;
        }

        // Initialize the platform SDK if not in bypass mode (empty config).
        // The SDK returns YES if initialization succeeded, NO if already initialized
        // with the same config even by another service layer instance. Any other
        // failure surfaces as localError.
        BOOL sdkInitialized = YES;
        if (configString.length > 0) {
            if ([ApproovService mutatorBridge] == nil) {
                ApproovLogError(@"%@: Approov initialization failed: ApproovServiceMutatorBridge class not found. Ensure the Swift target is linked and not dead-code stripped.", TAG);
                if (error != nil) {
                    *error = [ApproovService createErrorWithType:@"general"
                                  message:@"ApproovServiceMutatorBridge class not found. Ensure the Swift target is linked and not dead-code stripped."];
                }
                return;
            }
            NSError *localError = nil;
            sdkInitialized = [Approov initialize:configString updateConfig:@"auto"
                                         comment:comment error:&localError];
            if (localError != nil) {
                ApproovLogError(@"%@: Approov initialization failed: %@", TAG, localError.localizedDescription);
                if (error != nil) {
                    *error = [ApproovService createErrorWithType:@"general"
                                  message:localError.localizedDescription];
                }
                return;
            }
        }

        // SDK succeeded (or bypass) — now reset and commit new service-layer state.
        isInitialized = NO;
        isApproovEnabled = NO;

        approovTokenHeader = @"Approov-Token";
        approovTokenPrefix = @"";
        approovTraceIDHeader = @"Approov-TraceID";
        bindingHeader = @"";
        useApproovStatusIfNoToken = NO;
        messageSigningMode = ApproovMessageSigningModeDisabled;
        messageSigningBodyDigestEnabled = YES;
        messageSigningBodyDigestRequired = NO;
        substitutionHeaders = [[NSMutableDictionary alloc] init];
        exclusionURLRegexs = [[NSMutableSet alloc] init];
        substitutionQueryParams = [[NSMutableSet alloc] init];

        // Reset the service mutator, the last ARC and the message signing
        [[ApproovService mutatorBridge] resetServiceMutator];
        [[ApproovService mutatorBridge] configureMessageSigningMode:ApproovMessageSigningModeDisabled
                                                  bodyDigestEnabled:YES bodyDigestRequired:NO];

        if (configString.length > 0) {
            if (!sdkInitialized) {
                ApproovLogDebug(@"%@: Approov SDK already initialized", TAG);
            }
            [Approov setUserProperty:versionUserProperty];
            if (sessionTaskObserver == nil) {
                sessionTaskObserver = [[ApproovSessionTaskObserver alloc] init];
            }
            [ApproovService swizzleSessionTask];
        } else {
            ApproovLogInfo(@"%@: initialized without Approov SDK protection", TAG);
        }


        isApproovEnabled = (configString.length > 0);
        isInitialized = YES;
    }
}

+ (BOOL)isInitialized {
    @synchronized(initializerLock) {
        return isInitialized;
    }
}

+ (BOOL)isApproovEnabled {
    @synchronized(initializerLock) {
        return isInitialized && isApproovEnabled;
    }
}

/**
 * Indicates whether the package has been initialized and processes requests. This is true in bypass
 * mode too. It is the same as isInitialized.
 *
 * @return YES if the package has been initialized
 */
+ (BOOL)isApproovServiceEnabled {
    return [ApproovService isInitialized];
}

/**
 * Indicates whether Approov protection is enabled, NO in bypass mode or before initialization. It is
 * the same as isApproovEnabled.
 *
 * @return YES if Approov protection is enabled
 */
+ (BOOL)isApproovProtectionEnabled {
    return [ApproovService isApproovEnabled];
}

#ifdef APPROOV_TESTING
+ (void)resetForTesting {
    @synchronized(initializerLock) {
        isInitialized = NO;
        isApproovEnabled = NO;
        approovTokenHeader = @"Approov-Token";
        approovTokenPrefix = @"";
        approovTraceIDHeader = @"Approov-TraceID";
        bindingHeader = @"";
        useApproovStatusIfNoToken = NO;
        messageSigningMode = ApproovMessageSigningModeDisabled;
        messageSigningBodyDigestEnabled = YES;
        messageSigningBodyDigestRequired = NO;
        substitutionHeaders = [[NSMutableDictionary alloc] init];
        exclusionURLRegexs = [[NSMutableSet alloc] init];
        substitutionQueryParams = [[NSMutableSet alloc] init];
    }
    [[ApproovService mutatorBridge] resetServiceMutator];
    [[ApproovService mutatorBridge] configureMessageSigningMode:ApproovMessageSigningModeDisabled
                                              bodyDigestEnabled:YES bodyDigestRequired:NO];
    [ApproovPinningURLSessionDelegate resetForTesting];
}

+ (void)setLogSinkForTesting:(void (^)(ApproovLogLevel, NSString *))sink {
    @synchronized(initializerLock) {
        logSinkForTesting = [sink copy];
    }
}

+ (void)setMutatorBridgeOverrideForTesting:(id<ApproovServiceMutatorBridgeProtocol> _Nullable)bridge {
    @synchronized(self) {
        mutatorBridgeOverride = bridge;
        mutatorBridgeOverrideActive = YES;
    }
}

+ (void)clearMutatorBridgeOverrideForTesting {
    @synchronized(self) {
        mutatorBridgeOverride = nil;
        mutatorBridgeOverrideActive = NO;
    }
}

+ (NSUInteger)sessionTaskSwizzleCountForTesting {
    return sessionTaskSwizzleCount;
}

+ (BOOL)isSessionTaskSwizzledForTesting {
    return isSessionTaskSwizzled;
}
#endif

/**
 * Sets a development key indicating that the app is a development version and it should
 * pass attestation even if the app is not registered or it is running on an emulator. The
 * development key value can be rotated at any point in the account if a version of the app
 * containing the development key is accidentally released. This is primarily
 * used for situations where the app package must be modified or resigned in
 * some way as part of the testing process.
 *
 * @param devKey is the development key to be used
 */
+ (void)setDevKey:(NSString *)devKey {
    if (![ApproovService isApproovEnabled]) {
        return;
    }
    ApproovLogDebug(@"%@: setDevKey", TAG);
    [Approov setDevKey:devKey];
}

/**
 * Get the binding header.
 *
 * @return the binding header
 */
+ (NSString *)getBindingHeader {
    @synchronized(initializerLock) {
        return bindingHeader;
    }
}

/**
 * Set the binding header.
 *
 * @param header is the new binding header
 */
+ (void)setBindingHeader:(NSString *)header {
    @synchronized(initializerLock) {
        ApproovLogDebug(@"%@: setBindingHeader %@", TAG, header);
        bindingHeader = header;
    }
}

/**
 * Get the Approov token header.
 *
 * @return the Approov token header
 */
+ (NSString *)getApproovTokenHeader {
    @synchronized(initializerLock) {
        return approovTokenHeader;
    }
}

/**
 * Set the Approov token header.
 *
 * @param header is the new Approov token header
 */
+ (void)setApproovTokenHeader:(NSString *)header {
    @synchronized(initializerLock) {
        ApproovLogDebug(@"%@: setApproovTokenHeader %@", TAG, header);
        approovTokenHeader = header;
    }
}

/**
 * Get the Approov token prefix.
 *
 * @return the Approov token prefix
 */
+ (NSString *)getApproovTokenPrefix {
    @synchronized(initializerLock) {
        return approovTokenPrefix;
    }
}

/**
 * Set the Approov token prefix.
 *
 * @param prefix the Approov token prefix
 */
+ (void)setApproovTokenPrefix:(NSString *)prefix {
    @synchronized(initializerLock) {
        ApproovLogDebug(@"%@: setApproovTokenPrefix %@", TAG, prefix);
        approovTokenPrefix = prefix ?: @"";
    }
}

/**
 * Gets the header used for the Approov trace ID.
 *
 * @return Header name
 */
+ (NSString *)getApproovTraceIDHeader {
    @synchronized(initializerLock) {
        return approovTraceIDHeader;
    }
}

/**
 * Sets the header used for the Approov trace ID. Pass nil or an empty string to disable.
 *
 * @param header is the header to use
 */
+ (void)setApproovTraceIDHeader:(NSString *)header {
    @synchronized(initializerLock) {
        ApproovLogDebug(@"%@: setApproovTraceIDHeader %@", TAG, header);
        approovTraceIDHeader = header ?: @"";
    }
}

/**
 * Sets the header that the Approov token is added on, and any prefix to add before the token, such as
 * "Bearer ". The default is "Approov-Token" with no prefix.
 *
 * @param header is the header to place the Approov token on
 * @param prefix is any prefix String for the Approov token header, or nil for none
 */
+ (void)setTokenHeader:(NSString *)header prefix:(NSString *)prefix {
    @synchronized(initializerLock) {
        ApproovLogDebug(@"%@: setTokenHeader %@, prefix: %@", TAG, header, prefix);
        approovTokenHeader = header;
        approovTokenPrefix = prefix ?: @"";
    }
}

/**
 * Gets the header that the Approov token is added on.
 *
 * @return the token header
 */
+ (NSString *)getTokenHeader {
    @synchronized(initializerLock) {
        return approovTokenHeader;
    }
}

/**
 * Gets the prefix added before the Approov token.
 *
 * @return the token prefix, or an empty string if there is none
 */
+ (NSString *)getTokenPrefix {
    @synchronized(initializerLock) {
        return approovTokenPrefix;
    }
}

/**
 * Sets the header that the Approov trace ID is added on. The default is "Approov-TraceID". Nil or an
 * empty string stops the trace ID being added.
 *
 * @param header is the header for the trace ID, or nil for none
 */
+ (void)setTraceIDHeader:(NSString *)header {
    @synchronized(initializerLock) {
        ApproovLogDebug(@"%@: setTraceIDHeader %@", TAG, header);
        approovTraceIDHeader = header ?: @"";
    }
}

/**
 * Gets the header that the Approov trace ID is added on.
 *
 * @return the trace ID header, or an empty string if the trace ID is not added
 */
+ (NSString *)getTraceIDHeader {
    @synchronized(initializerLock) {
        return approovTraceIDHeader;
    }
}

/**
 * Sets the service mutator that makes the decisions of the package, such as
 * ApproovAlwaysProceedMutator.shared or a signer from ApproovDefaultMessageSigning. Nil reinstates
 * the default, ApproovCloseFailureMutator.shared. Initialization reinstates the default too.
 *
 * @param mutator is an ApproovServiceMutator, or nil for the default
 */
+ (void)setServiceMutator:(id)mutator {
    id<ApproovServiceMutatorBridgeProtocol> bridge = [ApproovService mutatorBridge];
    if (bridge == nil) {
        ApproovLogError(@"%@: setServiceMutator: ApproovServiceMutatorBridge class not found, mutator not changed", TAG);
        return;
    }
    [bridge setServiceMutatorObject:mutator];
}

/**
 * Gets the service mutator that makes the decisions of the package.
 *
 * @return the service mutator
 */
+ (id)getServiceMutator {
    return [[ApproovService mutatorBridge] serviceMutatorObject];
}

/**
 * Adds the name of a header which should be subject to secure strings substitution. This
 * means that if the header is present then the value will be used as a key to look up a
 * secure string value which will be substituted into the header value instead. This allows
 * easy migration to the use of secure strings. A required prefix may be specified to deal
 * with cases such as the use of "Bearer " prefixed before values in an authorization header.
 *
 * @param header is the header to be marked for substitution
 * @param requiredPrefix is any required prefix to the value being substituted or nil if not required
 */
+ (void)addSubstitutionHeader:(NSString *)header requiredPrefix:(NSString *)requiredPrefix {
    if ([ApproovService isInitialized]){
        @synchronized(substitutionHeaders){
            ApproovLogDebug(@"%@: addSubstitutionHeader %@, prefix: %@", TAG, header, requiredPrefix);
            if (requiredPrefix == nil) {
                    [substitutionHeaders setValue:@"" forKey:header];
            } else {
                    [substitutionHeaders setValue:requiredPrefix forKey:header];
            }
        }
    }
}

/**
 * Removes a header previously added using addSubstitutionHeader.
 *
 * @param header is the header to be removed for substitution
 */
+ (void)removeSubstitutionHeader:(NSString *)header {
    if ([ApproovService isInitialized]){
        @synchronized(substitutionHeaders){
            ApproovLogDebug(@"%@: removeSubstitutionHeader %@", TAG, header);
            [substitutionHeaders removeObjectForKey:header];
        }
    }
}

/**
 * Adds a key name for a query parameter that should be subject to secure strings substitution.
 * This means that if the query parameter is present in a URL then the value will be used as a
 * key to look up a secure string value which will be substituted as the query parameter value
 * instead. This allows easy migration to the use of secure strings.
 *
 * @param key is the query parameter key name to be added for substitution
 */
+ (void)addSubstitutionQueryParam:(NSString *)key {
    @synchronized (substitutionQueryParams) {
        if ([ApproovService isInitialized]) {
            [substitutionQueryParams addObject:key];
            ApproovLogDebug(@"%@: addSubstitutionQueryParam: %@", TAG, key);
        }
    }
}

/**
 * Removes a query parameter key name previously added using addSubstitutionQueryParam.
 *
 * @param key is the query parameter key name to be removed for substitution
 */
+ (void)removeSubstitutionQueryParam:(NSString *)key {
    @synchronized (substitutionQueryParams) {
        if ([ApproovService isInitialized]) {
            [substitutionQueryParams removeObject:key];
            ApproovLogDebug(@"%@: removeSubstitutionQueryParam: %@", TAG, key);
        }
    }
}

/**
 * Gets the headers that are subject to secure string substitution, mapped to their required prefixes.
 *
 * @return a copy of the substitution headers
 */
+ (NSDictionary<NSString *, NSString *> *)getSubstitutionHeaders {
    if (substitutionHeaders == nil) {
        return @{};
    }
    @synchronized(substitutionHeaders) {
        return [[NSDictionary alloc] initWithDictionary:substitutionHeaders copyItems:NO];
    }
}

/**
 * Gets the query parameters that are subject to secure string substitution.
 *
 * @return a copy of the substitution query parameters
 */
+ (NSSet<NSString *> *)getSubstitutionQueryParams {
    if (substitutionQueryParams == nil) {
        return [NSSet set];
    }
    @synchronized(substitutionQueryParams) {
        return [[NSSet alloc] initWithSet:substitutionQueryParams copyItems:NO];
    }
}

/**
 * Adds an exclusion URL regular expression. If a URL for a request matches this regular expression
 * then it will not be subject to any Approov protection. Note that this facility must be used with
 * EXTREME CAUTION due to the impact of dynamic pinning. Pinning may be applied to all domains added
 * using Approov, and updates to the pins are received when an Approov fetch is performed. If you
 * exclude some URLs on domains that are protected with Approov, then these will be protected with
 * Approov pins but without a path to update the pins until a URL is used that is not excluded. Thus
 * you are responsible for ensuring that there is always a possibility of calling a non-excluded
 * URL, or you should make an explicit call to fetchToken if there are persistent pinning failures.
 * Conversely, use of those option may allow a connection to be established before any dynamic pins
 * have been received via Approov, thus potentially opening the channel to a MitM.
 *
 * @param urlRegex is the regular expression that will be compared against URLs to exclude them
 */
+ (void)addExclusionURLRegex:(NSString *)urlRegex {
    NSError *regexError = nil;
    if ([NSRegularExpression regularExpressionWithPattern:urlRegex options:0 error:&regexError] == nil) {
        ApproovLogError(@"%@: addExclusionURLRegex: invalid pattern %@: %@", TAG, urlRegex, regexError.localizedDescription);
        return;
    }
    @synchronized (exclusionURLRegexs) {
        if ([ApproovService isInitialized]){
            [exclusionURLRegexs addObject:urlRegex];
            ApproovLogDebug(@"%@: addExclusionURLRegex: %@", TAG, urlRegex);
        }
    }
    
}

/**
 * Removes an exclusion URL regular expression previously added using addExclusionURLRegex.
 *
 * @param urlRegex is the regular expression that will be compared against URLs to exclude them
 */
+ (void)removeExclusionURLRegex:(NSString *)urlRegex {
    @synchronized (exclusionURLRegexs) {
        if ([ApproovService isInitialized]) {
            [exclusionURLRegexs removeObject:urlRegex];
            ApproovLogDebug(@"%@: removeExclusionURLRegex: %@", TAG, urlRegex);
        }
    }
}

/**
 * Performs a precheck to determine if the app will pass attestation. This requires secure
 * strings to be enabled for the account, although no strings need to be set up. This will
 * likely require network access so may take some time to complete. It may return an error
 * if the precheck fails or if there is some other problem.
 *
 * @param error is a pointer to a return NSError which might indicate an error during the precheck
 */
+ (void)precheck:(NSError **)error {
    if (![ApproovService isApproovEnabled]) {
        return;
    }
    ApproovTokenFetchResult *result = [Approov fetchSecureStringAndWait:@"precheck-dummy-key" :nil];
    [[ApproovService mutatorBridge] recordLastARC:result.ARC];
    if (result.status == ApproovTokenFetchStatusUnknownKey)
        ApproovLogInfo(@"%@: precheck: success", TAG);
    else
        ApproovLogInfo(@"%@: precheck: %@", TAG, [Approov stringFromApproovTokenFetchStatus:result.status]);
    if (result.status == ApproovTokenFetchStatusRejected){
        // if the request is rejected then we provide a special exception with additional information
        NSString *details = [NSString stringWithFormat:@"precheck rejection: %@ %@",
            result.ARC, result.rejectionReasons];
        if (error != nil)
            *error = [ApproovService createRejectionErrorWithMessage:details rejectionARC:result.ARC
                                                    rejectionReasons:result.rejectionReasons];
    } else if ((result.status == ApproovTokenFetchStatusNoNetwork) ||
               (result.status == ApproovTokenFetchStatusPoorNetwork) ||
               (result.status == ApproovTokenFetchStatusMITMDetected)) {
        // we are unable to get the secure string due to network conditions so the request can
        // be retried by the user later
        NSString *details = [NSString stringWithFormat:@"precheck network error: %@",
            [Approov stringFromApproovTokenFetchStatus:result.status]];
        if (error != nil)
            *error = [ApproovService createErrorWithType:@"network" message:details];
    } else if ((result.status != ApproovTokenFetchStatusSuccess) && (result.status != ApproovTokenFetchStatusUnknownKey)) {
        // we are unable to get the secure string due to a more permanent error
        NSString *details = [NSString stringWithFormat:@"precheck error: %@",
            [Approov stringFromApproovTokenFetchStatus:result.status]];
        if (error != nil)
            *error = [ApproovService createErrorWithType:@"general" message:details];
    }
}

/**
 * Gets the device ID used by Approov to identify the particular device that the SDK is running on. Note
 * that different Approov apps on the same device will return a different ID. Moreover, the ID may be
 * changed by an uninstall and reinstall of the app.
 *
 * @return String of the device ID or nil in case of an error
 */
+ (NSString *)getDeviceID {
    if (![ApproovService isApproovEnabled]) {
        return nil;
    }
    NSString* deviceID = [Approov getDeviceID];
    if (deviceID != nil)
        ApproovLogDebug(@"%@: getDeviceID %@", TAG, deviceID);
    else
        ApproovLogError(@"%@: getDeviceID error", TAG);
    return deviceID;
}

/**
 * Directly sets the data hash to be included in subsequently fetched Approov tokens. If the hash is
 * different from any previously set value then this will cause the next token fetch operation to
 * fetch a new token with the correct payload data hash. The hash appears in the
 * 'pay' claim of the Approov token as a base64 encoded string of the SHA256 hash of the
 * data. Note that the data is hashed locally and never sent to the Approov cloud service.
 *
 * @param data is the data to be hashed and set in the token
 */
+ (void)setDataHashInToken:(NSString *)data {
    if (![ApproovService isApproovEnabled]) {
        return;
    }
    ApproovLogDebug(@"%@: setDataHashInToken", TAG);
    [Approov setDataHashInToken:data];
}

/**
 * Performs an Approov token fetch for the given URL. This should be used in situations where it
 * is not possible to use the networking interception to add the token. This will
 * likely require network access so may take some time to complete. If the attestation fails
 * for any reason then an ApproovError is thrown. This will be ApproovNetworkException for
 * networking issues where a user initiated retry of the operation should be allowed. Note that
 * the returned token should NEVER be cached by your app, you should call this function when
 * it is needed.
 *
 * @param url is the URL giving the domain for the token fetch
 * @param error is a pointer to a return NSError which might indicate an error during fetch
 * @return String of the fetched token or nil if there was an error
 */
+ (NSString *)fetchToken:(NSString *)url error:(NSError **)error {
    if (![ApproovService isApproovEnabled]) {
        return nil;
    }
    ApproovTokenFetchResult *result = [Approov fetchApproovTokenAndWait:url];
    [[ApproovService mutatorBridge] recordLastARC:result.ARC];
    ApproovLogDebug(@"%@: fetchToken: %@", TAG, result.loggableToken);
    if ((result.status == ApproovTokenFetchStatusNoNetwork) ||
        (result.status == ApproovTokenFetchStatusPoorNetwork) ||
        (result.status == ApproovTokenFetchStatusMITMDetected)) {
        // fetch failed with a network related error
        NSMutableString *details = [[NSMutableString alloc] initWithString:@"fetchToken network error: "];
        [details appendString:[Approov stringFromApproovTokenFetchStatus:result.status]];
        if (error != nil)
            *error = [ApproovService createErrorWithType:@"network" message:details];
        return nil;
    } else if (result.status != ApproovTokenFetchStatusSuccess) {
        // fetch failed with a more permanent error
        NSMutableString *details = [[NSMutableString alloc] initWithString:@"fetchToken error: "];
        [details appendString:[Approov stringFromApproovTokenFetchStatus:result.status]];
        if (error != nil)
            *error = [ApproovService createErrorWithType:@"general" message:details];
        return nil;
    } else
        // token fetch was successful
        return result.token;
}

+ (NSString *)getMessageSignature:(NSString *)message {
    return [self getAccountMessageSignature:message];
}

/**
 * Gets the signature for the given message using the account-specific message signing key.
 *
 * @param message is the message whose content is to be signed
 * @return String of the base64 encoded message signature
 */
+ (NSString *)getAccountMessageSignature:(NSString *)message {
    if (![ApproovService isApproovEnabled]) {
        return nil;
    }
    ApproovLogDebug(@"%@: getAccountMessageSignature", TAG);
    return [Approov getMessageSignature:message];
}

/**
 * Gets the signature for the given message using the install-specific private key.
 *
 * @param message is the message whose content is to be signed
 * @return String of the base64 encoded message signature
 */
+ (NSString *)getInstallMessageSignature:(NSString *)message {
    if (![ApproovService isApproovEnabled]) {
        return nil;
    }
    ApproovLogDebug(@"%@: getInstallMessageSignature", TAG);
    return [Approov getInstallMessageSignature:message];
}

/**
 * Sets the message signing mode to be applied to protected requests.
 *
 * @param mode is the message signing mode to use
 */
+ (void)setMessageSigningMode:(ApproovMessageSigningMode)mode {
    @synchronized(initializerLock) {
        ApproovLogDebug(@"%@: setMessageSigningMode %ld", TAG, (long)mode);
        messageSigningMode = mode;
    }
    [ApproovService configureMessageSigning];
}

/**
 * Passes the message signing settings to the Swift bridge, which holds the signer for them.
 */
+ (void)configureMessageSigning {
    ApproovMessageSigningMode mode;
    BOOL bodyDigestEnabled;
    BOOL bodyDigestRequired;
    @synchronized(initializerLock) {
        mode = messageSigningMode;
        bodyDigestEnabled = messageSigningBodyDigestEnabled;
        bodyDigestRequired = messageSigningBodyDigestRequired;
    }
    [[ApproovService mutatorBridge] configureMessageSigningMode:mode bodyDigestEnabled:bodyDigestEnabled
                                             bodyDigestRequired:bodyDigestRequired];
}

/**
 * Gets the current message signing mode.
 *
 * @return the message signing mode
 */
+ (ApproovMessageSigningMode)getMessageSigningMode {
    @synchronized(initializerLock) {
        return messageSigningMode;
    }
}

/**
 * Sets whether signed requests with replayable bodies should include a Content-Digest header.
 *
 * @param enabled is YES if body digest generation should be attempted
 */
+ (void)setMessageSigningBodyDigestEnabled:(BOOL)enabled {
    @synchronized(initializerLock) {
        ApproovLogDebug(@"%@: setMessageSigningBodyDigestEnabled %@", TAG, enabled ? @"YES" : @"NO");
        messageSigningBodyDigestEnabled = enabled;
    }
    [ApproovService configureMessageSigning];
}

/**
 * Gets whether signed requests with replayable bodies include a Content-Digest header.
 *
 * @return YES if body digest generation is enabled
 */
+ (BOOL)getMessageSigningBodyDigestEnabled {
    @synchronized(initializerLock) {
        return messageSigningBodyDigestEnabled;
    }
}

/**
 * Sets whether signed requests with bodies should include a Content-Digest header.
 *
 * @param required is YES if body digest generation should be required
 */
+ (void)setMessageSigningBodyDigestRequired:(BOOL)required {
    @synchronized(initializerLock) {
        ApproovLogDebug(@"%@: setMessageSigningBodyDigestRequired %@", TAG, required ? @"YES" : @"NO");
        messageSigningBodyDigestRequired = required;
    }
    [ApproovService configureMessageSigning];
}

/**
 * Gets whether signed requests with bodies include a Content-Digest header.
 *
 * @return YES if body digest generation is required
 */
+ (BOOL)getMessageSigningBodyDigestRequired {
    @synchronized(initializerLock) {
        return messageSigningBodyDigestRequired;
    }
}

/**
 * Sets whether the Approov token header should be populated with the token fetch status
 * when no token is available and the request is allowed to proceed.
 *
 * @param shouldUse is YES if token fetch statuses should be sent in the token header
 */
+ (void)setUseApproovStatusIfNoToken:(BOOL)shouldUse {
    @synchronized(initializerLock) {
        ApproovLogDebug(@"%@: setUseApproovStatusIfNoToken %@", TAG, shouldUse ? @"YES" : @"NO");
        useApproovStatusIfNoToken = shouldUse;
    }
}

/**
 * Returns the current state of use Approov status if no token.
 *
 * @return YES if token fetch statuses should be sent in the token header
 */
+ (BOOL)sharedUseApproovStatusIfNoToken {
    @synchronized(initializerLock) {
        return useApproovStatusIfNoToken;
    }
}

/**
 * Gets whether the token header holds the token fetch status when no token is available.
 *
 * @return YES if token fetch statuses are sent in the token header
 */
+ (BOOL)getUseApproovStatusIfNoToken {
    return [ApproovService sharedUseApproovStatusIfNoToken];
}

/**
 * Gets the current time corrected to the Approov servers' clock, in milliseconds since the epoch.
 * Message signatures take their created and expires times from it. If the Approov SDK gives no time,
 * it is the device clock.
 *
 * @param error is set if Approov protection is not enabled
 * @return the current time in milliseconds, or 0 if there is an error
 */
+ (int64_t)getServerAdjustedCurrentTimeMS:(NSError **)error {
    id<ApproovServiceMutatorBridgeProtocol> bridge = [ApproovService mutatorBridge];
    if (![ApproovService isApproovEnabled] || (bridge == nil)) {
        ApproovLogError(@"%@: getServerAdjustedCurrentTimeMS: SDK not initialized", TAG);
        if (error != nil) {
            *error = [ApproovService createErrorWithType:@"general" message:@"getServerAdjustedCurrentTimeMS: SDK not initialized"];
        }
        return 0;
    }
    return [bridge serverAdjustedCurrentTimeMS];
}

/**
 * Returns a copy of the current exclusion URL regexs for Swift mutator support.
 *
 * @return a mutable set containing the exclusion URL regexs
 */
+ (NSMutableSet<NSString *> *)sharedExclusionURLRegexs {
    @synchronized(exclusionURLRegexs) {
        if (exclusionURLRegexs == nil) {
            return [[NSMutableSet alloc] init];
        }
        return [[NSMutableSet alloc] initWithSet:exclusionURLRegexs copyItems:NO];
    }
}

/**
 * Fetches a secure string with the given key. If newDef is not null then a
 * secure string for the particular app instance may be defined. In this case the
 * new value is returned as the secure string. Use of an empty string for newDef removes
 * the string entry. Note that this call may require network transaction and thus may block
 * for some time, so should not be called from the UI thread. If the attestation fails
 * for any reason then nil is returned. Note that the returned string should NEVER be cached
 * by your app, you should call this function when it is needed.
 *
 * @param key is the secure string key to be looked up
 * @param newDef is any new definition for the secure string, or nil for lookup only
 * @param error is a pointer to a NSError type containing optional error message
 * @return secure string (should not be cached by your app) or nil if it was not defined or an error ocurred
 */
+ (NSString *)fetchSecureString:(NSString *)key newDef:(NSString *)newDef error:(NSError **)error  {
    if (![ApproovService isApproovEnabled]) {
        return nil;
    }
    // determine the type of operation as the values themselves cannot be logged
    NSString* type = @"lookup";
    if (newDef != nil)
        type = @"definition";
    
    // fetch any secure string keyed by the value, catching any exceptions the SDK might throw
    ApproovTokenFetchResult *result = [Approov fetchSecureStringAndWait:key :newDef];
    [[ApproovService mutatorBridge] recordLastARC:result.ARC];
    ApproovLogInfo(@"%@: fetchSecureString %@: %@", TAG, type, [Approov stringFromApproovTokenFetchStatus:result.status]);
    if (result.status == ApproovTokenFetchStatusRejected) {
        // if the request is rejected then we provide a special exception with additional information
        NSString *details = [NSString stringWithFormat:@"fetchSecureString rejection: %@ %@",
            result.ARC, result.rejectionReasons];
        if (error != nil)
            *error = [ApproovService createRejectionErrorWithMessage:details rejectionARC:result.ARC
                                                    rejectionReasons:result.rejectionReasons];
        return nil;
    } else if ((result.status == ApproovTokenFetchStatusNoNetwork) ||
               (result.status == ApproovTokenFetchStatusPoorNetwork) ||
               (result.status == ApproovTokenFetchStatusMITMDetected)) {
        // we are unable to get the secure string due to network conditions so the request can
        // be retried by the user later
        NSString *details = [NSString stringWithFormat:@"fetchSecureString network error: %@",
            [Approov stringFromApproovTokenFetchStatus:result.status]];
        if (error != nil)
            *error = [ApproovService createErrorWithType:@"network" message:details];
        return nil;
    } else if ((result.status != ApproovTokenFetchStatusSuccess) && (result.status != ApproovTokenFetchStatusUnknownKey)) {
        // we are unable to get the secure string due to a more permanent error
        NSString *details = [NSString stringWithFormat:@"fetchSecureString error: %@",
            [Approov stringFromApproovTokenFetchStatus:result.status]];
        if (error != nil)
            *error = [ApproovService createErrorWithType:@"general" message:details];
        return nil;
    } else
        // secure string fetch was successful or it did not exist
        return result.secureString;
}

/**
 * Fetches a custom JWT with the given payload. Note that this call will require network
 * transaction and thus will block for some time, so should not be called from the UI thread.
 *
 * @param payload is the marshaled JSON object for the claims to be included
 * @param error is a pointer to a NSError type containing optional error message
 * @return custom JWT string or nil if an error occurred
 */
+ (NSString *)fetchCustomJWT:(NSString *)payload error:(NSError **)error {
    if (![ApproovService isApproovEnabled]) {
        return nil;
    }
    ApproovTokenFetchResult* result = [Approov fetchCustomJWTAndWait:payload];
    [[ApproovService mutatorBridge] recordLastARC:result.ARC];
    ApproovLogInfo(@"%@: fetchCustomJWT %@", TAG, [Approov stringFromApproovTokenFetchStatus:result.status]);
    if (result.status == ApproovTokenFetchStatusRejected) {
        // if the request is rejected then we provide a special exception with additional information
        NSString *details = [NSString stringWithFormat:@"fetchCustomJWT rejection: %@ %@",
            result.ARC, result.rejectionReasons];
        if (error != nil)
            *error = [ApproovService createRejectionErrorWithMessage:details rejectionARC:result.ARC
                                                    rejectionReasons:result.rejectionReasons];
        return nil;
    } else if ((result.status == ApproovTokenFetchStatusNoNetwork) ||
               (result.status == ApproovTokenFetchStatusPoorNetwork) ||
               (result.status == ApproovTokenFetchStatusMITMDetected)) {
        // we are unable to get the JWT due to network conditions so the request can
        // be retried by the user later
        NSString *details = [NSString stringWithFormat:@"fetchCustomJWT network error: %@",
            [Approov stringFromApproovTokenFetchStatus:result.status]];
        if (error != nil)
            *error = [ApproovService createErrorWithType:@"network" message:details];
        return nil;
    } else if (result.status != ApproovTokenFetchStatusSuccess) {
        NSString *details = [NSString stringWithFormat:@"fetchCustomJWT error: %@",
            [Approov stringFromApproovTokenFetchStatus:result.status]];
        if (error != nil)
            *error = [ApproovService createErrorWithType:@"general" message:details];
        return nil;
    } else
        // custom JWT was successfully fetched
        return result.token;
}


/**
 * Convenient function that just forwards the call to the Approov SDK. Requests a pin type and returns
 * a dictionary of host to pins.
 *
 * @param pinType is the type of pins to be obtained
 * @return dictionary of the pins for different host domains
 */
+ (NSDictionary *)getPins:(NSString*)pinType {
    if (![ApproovService isApproovEnabled]) {
        return @{};
    }
    NSDictionary* returnDictionary = [Approov getPins:pinType];
    return returnDictionary;
}

/**
 * Gets the Attestation Response Code (ARC) from the most recent token, secure string or custom JWT
 * fetch made by this package, either for a request or by a direct method. It makes no fetch of its
 * own, so it can be read after a rejected request. An empty string is returned if no fetch has been
 * made since initialization, if the last fetch carried no ARC, or if ARC is not enabled for the account.
 *
 * @return the ARC of the most recent fetch, or an empty string
 */
+ (NSString *)getLastARC {
    if (![ApproovService isApproovEnabled]) {
        return @"";
    }
    NSString *arc = [[ApproovService mutatorBridge] getLastARC];
    return arc ?: @"";
}

/**
 * Sets an install attributes token to be sent to the server and associated with this particular
 * app installation for future Approov token fetches. The token must be signed, within its
 * expiry time and bound to the correct device ID for it to be accepted by the server.
 * Calling this method ensures that the next call to fetch an Approov
 * token will not use a cached version, so that this information can be transmitted to the server.
 *
 * @param attrs is the signed JWT holding the new install attributes
 */
+ (BOOL)setInstallAttributes:(NSString *)attrs error:(NSError **)error {
    if (![ApproovService isApproovEnabled]) {
        ApproovLogError(@"%@: setInstallAttributes: SDK not initialized", TAG);
        if (error != nil) {
            *error = [ApproovService createErrorWithType:@"general" message:@"setInstallAttributes: SDK not initialized"];
        }
        return NO;
    }
    ApproovLogDebug(@"%@: setInstallAttributes", TAG);
    [Approov setInstallAttrsInToken:attrs];
    return YES;
}

+ (void)setInstallAttrsInToken:(NSString *)attrs {
    if (![ApproovService isApproovEnabled]) {
        return;
    }
    ApproovLogDebug(@"%@: setInstallAttrsInToken", TAG);
    [Approov setInstallAttrsInToken:attrs];
}

/**
 * Indicates that the given task, associated with the given configuration, should be intercepted. This means that the initial resume of the task is ignored but instead
 * used to initiate the process of obtaining Approov protection in a background thread. When this completes the request can be updated and the task actually
 * resumed. This avoids blocking execution on the thread that makes the resume call.
 *
 * @param task is the task that should be intercepted
 * @param sessionConfig is the session configuration ot be used from which session wide headers can be obtained
 * @param completionHandler is an completion handler to be called on any cancellation, or nil if not required
 */
+ (void)interceptSessionTask:(NSURLSessionTask *)task sessionConfig:(NSURLSessionConfiguration *)sessionConfig
        completionHandler:(CompletionHandlerType)completionHandler {
    // isApproovEnabled waits for an initialize in progress, and the observer exists once it is YES
    if ([ApproovService isApproovEnabled]) {
        [sessionTaskObserver addWithTask:task sessionConfig:sessionConfig completionHandler:completionHandler];
    }
}

/**
 * Adds Approov to the given request. This involves fetching an Approov token for the domain being accessed and
 * adding an Approov token to the outgoing header. This may also update the token if token binding is being used.
 * Header or query parameter values may also be substituted if this feature is enabled. The updated request is
 * returned.
 *
 * @param request is the request being updated
 * @param sessionConfig is provided to allow reading of headers defined on the session
 * @param error is the error that is set if there is a problem
 * @return the updated request, or the original request if there was an error
 */
+ (NSURLRequest *)updateRequestWithApproov:(NSURLRequest *)request
            sessionConfig:(NSURLSessionConfiguration *)sessionConfig error:(NSError **)error {
    return [ApproovService updateRequestWithApproov:request sessionConfig:sessionConfig decisions:nil error:error];
}

/**
 * Adds Approov to the request of a task, as updateRequestWithApproov does, with the decisions the task keeps.
 *
 * @param request is the request being updated
 * @param sessionConfig is provided to allow reading of headers defined on the session
 * @param decisions is the currentDecisions of the bridge that the task keeps, or nil for the current decisions
 * @param error is the error that is set if there is a problem
 * @return the updated request, or the original request if there was an error
 */
+ (NSURLRequest *)updateRequestWithApproov:(NSURLRequest *)request
            sessionConfig:(NSURLSessionConfiguration *)sessionConfig decisions:(id)decisions error:(NSError **)error {
    return [ApproovService updateRequest:request error:error
        protect:^NSURLRequest *(id<ApproovServiceMutatorBridgeProtocol> bridge, NSError **protectError) {
            return [bridge protectRequest:request sessionConfig:sessionConfig decisions:decisions error:protectError];
        }];
}

/**
 * Adds Approov to the follow-up of a redirect, as updateRequestWithApproov does for a request. The query
 * parameters of the follow-up are not substituted, unless its URL is the URL of the app's own request.
 *
 * @param request is the follow-up request, without what the package added to the attempt that was redirected
 * @param original is the request the task started with
 * @param sessionConfig is provided to allow reading of headers defined on the session
 * @param decisions is the currentDecisions of the bridge that the task keeps, or nil for the current decisions
 * @param error is the error that is set if there is a problem
 * @return the updated request, or the original request if there was an error
 */
+ (NSURLRequest *)updateRedirectWithApproov:(NSURLRequest *)request original:(NSURLRequest *)original
            sessionConfig:(NSURLSessionConfiguration *)sessionConfig decisions:(id)decisions error:(NSError **)error {
    return [ApproovService updateRequest:request error:error
        protect:^NSURLRequest *(id<ApproovServiceMutatorBridgeProtocol> bridge, NSError **protectError) {
            return [bridge protectRedirect:request original:original sessionConfig:sessionConfig decisions:decisions
                                     error:protectError];
        }];
}

/**
 * Adds Approov to a request with the given protection step of the Swift bridge, unless the request goes
 * to localhost or Approov is not enabled.
 *
 * @param request is the request being updated
 * @param error is the error that is set if there is a problem
 * @param protect calls the Swift bridge to protect the request
 * @return the updated request, or the original request if there was an error
 */
+ (NSURLRequest *)updateRequest:(NSURLRequest *)request error:(NSError **)error
        protect:(NSURLRequest * (^)(id<ApproovServiceMutatorBridgeProtocol> bridge, NSError **protectError))protect {
    // get the URL host domain
    NSString *host = request.URL.host;
    if (host == nil) {
        ApproovLogInfo(@"%@: request domain was missing or invalid", TAG);
        return request;
    }

    // we always allow requests to "localhost" without Approov protection as can be used for obtaining resources
    // during development
    if ([host isEqualToString:@"localhost"]) {
        ApproovLogDebug(@"%@: localhost forwarded", TAG);
        return request;
    }

    // if the Approov SDK is not active then we just return immediately without making any changes
    if (![ApproovService isApproovEnabled]) {
        ApproovLogDebug(@"%@: Approov unavailable, forwarding: %@", TAG, host);
        return request;
    }

    // the Swift bridge makes the decisions with the service mutator and adds the protection
    id<ApproovServiceMutatorBridgeProtocol> bridge = [ApproovService mutatorBridge];
    if (bridge == nil) {
        ApproovLogError(@"%@: ApproovServiceMutatorBridge class not found, request not sent: %@", TAG, host);
        if (error != nil) {
            *error = [ApproovService createErrorWithType:@"general"
                         message:@"ApproovServiceMutatorBridge class not found while processing the request."];
        }
        return request;
    }
    NSError *updateError = nil;
    NSURLRequest *updatedRequest = protect(bridge, &updateError);
    if (updatedRequest == nil) {
        ApproovLogError(@"%@: request to %@ not sent: %@", TAG, host, updateError.localizedDescription);
        if (error != nil) {
            *error = updateError;
        }
        return request;
    }
    return updatedRequest;
}

@end
