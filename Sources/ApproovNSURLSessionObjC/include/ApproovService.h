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

#ifndef ApproovService_h
#define ApproovService_h

#import "ApproovSessionTaskObserver.h"
#import <Foundation/Foundation.h>

typedef NS_ENUM(NSInteger, ApproovMessageSigningMode) {
    ApproovMessageSigningModeDisabled = 0,
    ApproovMessageSigningModeInstall,
    ApproovMessageSigningModeAccount,
    ApproovMessageSigningModeInstallAndAccount,
};

typedef NS_ENUM(NSInteger, ApproovLogLevel) {
    ApproovLogLevelOff = 0,
    ApproovLogLevelError,
    ApproovLogLevelWarning,
    ApproovLogLevelInfo,
    ApproovLogLevelDebug,
};

#define ApproovLogError(fmt, ...) [ApproovService logWithLevel:ApproovLogLevelError format:(fmt), ##__VA_ARGS__]
#define ApproovLogWarning(fmt, ...) [ApproovService logWithLevel:ApproovLogLevelWarning format:(fmt), ##__VA_ARGS__]
#define ApproovLogInfo(fmt, ...) [ApproovService logWithLevel:ApproovLogLevelInfo format:(fmt), ##__VA_ARGS__]
#define ApproovLogDebug(fmt, ...) [ApproovService logWithLevel:ApproovLogLevelDebug format:(fmt), ##__VA_ARGS__]

@class ApproovTokenFetchResult;

// ApproovServiceMutatorBridgeProtocol is what the Swift ApproovServiceMutatorBridge gives this package. It is
// internal to the package: an app uses ApproovService.
@protocol ApproovServiceMutatorBridgeProtocol <NSObject>
- (void)setServiceMutatorObject:(id _Nullable)mutator;
- (id _Nonnull)serviceMutatorObject;
- (void)resetServiceMutator;
- (void)configureMessageSigningMode:(NSInteger)mode bodyDigestEnabled:(BOOL)bodyDigestEnabled bodyDigestRequired:(BOOL)bodyDigestRequired;
- (void)recordLastARC:(NSString * _Nullable)arc;
- (NSString * _Nonnull)getLastARC;
- (int64_t)serverAdjustedCurrentTimeMS;
- (id _Nonnull)currentDecisions;
- (NSURLRequest * _Nullable)protectRequest:(NSURLRequest * _Nonnull)request
                             sessionConfig:(NSURLSessionConfiguration * _Nullable)sessionConfig
                                     error:(NSError * _Nullable * _Nullable)error NS_SWIFT_NAME(protectRequest(_:sessionConfig:));
- (NSURLRequest * _Nullable)protectRequest:(NSURLRequest * _Nonnull)request
                             sessionConfig:(NSURLSessionConfiguration * _Nullable)sessionConfig
                                 decisions:(id _Nullable)decisions
                                     error:(NSError * _Nullable * _Nullable)error NS_SWIFT_NAME(protectRequest(_:sessionConfig:decisions:));
- (NSURLRequest * _Nullable)protectRedirect:(NSURLRequest * _Nonnull)request
                                     original:(NSURLRequest * _Nullable)original
                                sessionConfig:(NSURLSessionConfiguration * _Nullable)sessionConfig
                                    decisions:(id _Nullable)decisions
                                        error:(NSError * _Nullable * _Nullable)error NS_SWIFT_NAME(protectRedirect(_:original:sessionConfig:decisions:));
- (BOOL)shouldProcessPinningRequest:(NSURLRequest * _Nonnull)request;
- (NSURLRequest * _Nullable)redirectFollowUp:(NSURLRequest * _Nonnull)request
                                    previous:(NSURLRequest * _Nullable)previous
                                 restoreBody:(BOOL)restoreBody;
@end

NS_ASSUME_NONNULL_BEGIN

// ApproovService provides a mediation layer to the underlying Approov SDK
@interface ApproovService: NSObject
- (instancetype)init NS_UNAVAILABLE;

/**
 * Initializes the ApproovService with an account configuration.
 *
 * Initialization must succeed before any protected request: call this once at app startup,
 * before creating any ApproovNSURLSession or making any API call. Pass an empty string ("") for
 * bypass mode (the native SDK is not initialized and requests are unprotected). On failure the
 * @c error out-parameter is set and the service stays uninitialized — log it and decide whether to
 * block startup or continue unprotected; do not assume protection is active. On success, log
 * @c getDeviceID together with an app-generated session/correlation id so an install can be
 * correlated across your app logs, backend, and the Approov metrics.
 *
 * @param configString the account configuration string, or "" for bypass mode
 * @param error out-parameter set if initialization fails
 */
+ (void)initialize:(NSString *)configString error:(NSError * _Nullable * _Nullable)error;
+ (void)initialize:(NSString *)configString comment:(nullable NSString *)comment error:(NSError * _Nullable * _Nullable)error;
+ (BOOL)isInitialized;
+ (BOOL)isApproovEnabled;
+ (BOOL)isApproovServiceEnabled;
+ (BOOL)isApproovProtectionEnabled;
+ (void)setLoggingLevel:(ApproovLogLevel)level;
+ (ApproovLogLevel)getLoggingLevel;
+ (BOOL)shouldLogAtLevel:(ApproovLogLevel)level NS_SWIFT_NAME(shouldLog(at:));
+ (void)logWithLevel:(ApproovLogLevel)level format:(NSString *)format, ... NS_FORMAT_FUNCTION(2, 3) NS_SWIFT_UNAVAILABLE("");
+ (void)setDevKey:(NSString *)devKey;
+ (void)setBindingHeader:(NSString *)newHeader;
+ (NSString *)getBindingHeader;
+ (void)setTokenHeader:(NSString *)header prefix:(nullable NSString *)prefix;
+ (NSString *)getTokenHeader;
+ (NSString *)getTokenPrefix;
+ (void)setTraceIDHeader:(nullable NSString *)header;
+ (NSString *)getTraceIDHeader;
+ (void)setApproovTokenHeader:(NSString *)newHeader __attribute__((deprecated("Use setTokenHeader:prefix: instead")));
+ (NSString *)getApproovTokenHeader __attribute__((deprecated("Use getTokenHeader instead")));
+ (void)setApproovTokenPrefix:(nullable NSString *)newHeaderPrefix __attribute__((deprecated("Use setTokenHeader:prefix: instead")));
+ (NSString *)getApproovTokenPrefix __attribute__((deprecated("Use getTokenPrefix instead")));
+ (void)setApproovTraceIDHeader:(NSString *)newHeader __attribute__((deprecated("Use setTraceIDHeader: instead")));
+ (NSString *)getApproovTraceIDHeader __attribute__((deprecated("Use getTraceIDHeader instead")));
+ (void)setServiceMutator:(nullable id)mutator NS_REFINED_FOR_SWIFT;
+ (id)getServiceMutator NS_REFINED_FOR_SWIFT;
+ (void)addSubstitutionHeader:(NSString *)header requiredPrefix:(nullable NSString *)prefix;
+ (void)removeSubstitutionHeader:(NSString *)header;
+ (NSDictionary<NSString *, NSString *> *)getSubstitutionHeaders;
+ (void)addSubstitutionQueryParam:(NSString *)key;
+ (void)removeSubstitutionQueryParam:(NSString *)key;
+ (NSSet<NSString *> *)getSubstitutionQueryParams;
+ (void)addExclusionURLRegex:(NSString *)urlRegex;
+ (void)removeExclusionURLRegex:(NSString *)urlRegex;
+ (void)precheck:(NSError * _Nullable * _Nullable)error;
+ (NSString *)getDeviceID;
+ (void)setDataHashInToken:(NSString *)data;
+ (void)setMessageSigningMode:(ApproovMessageSigningMode)mode;
+ (ApproovMessageSigningMode)getMessageSigningMode;
+ (void)setMessageSigningBodyDigestEnabled:(BOOL)enabled;
+ (BOOL)getMessageSigningBodyDigestEnabled;
+ (void)setMessageSigningBodyDigestRequired:(BOOL)required;
+ (BOOL)getMessageSigningBodyDigestRequired;
+ (void)setUseApproovStatusIfNoToken:(BOOL)shouldUse;
+ (BOOL)getUseApproovStatusIfNoToken;
+ (int64_t)getServerAdjustedCurrentTimeMS:(NSError * _Nullable * _Nullable)error NS_REFINED_FOR_SWIFT;
+ (nullable NSString *)getMessageSignature:(NSString *)message __attribute__((deprecated("Use getAccountMessageSignature or getInstallMessageSignature instead")));
+ (nullable NSString *)getAccountMessageSignature:(NSString *)message;
+ (nullable NSString *)getInstallMessageSignature:(NSString *)message;
+ (nullable NSString *)fetchToken:(NSString *)url error:(NSError * _Nullable * _Nullable)error;
+ (nullable NSString *)fetchSecureString:(NSString *)key newDef:(nullable NSString *)newDef error:(NSError * _Nullable * _Nullable)error;
+ (nullable NSString *)fetchCustomJWT:(NSString *)payload error:(NSError * _Nullable * _Nullable)error;
+ (NSDictionary *)getPins:(NSString *)pinType;
+ (NSString *)getLastARC;
+ (BOOL)setInstallAttributes:(NSString *)attrs error:(NSError * _Nullable * _Nullable)error;
+ (void)setInstallAttrsInToken:(NSString *)attrs __attribute__((deprecated("Use setInstallAttributes:error: instead")));
+ (void)interceptSessionTask:(NSURLSessionTask *)task sessionConfig:(nullable NSURLSessionConfiguration *)sessionConfig
        completionHandler:(nullable CompletionHandlerType)completionHandler;
+ (nullable NSURLRequest *)updateRequestWithApproov:(NSURLRequest *)request
        sessionConfig:(nullable NSURLSessionConfiguration *)sessionConfig error:(NSError * _Nullable * _Nullable)error;
+ (nullable NSURLRequest *)updateRequestWithApproov:(NSURLRequest *)request
        sessionConfig:(nullable NSURLSessionConfiguration *)sessionConfig decisions:(nullable id)decisions
        error:(NSError * _Nullable * _Nullable)error;
+ (nullable NSURLRequest *)updateRedirectWithApproov:(NSURLRequest *)request original:(nullable NSURLRequest *)original
        sessionConfig:(nullable NSURLSessionConfiguration *)sessionConfig decisions:(nullable id)decisions
        error:(NSError * _Nullable * _Nullable)error;
+ (BOOL)sharedUseApproovStatusIfNoToken;
+ (NSMutableSet<NSString *> *)sharedExclusionURLRegexs;
+ (id<ApproovServiceMutatorBridgeProtocol> _Nullable)mutatorBridge;
#ifdef APPROOV_TESTING
+ (void)resetForTesting;
+ (void)setMutatorBridgeOverrideForTesting:(id<ApproovServiceMutatorBridgeProtocol> _Nullable)bridge;
+ (void)clearMutatorBridgeOverrideForTesting;
+ (NSUInteger)sessionTaskSwizzleCountForTesting;
+ (BOOL)isSessionTaskSwizzledForTesting;
+ (void)setLogSinkForTesting:(void (^ _Nullable)(ApproovLogLevel level, NSString *line))sink;
#endif
@end

NS_ASSUME_NONNULL_END

#endif
