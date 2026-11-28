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

#ifndef ApproovPinningURLSessionDelegate_h
#define ApproovPinningURLSessionDelegate_h

#import <Foundation/Foundation.h>

// ApproovPinningURLSessionDelegate provides a delegate for applying the dynamic pins provided by Approov
@interface ApproovPinningURLSessionDelegate: NSObject <NSURLSessionDelegate, NSURLSessionTaskDelegate, NSURLSessionDataDelegate, NSURLSessionDownloadDelegate>
- (instancetype)initWithDelegate:(id<NSURLSessionDelegate>)delegate;

/**
 * Restates the cancellation of a task whose connection the pin check refused as
 * NSURLErrorServerCertificateUntrusted, so the app does not read it as its own cancellation. The
 * cancellation is kept as the underlying error, and any other error passes through unchanged.
 *
 * @param error is the error the task completed with
 * @return the error to report to the app
 */
+ (NSError *)pinningErrorReplacing:(NSError *)error;
#ifdef APPROOV_TESTING
+ (void)resetForTesting;
#endif
@end

#endif
