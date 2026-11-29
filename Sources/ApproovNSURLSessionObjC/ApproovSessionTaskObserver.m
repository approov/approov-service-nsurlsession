/*
 * MIT License
 *
 * Copyright (c) 2016-present, CriticalBlue Ltd.
 *
 * Permission is hereby granted, free of charge, to any person obtaining a copy of this software and
 * associated documentation files (the "Software"), to deal in the Software without restriction,
 * including without limitation the rights to use, copy, modify, merge, publish, distribute,
 * sublicense, and/or sell copies of the Software, and to permit persons to whom the Software is
 * furnished to do so, subject to the following conditions:
 *
 * The above copyright notice and this permission notice shall be included in all copies or
 * substantial portions of the Software.
 *
 * THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT
 * NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND
 * NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM,
 * DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT
 * OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.
 */

#import "ApproovSessionTaskObserver.h"
#import "ApproovService.h"
#import "ApproovPinningURLSessionDelegate.h"
#import <objc/runtime.h>

// the error constructor of ApproovService, so that a task fails with the same kind of error as a request
@interface ApproovService (ApproovSessionTaskObserverErrors)
+ (NSError *)createErrorWithType:(NSString *)type message:(NSString *)message;
@end

// ApproovTaskCompletionGate holds a completion handler until it is called for the first time
@interface ApproovTaskCompletionGate: NSObject
@property (nonatomic, copy, nullable) CompletionHandlerType completionHandler;
@end

@implementation ApproovTaskCompletionGate
@end

// ApproovTaskRegistration holds everything needed to process one task. It is held by the task itself as an
// associated object, so its lifetime is exactly the task's: it cannot outlive the task, and a later task
// allocated at the same address cannot inherit it.
@interface ApproovTaskRegistration: NSObject
@property (nonatomic, strong, nullable) NSURLSessionConfiguration *sessionConfig;
@property (nonatomic, copy, nullable) CompletionHandlerType completionHandler;
// when YES the task is watched only to reject a task delegate that would decide server trust: no Approov token
// is fetched and the request is not changed. Used for WebSockets, whose wss URL the token fetch cannot process.
@property (nonatomic) BOOL guardOnly;
@end

@implementation ApproovTaskRegistration
@end

@implementation ApproovSessionTaskObserver

// tag for logging
static const NSString *TAG = @"ApproovService";

// keys for the associated objects holding the registration of a task and the error the task was failed with
static char registrationKey;
static char failureKey;
// the key of the decisions of the service mutator and message signing mode that a task started with
static char decisionsKey;
// the completion gate of a task, kept on the gated handler and then on the task so that a redirect the
// package refuses can report its error to the completion handler
static char gateKey;

// lock that makes taking the registration off a task atomic, so that a task is processed exactly once
static NSObject *registrationLock = nil;

// dispatch queue used for updating the actual requests with Approov protection - this needs
// to be done asynchronously since we cannot perform this network blocking action in the same thread
// as the caller that calls task resume
static dispatch_queue_t updateRequestQueue;

/**
 * Sets up the state shared by all observers.
 */
+ (void)initialize {
    if (self == [ApproovSessionTaskObserver class]) {
        registrationLock = [[NSObject alloc] init];
        dispatch_queue_attr_t queueAttrs =
                    dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_CONCURRENT, QOS_CLASS_USER_INITIATED, -1);
        updateRequestQueue = dispatch_queue_create("Approov Update Request", queueAttrs);
    }
}

/**
 * Initializes a new ApproovSessionTaskObserver.
 */
-(instancetype)init {
    if ([super init]) {
        return self;
    }
    return nil;
}

/**
 * see ApproovSessionTaskObserver.h
 */
+ (CompletionHandlerType)gatedCompletionHandler:(CompletionHandlerType)completionHandler {
    if (completionHandler == nil) {
        return nil;
    }
    ApproovTaskCompletionGate *gate = [[ApproovTaskCompletionGate alloc] init];
    gate.completionHandler = completionHandler;
    CompletionHandlerType gatedHandler = [^(NSData *data, NSURLResponse *response, NSError *error) {
        CompletionHandlerType pendingHandler = nil;
        @synchronized(gate) {
            pendingHandler = gate.completionHandler;
            gate.completionHandler = nil;
        }
        if (pendingHandler != nil) {
            pendingHandler(data, response, [ApproovPinningURLSessionDelegate pinningErrorReplacing:error]);
        }
    } copy];
    objc_setAssociatedObject(gatedHandler, &gateKey, gate, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return gatedHandler;
}

/**
 * Determines if an object is a genuine session task, an object whose runtime class descends from
 * NSURLSessionTask. The class is read with the runtime, not with isKindOfClass:, because a proxy forwards
 * isKindOfClass: and claims to be a session task.
 *
 * @param object is the object to check
 * @return YES if the object is a genuine session task, NO otherwise
 */
+ (BOOL)isGenuineTask:(id)object {
    Class taskClass = NSClassFromString(@"NSURLSessionTask");
    if ((object == nil) || (taskClass == nil)) {
        return NO;
    }
    for (Class current = object_getClass(object); current != nil; current = class_getSuperclass(current)) {
        if (current == taskClass) {
            return YES;
        }
    }
    return NO;
}

/**
 * see ApproovSessionTaskObserver.h
 */
+ (NSURLSessionTask *)observableTask:(NSURLSessionTask *)sessionTask {
    if ([ApproovSessionTaskObserver isGenuineTask:sessionTask]) {
        return sessionTask;
    }
    Class wrapperClass = object_getClass(sessionTask);
    if (wrapperClass == nil) {
        return nil;
    }
    for (NSString *accessor in @[@"wrappedTask", @"wrappedObject"]) {
        // the accessor is read from the class, as a proxy forwards respondsToSelector: and methodForSelector:
        SEL selector = NSSelectorFromString(accessor);
        if (!class_respondsToSelector(wrapperClass, selector)) {
            continue;
        }
        id (*accessorFunc)(id, SEL) = (id (*)(id, SEL))class_getMethodImplementation(wrapperClass, selector);
        id wrapped = accessorFunc(sessionTask, selector);
        if ([ApproovSessionTaskObserver isGenuineTask:wrapped]) {
            return (NSURLSessionTask *)wrapped;
        }
    }
    return nil;
}

/**
 * see ApproovSessionTaskObserver.h
 */
+ (NSError *)takeFailureForTask:(NSURLSessionTask *)sessionTask {
    if (sessionTask == nil) {
        return nil;
    }
    @synchronized(registrationLock) {
        NSError *failure = objc_getAssociatedObject(sessionTask, &failureKey);
        if (failure != nil) {
            objc_setAssociatedObject(sessionTask, &failureKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        return failure;
    }
}

/**
 * Fails a task that the Approov protection step stops. The error is kept for the delegate's
 * didCompleteWithError, and any completion handler gets it now, ahead of the cancellation that ends
 * the task. Only this task is affected: the session stays valid and its other tasks continue.
 *
 * @param sessionTask is the task to fail
 * @param completionHandler is the completion handler of the task, or nil if there is none
 * @param error is the error the task fails with
 */
+ (void)failTask:(NSURLSessionTask *)sessionTask completionHandler:(CompletionHandlerType)completionHandler
        error:(NSError *)error {
    @synchronized(registrationLock) {
        objc_setAssociatedObject(sessionTask, &failureKey, error, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (completionHandler != nil) {
        completionHandler(nil, nil, error);
    }
    [sessionTask cancel];
}

/**
 * see ApproovSessionTaskObserver.h
 */
+ (id)decisionsForTask:(NSURLSessionTask *)sessionTask {
    if (sessionTask == nil) {
        return nil;
    }
    @synchronized(registrationLock) {
        return objc_getAssociatedObject(sessionTask, &decisionsKey);
    }
}

/**
 * see ApproovSessionTaskObserver.h
 */
+ (void)failRunningTask:(NSURLSessionTask *)sessionTask error:(NSError *)error {
    CompletionHandlerType pendingHandler = nil;
    @synchronized(registrationLock) {
        objc_setAssociatedObject(sessionTask, &failureKey, error, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        ApproovTaskCompletionGate *gate = objc_getAssociatedObject(sessionTask, &gateKey);
        if (gate != nil) {
            @synchronized(gate) {
                pendingHandler = gate.completionHandler;
                gate.completionHandler = nil;
            }
        }
    }
    if (pendingHandler != nil) {
        pendingHandler(nil, nil, error);
    }
}

/**
 * Determines if a task carries a task delegate that would be offered the server trust challenge, or a redirect,
 * ahead of the session delegate. Only the session-level challenge selector is checked: connection-level challenges,
 * server trust among them, are given to that selector and never to the task-level one, so a task delegate that
 * implements only the task-level callback cannot override pinning and keeps working for its own challenges. This only
 * applies while Approov is enabled, as otherwise there is no pin check to override.
 *
 * @param sessionTask is the task
 * @return YES if the task delegate could override pinning, NO otherwise
 */
+ (BOOL)taskDelegateCouldOverridePinning:(NSURLSessionTask *)sessionTask {
    if (@available(iOS 15.0, macOS 12.0, watchOS 8.0, *)) {
        if (![ApproovService isApproovEnabled]) {
            return NO;
        }
        id<NSURLSessionTaskDelegate> delegate = sessionTask.delegate;
        if (delegate == nil) {
            return NO;
        }
        return [delegate respondsToSelector:@selector(URLSession:didReceiveChallenge:completionHandler:)] ||
            [delegate respondsToSelector:@selector(URLSession:task:willPerformHTTPRedirection:newRequest:completionHandler:)];
    }
    return NO;
}

/**
 * Obtains an ID for the task that can be used consistently in logging. These uses a combination of both the task identifier and the address of the object, as there
 * appears to be a chance that different tasks can be assigned the same identifier, see:
 *   https://stackoverflow.com/questions/22054823/non-unique-nsurlsessiondatatask-taskidentifiers
 * We rely on the fact that ARC does not relocate objects so the address should be constant once allocated.
 *
 * @param sessionTask is the task whose ID is to be obtained
 * @return the identifier for the task
 */
- (NSString *)sessionTaskID:(NSURLSessionTask *)sessionTask {
    return [NSString stringWithFormat:@"#%lu:%08lx",
            (unsigned long)sessionTask.taskIdentifier, (unsigned long)sessionTask];
}

/**
 * Adds completion handler information about a new session task. This allows the completion handler to be called if the task must be cancelled
 * after the Approov protection step before the main task is resumed. An object that wraps a session task through a proxy does not receive the
 * resume of the task it wraps, so the wrapped task is registered instead. A wrapped task that cannot be unwrapped is cancelled with an error
 * rather than being sent without Approov protection.
 *
 * @param sessionTask is the session task being added
 * @param sessionConfig is the session configuration being used
 * @param completionHandler is the completion handler to be called if the task is cancelled, or nil if not required
 */
- (void)addWithTask:(NSURLSessionTask *)sessionTask sessionConfig:(NSURLSessionConfiguration *)sessionConfig
    completionHandler:(CompletionHandlerType)completionHandler {
    NSURLSessionTask *observedTask = [ApproovSessionTaskObserver observableTask:sessionTask];
    if (observedTask == nil) {
        NSString *message = [NSString stringWithFormat:@"cannot protect a request through %@: it does not expose the "
            "NSURLSessionTask it wraps, so the task is cancelled", NSStringFromClass(object_getClass(sessionTask))];
        ApproovLogError(@"%@: %@", TAG, message);
        if (completionHandler != nil) {
            completionHandler(nil, nil, [ApproovService createErrorWithType:@"general" message:message]);
        }
        [sessionTask cancel];
        return;
    }
    if (observedTask != sessionTask) {
        ApproovLogInfo(@"%@: observing %@ through the task it wraps, %@", TAG,
            NSStringFromClass(object_getClass(sessionTask)), NSStringFromClass(object_getClass(observedTask)));
    }
    if (completionHandler != nil) {
        ApproovTaskCompletionGate *gate = objc_getAssociatedObject(completionHandler, &gateKey);
        if (gate != nil) {
            objc_setAssociatedObject(observedTask, &gateKey, gate, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
    }
    ApproovTaskRegistration *registration = [[ApproovTaskRegistration alloc] init];
    registration.sessionConfig = sessionConfig;
    registration.completionHandler = completionHandler;
    Class webSocketTaskClass = NSClassFromString(@"NSURLSessionWebSocketTask");
    registration.guardOnly = (webSocketTaskClass != nil) && [observedTask isKindOfClass:webSocketTaskClass];
    @synchronized(registrationLock) {
        objc_setAssociatedObject(observedTask, &registrationKey, registration, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
}

/**
 * Takes the registration off a task, atomically, so that the task is processed exactly once.
 *
 * @param sessionTask is the task
 * @return the registration, or nil if the task has none
 */
- (ApproovTaskRegistration *)takeRegistrationForTask:(NSURLSessionTask *)sessionTask {
    @synchronized(registrationLock) {
        ApproovTaskRegistration *registration = objc_getAssociatedObject(sessionTask, &registrationKey);
        if (registration != nil) {
            objc_setAssociatedObject(sessionTask, &registrationKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        return registration;
    }
}

/**
  * Should be called if a resume is being attempted on the session task and determines if it should be executed or not. The first time an Approov
  * protected task resume call is made the actual resume not executed, but is used as an indicator that the Approov protection should be added. The
  * task can then be resumed with an Approov protected request in place. The resume will then be executed.
  *
  * @param sessionTask is the session task being resumed
  * @return YES if the task resume should be called, or NO otherwise
  */
- (BOOL)shouldExecuteTaskResume:(NSURLSessionTask *)sessionTask {
    // take the task state, since we only require it for the initial resume
    NSString *taskID = [self sessionTaskID:sessionTask];
    ApproovTaskRegistration *registration = [self takeRegistrationForTask:sessionTask];

    // if we don't know about the task then we just pass on the resume
    if (registration == nil) {
        return YES;
    }
    NSURLSessionConfiguration *sessionConfig = registration.sessionConfig;
    CompletionHandlerType completionHandler = registration.completionHandler;

    // A task delegate that implements the session-level challenge callback is offered the server trust challenge
    // ahead of the session delegate, so it would decide pinning for this task and the pinning delegate would never
    // run, and a task delegate that decides redirects would see, and could send on, what Approov added to the
    // request. The task delegate cannot be replaced once the task is resumed, so the task fails before it connects.
    if ([ApproovSessionTaskObserver taskDelegateCouldOverridePinning:sessionTask]) {
        NSString *message = [NSString stringWithFormat:@"session task %@ rejected: its task delegate implements "
            "URLSession:didReceiveChallenge:completionHandler: or the redirect callback, and would decide server trust "
            "or redirects instead of Approov. Pass the delegate to the ApproovNSURLSession initializer instead.", taskID];
        ApproovLogError(@"%@: %@", TAG, message);
        NSError *error = [ApproovService createErrorWithType:@"general" message:message];
        dispatch_async(updateRequestQueue, ^{
            [ApproovSessionTaskObserver failTask:sessionTask completionHandler:completionHandler error:error];
        });
        return NO;
    }

    // a guard-only task is watched for the check above and nothing else, so its resume is passed on
    if (registration.guardOnly) {
        ApproovLogDebug(@"%@: session task %@ is pinned only, with no Approov token", TAG, taskID);
        return YES;
    }

    // the service mutator and message signing mode in force now decide this task and each of its redirects
    id decisions = [[ApproovService mutatorBridge] currentDecisions];
    @synchronized(registrationLock) {
        objc_setAssociatedObject(sessionTask, &decisionsKey, decisions, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }

    // we have a session task that requires Approov protection but adding Approov protection may require network
    // access and we cannot execute it in the context of the caller of this function because that is the main
    // Javascript thread which we cannot block, so we perform this on an asynchronous background thread
    dispatch_async(updateRequestQueue, ^{
        // update the request with Approov
        NSError *error = nil;
        NSURLRequest *currentRequest = sessionTask.currentRequest;
        NSURLRequest *newRequest = nil;
        if (currentRequest == nil) {
            error = [ApproovService createErrorWithType:@"general" message:@"the session task has no request to protect"];
        } else {
            newRequest = [ApproovService updateRequestWithApproov:currentRequest sessionConfig:sessionConfig
                                                        decisions:decisions error:&error];
        }
        if ([sessionTask state] != NSURLSessionTaskStateSuspended) {
            ApproovLogWarning(@"%@: session task %@ in unexpected state after request update", TAG, taskID);
            return;
        }

        // handle the result from the request update
        if (error != nil) {
            // the request fails alone: the session stays valid, and the task reports the error rather than
            // the cancellation that stops it
            ApproovLogError(@"%@: session task %@ cancelled due to error", TAG, taskID);
            [ApproovSessionTaskObserver failTask:sessionTask completionHandler:completionHandler error:error];
            return;
        }

        // the update was successful so now we need to update the original request by calling the function to
        // update the request by its hook (since it is not normally accessible) - this allows an update before
        // the network request itself has been processed
        SEL selector = NSSelectorFromString(@"updateCurrentRequest:");
        if (![sessionTask respondsToSelector:selector]) {
            // this means that NSURLSessionTask has removed the `updateCurrentRequest` method or we are observing an
            // object that is not an instance of NSURLSessionTask, so the task fails rather than being sent without
            // Approov protection
            NSString *message = [NSString stringWithFormat:@"unable to modify the request of a session task of type %@",
                NSStringFromClass([sessionTask class])];
            ApproovLogError(@"%@: %@", TAG, message);
            [ApproovSessionTaskObserver failTask:sessionTask completionHandler:completionHandler
                error:[ApproovService createErrorWithType:@"general" message:message]];
            return;
        }
        IMP imp = [sessionTask methodForSelector:selector];
        void (*func)(id, SEL, NSURLRequest*) = (void *)imp;
        func(sessionTask, selector, newRequest);

        // the task can now be resumed with the updated request
        ApproovLogDebug(@"%@: session task %@ request update completed", TAG, taskID);
        [sessionTask resume];
    });

    // we have initiated the background thread and don't pass on the resume
    ApproovLogDebug(@"%@: session task %@ resume intercepted", TAG, taskID);
    return NO;
}

@end
