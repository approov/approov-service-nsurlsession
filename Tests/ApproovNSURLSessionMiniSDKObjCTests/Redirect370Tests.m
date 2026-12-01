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
#import <CommonCrypto/CommonCrypto.h>

@import ApproovNSURLSessionObjC;
@import MiniSDKTestSupport;

// the account configuration every test initializes with
static NSString *const Redirect370AccountConfig = @"#test-account#mAxOF0ekJUOC36J5XWmVmVipOcUoEdMjhPSp2FVtyTo=";

// Redirect370MutatorChangingDelegate puts back the default service mutator and turns message signing off
// when its task is redirected, before the follow-up is protected
@interface Redirect370MutatorChangingDelegate : NSObject <NSURLSessionTaskDelegate>
@end

@implementation Redirect370MutatorChangingDelegate

- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task
willPerformHTTPRedirection:(NSHTTPURLResponse *)response newRequest:(NSURLRequest *)request
 completionHandler:(void (^)(NSURLRequest *))completionHandler {
    [ApproovService setServiceMutator:nil];
    [ApproovService setMessageSigningMode:ApproovMessageSigningModeDisabled];
    completionHandler(request);
}

@end

// Redirects and re-sent requests. On every redirect the package strips what it added, then protects the
// follow-up as a new request for its target. A request the package already protected, sent again, is
// stripped the same way before it is protected afresh.
@interface Redirect370Tests : XCTestCase
@property (nonatomic, copy) NSString *base;
@end

@implementation Redirect370Tests

- (void)setUp {
    [super setUp];
    self.base = [NSProcessInfo processInfo].environment[@"TESTING_REPLY_URL"];
    XCTAssertNotNil(self.base, @"TESTING_REPLY_URL must be set");
    [MiniSDKAttesterProxyController reset];
    [MiniSDKAttesterProxyController resetSdkForTesting];
    [ApproovService resetForTesting];
    [ApproovService setLoggingLevel:ApproovLogLevelOff];
    NSError *error = nil;
    [ApproovService initialize:Redirect370AccountConfig comment:nil error:&error];
    XCTAssertNil(error);
    [ApproovService fetchSecureString:@"own-key" newDef:@"secret-value" error:&error];
    [ApproovService addSubstitutionHeader:@"Api-Key" requiredPrefix:nil];
    [ApproovService setMessageSigningMode:ApproovMessageSigningModeInstall];
    [MiniSDKAttesterProxyController clearCallLog];
}

- (void)tearDown {
    [ApproovService resetForTesting];
    [MiniSDKAttesterProxyController reset];
    [super tearDown];
}

// a request to the echo endpoint that redirects to the target with the status
- (NSMutableURLRequest *)redirectTo:(NSString *)target status:(NSInteger)status method:(NSString *)method {
    NSString *encoded = [target stringByAddingPercentEncodingWithAllowedCharacters:[NSCharacterSet alphanumericCharacterSet]];
    NSString *url = [NSString stringWithFormat:@"%@/redirect-to?url=%@&status=%ld", self.base, encoded, (long)status];
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:url]];
    request.HTTPMethod = method;
    [request setValue:@"own-key" forHTTPHeaderField:@"Api-Key"];
    return request;
}

// sends a request through an ApproovNSURLSession and returns the echo of the last hop
- (NSDictionary *)send:(NSURLRequest *)request {
    return [self send:request delegate:nil];
}

// sends a request through an ApproovNSURLSession with a session delegate and returns the echo of the last hop
- (NSDictionary *)send:(NSURLRequest *)request delegate:(id<NSURLSessionDelegate>)delegate {
    NSURLSession *session = [ApproovNSURLSession sessionWithConfiguration:NSURLSessionConfiguration.ephemeralSessionConfiguration
                                                                 delegate:delegate delegateQueue:nil];
    XCTestExpectation *done = [self expectationWithDescription:@"request"];
    __block NSData *body = nil;
    __block NSError *failure = nil;
    [[session dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        body = data;
        failure = error;
        [done fulfill];
    }] resume];
    [self waitForExpectations:@[done] timeout:20];
    [session invalidateAndCancel];
    XCTAssertNil(failure);
    if (body == nil) {
        return @{};
    }
    NSDictionary *echo = [NSJSONSerialization JSONObjectWithData:body options:0 error:nil];
    return [echo isKindOfClass:[NSDictionary class]] ? echo : @{};
}

// the SHA-256 Content-Digest value of a body
- (NSString *)digestOf:(NSData *)body {
    unsigned char hash[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(body.bytes, (CC_LONG)body.length, hash);
    NSData *digest = [NSData dataWithBytes:hash length:CC_SHA256_DIGEST_LENGTH];
    return [NSString stringWithFormat:@"sha-256=:%@:", [digest base64EncodedStringWithOptions:0]];
}

- (void)testARedirectToAHostNotAddedCarriesNothingThePackageAdded {
    NSString *unprotected = [NSProcessInfo processInfo].environment[@"TESTING_REPLY_URL_UNPROTECTED"];
    NSString *host = [NSURL URLWithString:unprotected].host;
    XCTAssertNotNil(host, @"TESTING_REPLY_URL_UNPROTECTED must be set");
    NSString *target = [NSString stringWithFormat:@"https://%@/landing?k=v", host];

    NSDictionary *echo = [self send:[self redirectTo:target status:302 method:@"GET"]];
    NSDictionary *headers = echo[@"headers"];

    XCTAssertEqualObjects(echo[@"url"], target, @"the target URL was rewritten");
    XCTAssertNil(headers[@"approov-token"]);
    XCTAssertNil(headers[@"approov-traceid"]);
    XCTAssertNil(headers[@"signature"]);
    XCTAssertNil(headers[@"signature-input"]);
    XCTAssertEqualObjects(headers[@"api-key"], @"own-key", @"the placeholder was not restored for a host not added to Approov");
}

- (void)testASameOriginRedirectIsProtectedAndSignedAfresh {
    NSString *target = [self.base stringByAppendingString:@"/after-redirect"];

    NSDictionary *echo = [self send:[self redirectTo:target status:303 method:@"POST"]];
    NSDictionary *headers = echo[@"headers"];

    XCTAssertEqualObjects(echo[@"method"], @"GET");
    XCTAssertNotNil(headers[@"approov-token"]);
    XCTAssertNotNil(headers[@"signature"]);
    XCTAssertEqualObjects(headers[@"api-key"], @"secret-value");
    NSArray<NSString *> *log = [MiniSDKAttesterProxyController callLog];
    NSPredicate *tokenFetches = [NSPredicate predicateWithFormat:@"SELF BEGINSWITH 'fetchApproovTokenAndWait:'"];
    XCTAssertEqualObjects([[log filteredArrayUsingPredicate:tokenFetches] lastObject],
                          [@"fetchApproovTokenAndWait:" stringByAppendingString:target], @"no token was fetched for the target");
    XCTAssertFalse([log containsObject:@"fetchSecureStringAndWait:secret-value"], @"the secret was looked up as a key");
}

- (void)testARedirectKeepsTheQueryOfItsLocation {
    [ApproovService fetchSecureString:@"location-key" newDef:@"location-secret" error:nil];
    [ApproovService addSubstitutionQueryParam:@"k"];
    [MiniSDKAttesterProxyController clearCallLog];
    NSString *target = [self.base stringByAppendingString:@"/after-redirect?k=location-key"];

    NSDictionary *echo = [self send:[self redirectTo:target status:302 method:@"GET"]];
    NSDictionary *headers = echo[@"headers"];

    XCTAssertEqualObjects(echo[@"url"], target, @"the query of the Location was rewritten");
    XCTAssertFalse([[MiniSDKAttesterProxyController callLog] containsObject:@"fetchSecureStringAndWait:location-key"],
                   @"a query value of the Location was looked up as a secure string");
    XCTAssertNotNil(headers[@"approov-token"]);
    XCTAssertEqualObjects(headers[@"api-key"], @"secret-value", @"the app's own header placeholder was not substituted");
}

- (void)testARedirectUsesTheMutatorItsTaskStartedWith {
    id combined = [NSClassFromString(@"ApproovDefaultMessageSigning") valueForKey:@"combined"];
    XCTAssertNotNil(combined);
    [ApproovService setServiceMutator:combined];

    NSDictionary *echo = [self send:[self redirectTo:[self.base stringByAppendingString:@"/after-redirect"] status:302 method:@"GET"]
                           delegate:[[Redirect370MutatorChangingDelegate alloc] init]];
    NSDictionary *headers = echo[@"headers"];

    XCTAssertNotNil(headers[@"approov-token"]);
    NSString *input = headers[@"signature-input"];
    XCTAssertTrue([input containsString:@"install="], @"the follow-up has no install signature: %@", input);
    XCTAssertTrue([input containsString:@"account="], @"the follow-up was not signed by the mutator its task started with: %@", input);
}

- (void)testABodyRedirectedWith307Or308KeepsItsContentDigest {
    NSData *body = [@"{\"amount\":42,\"to\":\"account-1\"}" dataUsingEncoding:NSUTF8StringEncoding];
    for (NSNumber *status in @[@307, @308]) {
        NSMutableURLRequest *request = [self redirectTo:[self.base stringByAppendingString:@"/after-redirect"]
                                                 status:status.integerValue method:@"POST"];
        [request setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
        request.HTTPBody = body;

        NSDictionary *echo = [self send:request];
        NSDictionary *headers = echo[@"headers"];

        XCTAssertEqualObjects(echo[@"method"], @"POST", @"%@", status);
        XCTAssertEqualObjects(echo[@"body"], [[NSString alloc] initWithData:body encoding:NSUTF8StringEncoding], @"%@", status);
        XCTAssertNotNil(headers[@"approov-token"], @"%@", status);
        XCTAssertEqualObjects(headers[@"content-digest"], [self digestOf:body], @"%@: the follow-up has no digest of its body", status);
    }
}

- (void)testABodyRedirectedWith303HasNoContentDigest {
    NSMutableURLRequest *request = [self redirectTo:[self.base stringByAppendingString:@"/after-redirect"] status:303 method:@"POST"];
    request.HTTPBody = [@"{\"amount\":42}" dataUsingEncoding:NSUTF8StringEncoding];

    NSDictionary *echo = [self send:request];
    NSDictionary *headers = echo[@"headers"];

    XCTAssertEqualObjects(echo[@"method"], @"GET");
    XCTAssertNil(headers[@"content-digest"], @"a GET without a body carries the digest of the POST body");
    XCTAssertNotNil(headers[@"signature"]);
}

- (void)testARequestSentAgainIsStrippedAndProtectedAfresh {
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:[self.base stringByAppendingString:@"/a"]]];
    [request setValue:@"own-key" forHTTPHeaderField:@"Api-Key"];
    NSError *error = nil;
    NSURLRequest *first = [ApproovService updateRequestWithApproov:request sessionConfig:nil error:&error];
    XCTAssertNil(error);
    XCTAssertEqualObjects([first valueForHTTPHeaderField:@"Api-Key"], @"secret-value");
    [MiniSDKAttesterProxyController clearCallLog];

    NSURLRequest *again = [ApproovService updateRequestWithApproov:first sessionConfig:nil error:&error];

    XCTAssertNil(error);
    XCTAssertEqualObjects([again valueForHTTPHeaderField:@"Api-Key"], @"secret-value");
    NSPredicate *secureStringFetches = [NSPredicate predicateWithFormat:@"SELF BEGINSWITH 'fetchSecureStringAndWait:'"];
    XCTAssertEqualObjects([[MiniSDKAttesterProxyController callLog] filteredArrayUsingPredicate:secureStringFetches],
                          @[@"fetchSecureStringAndWait:own-key"], @"the secret was looked up as a key");
}

- (void)testAHeaderTheAppChangedIsKept {
    [ApproovService fetchSecureString:@"another-key" newDef:@"another-secret" error:nil];
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:[self.base stringByAppendingString:@"/a"]]];
    [request setValue:@"own-key" forHTTPHeaderField:@"Api-Key"];
    NSMutableURLRequest *protectedRequest = [[ApproovService updateRequestWithApproov:request sessionConfig:nil error:nil] mutableCopy];
    [protectedRequest setValue:@"another-key" forHTTPHeaderField:@"Api-Key"];

    NSURLRequest *again = [ApproovService updateRequestWithApproov:protectedRequest sessionConfig:nil error:nil];

    XCTAssertEqualObjects([again valueForHTTPHeaderField:@"Api-Key"], @"another-secret");
}

@end
