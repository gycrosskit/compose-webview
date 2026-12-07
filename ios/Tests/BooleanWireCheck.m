#import "../Sources/GYWebView.m"
#import <objc/runtime.h>
#import <unistd.h>
#if WEBVIEW_HOST_MEDIA
#import <PhotosUI/PhotosUI.h>
extern void GYRegisterHostFileProvider(void);
extern void GYCompleteHostMediaSelection(void *picker, void *sources);
#endif

static void Require(BOOL condition, NSString *message) {
    if (!condition) { fprintf(stderr, "FAIL: %s\n", message.UTF8String); exit(1); }
}

static void RequireBoolean(id value, BOOL expected, NSString *field) {
    Require(value && CFGetTypeID((__bridge CFTypeRef)value) == CFBooleanGetTypeID(),
            [NSString stringWithFormat:@"%@ must be a JSON Boolean, not numeric 0/1", field]);
    Require([value boolValue] == expected, field);
}

static NSDictionary *JSONRoundTrip(NSDictionary *value) {
    NSError *error;
    NSData *data = [NSJSONSerialization dataWithJSONObject:value options:0 error:&error];
    Require(data != nil && error == nil, @"JSON serialization failed");
    return [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
}

@interface MediaVisibilityProbe : WKWebView
@property(nonatomic) BOOL suspended;
@property(nonatomic) NSUInteger closedPresentations;
@property(nonatomic) NSUInteger pauses;
@end
@implementation MediaVisibilityProbe
- (void)setAllMediaPlaybackSuspended:(BOOL)suspended completionHandler:(void (^)(void))completion {
    self.suspended = suspended;
    if (completion) completion();
}
- (void)closeAllMediaPresentationsWithCompletionHandler:(void (^)(void))completion {
    Require(completion != nil, @"Closing media presentations must provide a non-null completion for older WebKit");
    self.closedPresentations++;
    completion();
}
- (void)pauseAllMediaPlaybackWithCompletionHandler:(void (^)(void))completion {
    self.pauses++;
    if (completion) completion();
}
@end

@interface UserLinkFrame : NSObject
- (BOOL)isMainFrame;
@end
@implementation UserLinkFrame
- (BOOL)isMainFrame { return YES; }
@end

@interface UserLinkAction : NSObject
@property(nonatomic, strong) NSURLRequest *request;
@property(nonatomic, strong) NSObject *targetFrame;
@property(nonatomic) WKNavigationType navigationType;
@end
@implementation UserLinkAction
@end

@interface UserLinkView : WKWebView
@property(nonatomic, copy) NSURL *loadedURL;
@end
@implementation UserLinkView
- (NSURL *)URL { return [NSURL URLWithString:@"https://safe.example/start"]; }
- (WKNavigation *)loadRequest:(NSURLRequest *)request { self.loadedURL = request.URL; return nil; }
@end

static void CheckUserLinkRouting(void) {
    GYWebView *page = [[GYWebView alloc] initWithFrame:CGRectMake(0, 0, 100, 100)];
    UserLinkView *webView = [[UserLinkView alloc] initWithFrame:page.bounds configuration:[WKWebViewConfiguration new]];
    page.webView = webView;
    NSDictionary *content = @{@"type": @"url", @"url": webView.URL.absoluteString};
    NSMutableArray *events = [NSMutableArray new];
    page.onEvent = ^(id event) { [events addObject:event]; };
    UserLinkAction *action = [UserLinkAction new];
    NSMutableURLRequest *outside = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:@"https://outside.example/guide"]];
    action.request = outside;
    action.navigationType = WKNavigationTypeLinkActivated;
    WKNavigationActionPolicy (^dispatch)(void) = ^WKNavigationActionPolicy {
        __block BOOL completed = NO;
        __block WKNavigationActionPolicy result = WKNavigationActionPolicyAllow;
        [page webView:webView decidePolicyForNavigationAction:(WKNavigationAction *)(id)action decisionHandler:^(WKNavigationActionPolicy value) {
            Require(!completed, @"User link navigation callback completed twice");
            completed = YES; result = value;
        }];
        Require(completed, @"User link navigation callback not completed");
        return result;
    };
    page.request = @{@"content": content, @"navigationPolicy": @{@"userLinkPolicy": @"IN_CURRENT_PAGE"}};
    Require(dispatch() == WKNavigationActionPolicyCancel && [webView.loadedURL isEqual:outside.URL],
        @"Ordinary user popup must be loaded by the current WebView");
    action.targetFrame = [UserLinkFrame new];
    Require(dispatch() == WKNavigationActionPolicyAllow, @"Ordinary main-frame cross-origin link must be allowed");
    [events removeAllObjects];
    webView.loadedURL = nil;
    page.request = @{@"content": content, @"navigationPolicy": @{@"userLinkPolicy": @"OPEN_SEPARATELY",
        @"allowedUrls": @[webView.URL.absoluteString]}};
    Require(dispatch() == WKNavigationActionPolicyCancel && events.count == 1 &&
        [events.lastObject[@"type"] isEqual:@"externalLinkRequested"] && webView.loadedURL == nil,
        @"Protected cross-origin navigation must be handled once without loading into the original");
    [events removeAllObjects];
    action.targetFrame = nil;
    Require(dispatch() == WKNavigationActionPolicyCancel && events.count == 1 &&
        [events.lastObject[@"target"] isEqual:@"NEW_WINDOW"], @"Protected popup must retain its window target");
    [events removeAllObjects];
    outside.HTTPMethod = @"POST"; action.request = outside;
    Require(dispatch() == WKNavigationActionPolicyCancel && events.count == 1 && [events.lastObject[@"type"] isEqual:@"navigation"],
        @"Popup POST must not be handed off as GET");
    page.request = @{@"content": content, @"navigationPolicy": @{@"userLinkPolicy": @"OPEN_SEPARATELY",
        @"navigationOrigins": @{@"exactOrigins": @[webView.URL.absoluteString, outside.URL.absoluteString], @"hostSuffixOrigins": @[]}}};
    outside.HTTPMethod = @"GET"; action.request = outside;
    action.targetFrame = [UserLinkFrame new];
    [events removeAllObjects];
    Require(dispatch() == WKNavigationActionPolicyAllow && events.count == 1 && [events.lastObject[@"type"] isEqual:@"navigation"],
        @"Cross-origin navigation explicitly allowed by the business must stay in its owner");
    action.targetFrame = nil;
    [events removeAllObjects];
    Require(dispatch() == WKNavigationActionPolicyCancel && [webView.loadedURL isEqual:outside.URL] && events.count == 1 &&
        [events.lastObject[@"type"] isEqual:@"navigation"], @"Explicit business origin popup must stay in its owner");
    page.onEvent = nil;
    page.webView = nil;
}

static void CheckDiagnosticObservation(void) {
    GYWebView *page = [[GYWebView alloc] initWithFrame:CGRectMake(0, 0, 100, 100)];
    UserLinkView *view = [[UserLinkView alloc] initWithFrame:page.bounds configuration:[WKWebViewConfiguration new]];
    page.webView = view;
    page.diagnosticInstanceId = NSUUID.UUID.UUIDString;
    page.diagnosticNavigations = [NSMapTable weakToStrongObjectsMapTable];
    NSMutableArray *events = [NSMutableArray new];
    page.onEvent = ^(id event) { if ([event[@"type"] isEqual:@"diagnostic"]) [events addObject:JSONRoundTrip(event)]; };
    WKNavigation *old = (WKNavigation *)(id)[NSObject new], *current = (WKNavigation *)(id)[NSObject new];
    [page webView:view didStartProvisionalNavigation:old];
    Require(events.count == 0, @"Old Renderer must not receive unknown diagnostic event types");
    [page hrv_callWithMethod:@"subscribeDiagnostics" params:@"{\"enabled\":true}" callback:^(id value) { RequireBoolean(value[@"result"], YES, @"Diagnostic subscription"); }];
    [page webView:view didStartProvisionalNavigation:old];
    NSDictionary *first = events.lastObject;
    [page webView:view didStartProvisionalNavigation:current];
    NSDictionary *second = events.lastObject;
    Require(![first[@"documentId"] isEqual:second[@"documentId"]], @"Repeated URL must not collapse WKNavigation identities");
    [page webView:view didCommitNavigation:old];
    Require([events.lastObject[@"documentId"] isEqual:first[@"documentId"]] && [events.lastObject[@"binding"] isEqual:@"EXACT"],
        @"Late commit must retain the old native WKNavigation identity");
    Require(events.lastObject[@"url"] == nil && events.lastObject[@"host"] == nil, @"Late navigation callback cannot use the current WebView URL");
    [page diagnostic:@"POPUP_PARENT_LOAD_SUBMITTED" source:@"IOS_POPUP" navigation:nil url:@"https://shop.test/pay?token=secret#secret"];
    Require([events.lastObject[@"binding"] isEqual:@"UNKNOWN"] && [events.lastObject[@"host"] isEqual:@"shop.test"] && events.lastObject[@"url"] == nil,
        @"Nil native navigation must remain unknown and summary must omit the sensitive URL");
    page.sensitiveDiagnostics = YES;
    [page diagnostic:@"LOAD_FAILED" source:@"IOS_HTTP_RESPONSE" navigation:nil url:@"https://shop.test/pay?token=secret"];
    Require(events.lastObject[@"host"] == nil && events.lastObject[@"scheme"] == nil, @"Sensitive diagnostics must omit target summary");
    NSUInteger bounded = events.count;
    for (NSUInteger i = 0; i < 140; i++) [page diagnostic:@"LOAD_FAILED" source:@"IOS_WK_ERROR" navigation:old url:nil];
    Require(events.count <= 8 && events.count >= bounded, @"One instance must enforce burst limit");
    for (NSUInteger i = 0; i < 140; i++) { page.diagnosticWindow = 0; [page diagnostic:@"LOAD_FAILED" source:@"IOS_WK_ERROR" navigation:old url:nil]; }
    Require(events.count == 128, @"One instance must enforce lifetime limit");
    [page hrv_setPropWithKey:@"onEvent" propValue:^(id event) { if ([event[@"type"] isEqual:@"diagnostic"]) [events addObject:event]; }];
    page.diagnosticCount = 0; page.diagnosticWindow = 0;
    [page webView:view didCommitNavigation:old];
    Require(events.count == 128, @"Unsubscribed Renderer must receive no new event types");
    page.webView = nil; page.onEvent = nil;
}

@interface MediaMessage : WKScriptMessage
@property(nonatomic, strong) WKWebView *webView;
@property(nonatomic, copy) NSString *name;
@property(nonatomic, strong) id body;
@end
@implementation MediaMessage
@synthesize webView = _probeWebView, name = _probeName, body = _probeBody;
- (WKFrameInfo *)frameInfo { return nil; }
@end

static void SendPictureInPicture(GYWebView *page, NSString *frame, BOOL active, NSString *token) {
    MediaMessage *message = [MediaMessage new];
    message.webView = page.webView;
    message.name = @"ComposeWebViewMedia";
    NSString *currentToken = [page respondsToSelector:NSSelectorFromString(@"pictureInPictureDocumentToken")] ? [page valueForKey:@"pictureInPictureDocumentToken"] : @"baseline";
    message.body = @{@"token": token ?: currentToken ?: @"", @"frameId": frame, @"active": @(active)};
    [page userContentController:page.webView.configuration.userContentController didReceiveScriptMessage:message];
}
static void CheckPictureInPictureMediaVisibility(void) {
    GYWebView *page = [[GYWebView alloc] initWithFrame:CGRectMake(0, 0, 100, 100)];
    MediaVisibilityProbe *media = [[MediaVisibilityProbe alloc] initWithFrame:page.bounds configuration:[WKWebViewConfiguration new]];
    page.webView = media;
    if ([page respondsToSelector:NSSelectorFromString(@"setPictureInPictureDocumentToken:")])
        [page setValue:@"test-document" forKey:@"pictureInPictureDocumentToken"];
    [page hrv_setPropWithKey:@"pictureInPicturePageActive" propValue:@YES];
    page.fullscreen = YES;
    [page hrv_setPropWithKey:@"visible" propValue:@NO];
    Require(!media.suspended, @"Automatic fullscreen-to-PiP handoff must not suspend before the PiP event arrives");
    Require(!page.hidden && !page.pageVisible, @"Automatic PiP keeps its source view while revoking foreground capabilities");
    Require(media.closedPresentations == 0, @"Backgrounding must not close the system fullscreen presentation");
    page.fullscreen = NO;
    SendPictureInPicture(page, @"main-video", YES, nil);
    [page hrv_setPropWithKey:@"visible" propValue:@NO];
    Require(!media.suspended, @"An existing system PiP must keep playing when its active page backgrounds");
    Require(!page.pageVisible, @"PiP must not retain foreground Bridge/permission visibility");
    SendPictureInPicture(page, @"other-frame", NO, nil);
    Require(!media.suspended, @"Another frame cannot revoke the current PiP owner");
    [page hrv_setPropWithKey:@"pictureInPicturePageActive" propValue:@NO];
    Require(media.suspended && media.closedPresentations > 0, @"Leaving the page while backgrounded must pause and close PiP");
    SendPictureInPicture(page, @"late-frame", YES, nil);
    Require(media.suspended, @"A late PiP entry cannot resume an inactive page");
    SendPictureInPicture(page, @"main-video", NO, nil);
    [page hrv_setPropWithKey:@"pictureInPicturePageActive" propValue:@YES];
    Require(!media.suspended, @"WebKit owns background playback and automatic PiP for the current video page");
    NSUInteger pauses = media.pauses;
    SendPictureInPicture(page, @"old-document", YES, @"stale-token");
    Require([page valueForKey:@"pictureInPictureFrameId"] == nil, @"An old document cannot become the PiP owner");
    SendPictureInPicture(page, @"child-video", YES, nil);
    Require(!media.suspended, @"A valid child-frame PiP can keep playing");
    SendPictureInPicture(page, @"child-video", NO, nil);
    Require(media.pauses == pauses + 1, @"Closing PiP in the background must pause playback");
    SendPictureInPicture(page, @"child-video", NO, nil);
    Require(media.pauses == pauses + 1, @"A repeated PiP exit cannot pause a later playback twice");
    SendPictureInPicture(page, @"main-video", YES, nil);
    [page hrv_setPropWithKey:@"pictureInPicturePageActive" propValue:@NO];
    [page hrv_setPropWithKey:@"visible" propValue:@NO];
    Require(media.suspended && page.hidden, @"Leaving a foreground page must still hide and pause even with PiP");
    [page hrv_setPropWithKey:@"visible" propValue:@YES];
    Require(!media.suspended, @"Returning to the visible page removes the suspension without reloading");
    // Probe 未通过 createWebView 初始化，补齐生产释放入口期待的 KVO 注册。
    for (NSString *key in @[@"estimatedProgress", @"title", @"canGoBack", @"canGoForward"])
        [media addObserver:page forKeyPath:key options:NSKeyValueObservingOptionNew context:nil];
    NSUInteger closedPresentations = media.closedPresentations;
    [page hrv_removeFromSuperview];
    Require(page.webView == nil && media.closedPresentations == closedPresentations + 1,
            @"Removing the WebView must close its native media presentations once");
    puts("PASS: Native PiP media policy: background, ordinary leave, hidden Bridge, child frames, late/stale messages, PiP exit and foreground restore (WebKit probes)");
}

@interface GYWebView (WireCheck)
- (BOOL)allows:(NSString *)url mainFrame:(BOOL)mainFrame newWindow:(BOOL)newWindow gesture:(BOOL)gesture;
- (void)installResourceRulesAndLoad;
- (BOOL)validRequest:(NSDictionary *)request;
@end

@interface RuleProbe : GYWebView
@property(nonatomic) BOOL loaded;
@end
@implementation RuleProbe
- (void)loadContent { self.loaded = YES; }
@end

@interface UploadWebView : WKWebView
@end
@implementation UploadWebView
- (NSURL *)URL { return [NSURL URLWithString:@"https://safe.example/page"]; }
@end

@interface FileInputWebView : UploadWebView
@property(nonatomic, copy) void (^metadataReply)(id, NSError *);
@end
@implementation FileInputWebView
- (void)evaluateJavaScript:(NSString *)script completionHandler:(void (^)(id, NSError *))completion {
    if ([script isEqual:IOS_FILE_INPUT_SCRIPT]) self.metadataReply = completion;
    else if (completion) completion(nil, nil);
}
@end
@interface FileInputParameters : NSObject
@property(nonatomic) BOOL multiple;
@end
@implementation FileInputParameters
- (BOOL)allowsDirectories { return NO; }
- (BOOL)allowsMultipleSelection { return self.multiple; }
@end
@interface PermissionPresenter : UIViewController
@property(nonatomic, strong) UIViewController *lastPresented;
@end
@implementation PermissionPresenter
- (void)presentViewController:(UIViewController *)controller animated:(BOOL)animated completion:(void (^)(void))completion {
    self.lastPresented = controller;
    if (completion) completion();
}
@end
@interface PermissionPage : GYWebView
@property(nonatomic, strong) PermissionPresenter *permissionPresenter;
@end
@implementation PermissionPage
- (UIViewController *)filePresenter {
    if (!self.permissionPresenter) self.permissionPresenter = [PermissionPresenter new];
    return self.permissionPresenter;
}
@end
@interface PermissionRequestPage : PermissionPage
@property(nonatomic, copy) NSDictionary *loadedRequest;
@property(nonatomic) NSUInteger loads;
@end
@implementation PermissionRequestPage
- (void)loadContent { self.loadedRequest = self.request; self.loads++; }
@end
// WKSecurityOrigin 禁止直接初始化；fixture 只提供生产门禁读取的 origin 属性。
@interface PermissionOrigin : NSObject
@end
@implementation PermissionOrigin
- (NSString *)protocol { return @"https"; }
- (NSString *)host { return @"safe.example"; }
- (NSInteger)port { return 443; }
@end
// WKFrameInfo 的释放依赖 WebKit 内部状态，不能用直接 new 的子类模拟。
@interface PermissionFrame : NSObject
@property(nonatomic, strong) WKWebView *probeWebView;
@property(nonatomic, copy) NSString *probeURL;
@property(nonatomic) BOOL childFrame;
@end
@implementation PermissionFrame
- (BOOL)isMainFrame { return !self.childFrame; }
- (WKWebView *)webView { return self.probeWebView; }
- (NSURLRequest *)request { return [NSURLRequest requestWithURL:[NSURL URLWithString:self.probeURL ?: @"https://safe.example/page"]]; }
- (WKSecurityOrigin *)securityOrigin { return (WKSecurityOrigin *)[PermissionOrigin new]; }
@end

@interface StopProbeWebView : UploadWebView
@property(nonatomic) NSUInteger stops;
@property(nonatomic, strong) NSMutableArray *evaluations;
@end
@implementation StopProbeWebView
- (void)stopLoading { self.stops++; }
- (void)evaluateJavaScript:(NSString *)script completionHandler:(void (^)(id, NSError *))callback {
    if (callback) { if (!self.evaluations) self.evaluations = [NSMutableArray array]; [self.evaluations addObject:[callback copy]]; }
}
@end
static void CheckStopLoadingCancellation(void) {
    for (NSNumber *replaceOwner in @[@NO, @YES]) {
        GYWebView *page = [[GYWebView alloc] initWithFrame:CGRectMake(0, 0, 100, 100)];
        StopProbeWebView *old = [[StopProbeWebView alloc] initWithFrame:page.bounds configuration:[WKWebViewConfiguration new]];
        StopProbeWebView *next = [[StopProbeWebView alloc] initWithFrame:page.bounds configuration:[WKWebViewConfiguration new]];
        page.webView = old;
        page.request = @{ @"content": @{ @"type": @"url", @"url": @"https://safe.example/page" },
            @"settings": @{ @"javaScriptEnabled": @YES },
            @"security": @{ @"trustedOrigins": @{ @"urls": @[@"https://safe.example"] }, @"fileChooserEnabled": @YES }, @"scripts": @[] };
        __block NSUInteger javascriptReplies = 0, files = 0, newFiles = 0;
        [page hrv_callWithMethod:@"evaluateJavascript" params:@"{\"script\":\"old()\"}" callback:^(id result) { javascriptReplies++; }];
        void (^oldJavascript)(id, NSError *) = old.evaluations.lastObject;
        NSURL *oldFile = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString]];
        NSURL *newFile = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString]];
        [@"old" writeToURL:oldFile atomically:YES encoding:NSUTF8StringEncoding error:nil];
        [@"new" writeToURL:newFile atomically:YES encoding:NSUTF8StringEncoding error:nil];
        page.acceptedFileReleases = [NSMutableArray arrayWithObject:[^{ [NSFileManager.defaultManager removeItemAtURL:oldFile error:nil]; } copy]];
        page.filePickerCompletion = ^(NSArray<NSURL *> *urls) {
            Require(urls == nil, @"stop must cancel pending files"); files++;
            if (replaceOwner.boolValue) page.webView = next;
            page.acceptedFileReleases = [NSMutableArray arrayWithObject:[^{ [NSFileManager.defaultManager removeItemAtURL:newFile error:nil]; } copy]];
            page.filePickerCompletion = ^(NSArray<NSURL *> *value) { newFiles++; };
        };
        [page hrv_callWithMethod:@"stopLoading" params:nil callback:nil];
        Require(files == 1, @"stopLoading must settle old file capability once");
        oldJavascript(@"old", nil);
        Require(javascriptReplies == 0, @"stopLoading must reject late JS result");
        Require(![NSFileManager.defaultManager fileExistsAtPath:oldFile.path] && [NSFileManager.defaultManager fileExistsAtPath:newFile.path], @"old cleanup deleted reentrant new file");
        Require(newFiles == 0, @"old stop revoked reentrant request");
        Require(next.stops == 0, @"old stop reached reentrant new owner");
        WKWebView *current = page.webView;
        [page hrv_callWithMethod:@"evaluateJavascript" params:@"{\"script\":\"fresh()\"}" callback:^(id result) { javascriptReplies++; }];
        void (^freshJavascript)(id, NSError *) = ((StopProbeWebView *)current).evaluations.lastObject;
        freshJavascript(@"fresh", nil);
        Require(javascriptReplies == 1, @"same owner must accept a fresh JS operation after stop");
        [page hrv_callWithMethod:@"stopLoading" params:nil callback:nil];
        Require(files == 1 && newFiles == 1, @"later stop must settle only the fresh file request");
        // 本 fixture 手工注入 probe，不经过 createWebView 的 KVO 注册。
        [old.evaluations removeAllObjects]; [next.evaluations removeAllObjects];
        page.webView = nil;
        [page hrv_removeFromSuperview];
        [NSFileManager.defaultManager removeItemAtURL:newFile error:nil];
    }
}

static void CheckPageOwnershipCallbacks(void) {
    for (id ownerActive in @[@YES, NSNull.null]) {
        GYWebView *page = [[GYWebView alloc] initWithFrame:CGRectZero];
        [page hrv_setPropWithKey:@"pageOwnerActive" propValue:ownerActive];
        StopProbeWebView *owner = [[StopProbeWebView alloc] initWithFrame:CGRectZero configuration:[WKWebViewConfiguration new]];
        page.webView = owner;
        page.request = @{@"settings": @{@"javaScriptEnabled": @YES}, @"security": @{@"trustedOrigins": @{@"urls": @[@"https://safe.example"]}}, @"navigationPolicy": @{@"allowNewWindows": @YES}};
        [page prepareDocumentScripts];
        NSString *token = page.documentToken;
        NSUInteger generation = page.callbackGeneration;
        __block NSUInteger replies = 0;
        [page hrv_callWithMethod:@"evaluateJavascript" params:@"{\"script\":\"read()\"}" callback:^(id result) { replies++; }];
        void (^late)(id, NSError *) = owner.evaluations.lastObject;
        [page hrv_setPropWithKey:@"visible" propValue:@NO];
        BOOL retained = ownerActive == (__bridge id)kCFBooleanTrue;
        Require(([token isEqual:page.documentToken] && page.callbackGeneration == generation) == retained, @"Only explicit page ownership may retain document identity in background");
        late(@"background", nil);
        Require(replies == (retained ? 1 : 0), @"Late JavaScript must follow effective page ownership");
        Require(![page allows:@"https://safe.example/popup" mainFrame:YES newWindow:YES gesture:YES], @"Background ownership must not authorize a new popup");
        [page hrv_setPropWithKey:@"visible" propValue:@YES];
        Require([page allows:@"https://safe.example/popup" mainFrame:YES newWindow:YES gesture:YES], @"Visible owned popup lost explicit policy authorization");
        [page hrv_callWithMethod:@"evaluateJavascript" params:@"{\"script\":\"readAgain()\"}" callback:^(id result) { replies++; }];
        late = owner.evaluations.lastObject;
        [page hrv_setPropWithKey:@"pageOwnerActive" propValue:@NO];
        NSString *revoked = page.documentToken;
        Require(page.pageMessageRevoked && ![page pageOwned], @"Leaving page must revoke its document channel");
        Require(![page allows:@"https://safe.example/popup" mainFrame:YES newWindow:YES gesture:YES], @"Inactive owner must not authorize a new popup");
        [page hrv_setPropWithKey:@"pageOwnerActive" propValue:@YES];
        Require(![revoked isEqual:page.documentToken] && page.pageMessageRevoked, @"Returning retained DOM must rotate Bridge without restoring early channel authorization");
        late(@"old-owner", nil);
        Require(replies == (retained ? 1 : 0), @"An old JavaScript result crossed owner leave and return");
        [page hrv_setPropWithKey:@"visible" propValue:@NO];
        [page hrv_setPropWithKey:@"pageOwnerActive" propValue:NSNull.null];
        Require(!page.pageOwnerActive && ![page pageOwned], @"Null owner must restore legacy visible fallback");
        [owner.evaluations removeAllObjects]; page.webView = nil;
        [page hrv_removeFromSuperview];
    }
    puts("PASS: Native page ownership: background late JS/identity, legacy/null visibility and leave-return generation revocation (WebKit callback probe)");
}

// 捕获生产代码传给 WebKit 的真实 JSON，随后继续调用系统编译器。
static IMP originalRuleCompiler;
static NSDictionary *lastTrigger;
static void CompileRules(id store, SEL selector, NSString *identifier, NSString *json,
                         void (^completion)(WKContentRuleList *, NSError *)) {
    NSArray *rules = [NSJSONSerialization JSONObjectWithData:[json dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
    lastTrigger = [rules firstObject][@"trigger"];
    ((void (*)(id, SEL, NSString *, NSString *, void (^)(WKContentRuleList *, NSError *)))originalRuleCompiler)(
        store, selector, identifier, json, completion);
}

static void WaitUntil(BOOL (^ready)(void), NSString *message) {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:20];
    while (!ready() && deadline.timeIntervalSinceNow > 0)
        [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    Require(ready(), message);
}
static id Evaluate(WKWebView *owner, NSString *source) {
    __block BOOL done = NO; __block id result; __block NSError *failure;
    [owner evaluateJavaScript:source completionHandler:^(id value, NSError *error) { result = value; failure = error; done = YES; }];
    WaitUntil(^BOOL { return done; }, @"Real WebKit evaluation timed out");
    Require(!failure, [NSString stringWithFormat:@"Real WebKit evaluation failed: %@", failure]);
    return result;
}
static NSString *RequestJSON(NSDictionary *request) {
    return [[NSString alloc] initWithData:[NSJSONSerialization dataWithJSONObject:request options:0 error:nil] encoding:NSUTF8StringEncoding];
}
static void CheckOwnedBackgroundDocument(void) {
    GYWebView *page = [[GYWebView alloc] initWithFrame:CGRectMake(0, 0, 200, 200)];
    [page hrv_setPropWithKey:@"pageOwnerActive" propValue:@YES];
    [page hrv_setPropWithKey:@"visible" propValue:@NO];
    __block NSMutableArray<NSDictionary *> *messages = [NSMutableArray array];
    __block NSUInteger bridges = 0;
    page.onEvent = ^(id event) {
        if ([event[@"type"] isEqual:@"pageMessage"]) [messages addObject:event];
        if ([event[@"type"] isEqual:@"bridgeMessage"]) bridges++;
    };
    [page hrv_setPropWithKey:@"request" propValue:RequestJSON(@{
        @"content": @{@"type": @"html", @"html": @"<html><body>owned background</body></html>", @"baseUrl": @"https://safe.example/page"},
        @"settings": @{@"javaScriptEnabled": @YES}, @"security": @{@"pageBridgeEnabled": @YES},
        @"pageMessageChannels": @[@"NativeChannel"],
        @"scripts": @[@{@"id": @"ready", @"injectionTime": @"DOCUMENT_START", @"onlyForTrustedMainFrame": @NO,
            @"source": @"window.NativeChannel.onmessage=function(e){window.replyData=e.data;};window.NativeChannel.postMessage('ready');window.GYWebViewBridge.postMessage('ready','background');"}]})];
    WKWebView *owner = page.webView;
    WaitUntil(^BOOL { return !owner.loading && messages.count == 1 && bridges == 1; }, @"Background owned page lost early channel or Bridge initialization");
    NSString *token = page.documentToken;
    NSUInteger generation = page.callbackGeneration;
    [page hrv_setPropWithKey:@"visible" propValue:@YES];
    [page hrv_setPropWithKey:@"visible" propValue:@NO];
    Require([token isEqual:page.documentToken] && generation == page.callbackGeneration && !page.pageMessageRevoked, @"Temporary visibility change invalidated owned document");
    [page hrv_callWithMethod:@"replyPageMessage" params:RequestJSON(@{@"replyId": messages[0][@"replyId"], @"data": @"background reply"}) callback:^(id result) { RequireBoolean(result[@"result"], YES, @"Owned background channel reply"); }];
    Require([Evaluate(owner, @"window.replyData") isEqual:@"background reply"], @"Background reply did not reach owned document");
    __block BOOL evaluated = NO;
    [page hrv_callWithMethod:@"evaluateJavascript" params:RequestJSON(@{@"script": @"'owned read'"}) callback:^(id result) { Require([result[@"result"] isEqual:@"\"owned read\""], @"Background read result changed"); evaluated = YES; }];
    WaitUntil(^BOOL { return evaluated; }, @"Owned background read did not complete");
    Evaluate(owner, @"window.NativeChannel.postMessage('pending');true");
    WaitUntil(^BOOL { return messages.count == 2; }, @"Background channel stopped after ready");
    NSString *oldReply = messages.lastObject[@"replyId"];
    [page hrv_setPropWithKey:@"pageOwnerActive" propValue:@NO];
    [page hrv_setPropWithKey:@"pageOwnerActive" propValue:@YES];
    [page hrv_callWithMethod:@"replyPageMessage" params:RequestJSON(@{@"replyId": oldReply, @"data": @"stale"}) callback:^(id result) { RequireBoolean(result[@"result"], NO, @"Old owner reply must stay revoked"); }];
    Evaluate(owner, [NSString stringWithFormat:@"window.NativeChannel.postMessage('old-channel');window.webkit.messageHandlers.JSAndroidBridge.postMessage({token:%@,value:'stale\\u001Fold'});window.GYWebViewBridge.postMessage('returned','fresh');true", GYQuote(token)]);
    WaitUntil(^BOOL { return bridges >= 2; }, @"Returning owner did not restore ordinary Bridge");
    Require(messages.count == 2 && bridges == 2 && page.pageMessageRevoked, @"Old document channel or Bridge token reopened after owner return");
    [page hrv_removeFromSuperview];
    puts("PASS: Real WKWebView owned background load/ready/Bridge/page reply/read and owner leave-return revocation");
}

static void CheckFileInputDOM(WKWebView *owner) {
    Evaluate(owner, IOS_FILE_CHOOSER_GATE_SCRIPT);
    // 只阻止系统 UI 默认动作；真实 DOM click、prototype 包装和 metadata script 继续执行。
    Require([Evaluate(owner, @"window.__COMPOSE_WEBVIEW_FILE_CHOOSER_ALLOWED__=true;window.captureInput=document.createElement('input');captureInput.type='file';captureInput.accept='.png,image/png';captureInput.setAttribute('capture','environment');captureInput.style.display='none';captureInput.addEventListener('click',function(event){event.preventDefault()});document.body.appendChild(captureInput);captureInput.click();document.activeElement!==captureInput") boolValue], @"Hidden programmatic input unexpectedly became focused");
    NSDictionary *(^metadata)(void) = ^{ return [NSJSONSerialization JSONObjectWithData:[Evaluate(owner, IOS_FILE_INPUT_SCRIPT) dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil]; };
    Require([metadata() isEqual:@{@"accept": @".png,image/png", @"capture": @YES}], @"Real WebKit lost hidden input capture metadata");
    Require(metadata().count == 0, @"Real WebKit replayed consumed file metadata");
    Evaluate(owner, @"captureInput.accept='.mp4,video/mp4';captureInput.click();true");
    Require([metadata() isEqual:@{@"accept": @".mp4,video/mp4", @"capture": @YES}], @"Real WebKit lost video capture metadata");
    Evaluate(owner, @"captureInput.style.display='block';captureInput.focus();captureInput.dispatchEvent(new MouseEvent('click',{bubbles:true,cancelable:true,detail:0}));true");
    Require([metadata() isEqual:@{@"accept": @".mp4,video/mp4", @"capture": @YES}] && metadata().count == 0, @"Keyboard-style click must record focused input once without a focus fallback");
    if ([Evaluate(owner, @"typeof captureInput.showPicker==='function'") boolValue]) {
        BOOL opened = [Evaluate(owner, @"(function(){try{captureInput.showPicker();return true}catch(error){return false}})()") boolValue];
        Require(opened ? metadata().count == 2 : metadata().count == 0, @"Real WebKit showPicker lost activation metadata or retained a failed request");
    }
    puts("PASS: Real WKWebView file metadata: hidden programmatic PNG/video, keyboard-style DOM click, showPicker and focused input consume once (no physical keyboard/system picker UI)");
}
#if WEBVIEW_HOST_MEDIA
static void CheckHostMediaIntegration(void) {
    GYRegisterHostFileProvider();
    UIViewController *root = UIApplication.sharedApplication.keyWindow.rootViewController;
    NSArray *cases = @[@[@"image/*", @"image"], @[@"video/*", @"video"], @[@"image", @"image"], @[@"video", @"video"], @[@".jpg,.png", @"image"], @[@".mp4,.mov", @"video"], @[@"image/future-format", @"image"], @[@"video/future-format", @"video"], @[@".future-format", @"document"], @[@"image/gif,image/jpeg,image/jpg,image/png,image/bmp,image/webp,video/mov,video/mp4", @"mixed"], @[@"", @"document"], @[@"*", @"document"]];
    for (NSArray<NSString *> *item in cases) {
        GYWebView *page = [[GYWebView alloc] initWithFrame:CGRectMake(0, 0, 100, 100)];
        UploadWebView *owner = [[UploadWebView alloc] initWithFrame:page.bounds]; page.webView = owner;
        page.pageOwnerActive = @YES;
        page.request = @{@"security": @{@"fileChooserEnabled": @YES, @"trustedOrigins": @{@"urls": @[@"https://safe.example"]}}};
        [root.view addSubview:page];
        [owner loadHTMLString:@"<input id='upload' type='file' hidden>" baseURL:[NSURL URLWithString:@"https://safe.example/page"]];
        WaitUntil(^BOOL { return !owner.loading && [Evaluate(owner, @"!!document.getElementById('upload')") boolValue]; }, @"Integration WK DOM did not load");
        Evaluate(owner, IOS_FILE_CHOOSER_GATE_SCRIPT);
        Evaluate(owner, [NSString stringWithFormat:@"window.__COMPOSE_WEBVIEW_FILE_CHOOSER_ALLOWED__=true;var input=document.getElementById('upload');input.accept=%@;input.addEventListener('click',function(event){event.preventDefault()});input.click();true", GYQuote(item[0])]);
        PermissionFrame *frame = [PermissionFrame new]; frame.probeWebView = owner;
        FileInputParameters *parameters = [FileInputParameters new];
        parameters.multiple = [item[0] isEqual:@"image/*"] || [item[1] isEqual:@"mixed"];
        BOOL select = [@[@"image/*", @"video/*"] containsObject:item[0]] || [item[1] isEqual:@"mixed"];
        __block NSUInteger replies = 0; __block NSArray<NSURL *> *received;
        [page webView:owner runOpenPanelWithParameters:(WKOpenPanelParameters *)parameters initiatedByFrame:(WKFrameInfo *)frame completionHandler:^(NSArray<NSURL *> *files) { Require((files != nil) == select, @"Integration selected/cancelled result differs"); received = files; replies++; }];
        WaitUntil(^BOOL { return root.presentedViewController != nil && !root.presentedViewController.isBeingPresented; }, @"Actual App provider did not present media picker");
        if ([item[1] isEqual:@"document"]) Require([root.presentedViewController isKindOfClass:UIDocumentPickerViewController.class], @"Generic accept did not keep document selection");
        else {
            Require([root.presentedViewController isKindOfClass:PHPickerViewController.class], @"Real WK accept through actual App provider incorrectly opened DocumentPicker");
            PHPickerViewController *picker = (PHPickerViewController *)root.presentedViewController;
            PHPickerFilter *expected = [item[1] isEqual:@"image"] ? PHPickerFilter.imagesFilter : [item[1] isEqual:@"video"] ? PHPickerFilter.videosFilter : [PHPickerFilter anyFilterMatchingSubfilters:@[PHPickerFilter.imagesFilter, PHPickerFilter.videosFilter]];
            Require([picker.configuration.filter isEqual:expected] && picker.configuration.selectionLimit == (parameters.multiple ? 10 : 1), @"Actual App media filter/count differs from WK accept category");
        }
        if (select) {
            NSURL *image = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:@"host-integration.png"]];
            UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(2, 2)];
            [UIImagePNGRepresentation([renderer imageWithActions:^(UIGraphicsImageRendererContext *context) { [UIColor.redColor setFill]; UIRectFill(CGRectMake(0, 0, 2, 2)); }]) writeToURL:image atomically:YES];
            NSURL *movie = [NSBundle.mainBundle URLForResource:@"capture" withExtension:@"mov"];
            NSArray<NSURL *> *sources = [item[1] isEqual:@"mixed"] ? @[image, movie] : [item[1] isEqual:@"image"] ? @[image] : @[movie];
            [page hrv_setPropWithKey:@"visible" propValue:@NO];
            GYCompleteHostMediaSelection((__bridge void *)root.presentedViewController, (__bridge void *)sources);
            WaitUntil(^BOOL { return root.presentedViewController == nil; }, @"Selected integration picker did not dismiss");
            [page hrv_setPropWithKey:@"visible" propValue:@YES];
            WaitUntil(^BOOL { return replies == 1; }, @"Actual App provider did not deliver selected media to WebKit");
            Require(received.count == sources.count, @"Actual host result lost media items");
            [page cancelFilePicker]; [page hrv_setPropWithKey:@"visible" propValue:@NO];
            for (NSURL *file in received) Require([NSData dataWithContentsOfURL:file].length > 0, @"Accepted lease was released by later cancellation or temporary hiding");
            [page hrv_setPropWithKey:@"visible" propValue:@YES];
            [page revokeFilePicker];
            for (NSURL *file in received) Require(![NSFileManager.defaultManager fileExistsAtPath:file.path], @"Actual media lease was not released on document revocation");
            Require([NSFileManager.defaultManager fileExistsAtPath:image.path] && [NSFileManager.defaultManager fileExistsAtPath:movie.path], @"Integration removed provider original");
            [NSFileManager.defaultManager removeItemAtURL:image error:nil];
        } else [page cancelFilePicker];
        WaitUntil(^BOOL { return root.presentedViewController == nil; }, @"Integration picker did not dismiss");
        Require(replies == 1, @"Integration result did not settle once");
        page.webView = nil; [page removeFromSuperview];
    }
    [GYWebView configureFileSelectionFactory:^id<GYWebFileSelectionProvider> { return nil; }];
    puts("PASS: Actual WK DOM accept -> actual App Swift provider -> real MediaClient PhotosUI image/video/mixed or DocumentPicker: standard and production alias list, real provider output to WebKit, hidden/cancel lease preservation and document release (system result-container boundary)");
}
#endif
static NSArray<NSString *> *permissionLanguages;
static NSArray<NSString *> *PermissionLanguages(id target, SEL selector) { return permissionLanguages; }
static UIAlertController *delayedPermissionAlert;
static UIViewController *delayedPermissionPresenter;
static void (^permissionDismissalCompletion)(void);
static IMP originalPermissionPresenter, originalPermissionDismiss;
static UIViewController *PermissionPresentingController(id target, SEL selector) {
    if (target == delayedPermissionAlert) return delayedPermissionPresenter;
    return ((UIViewController *(*)(id, SEL))originalPermissionPresenter)(target, selector);
}
static void PermissionDismiss(id target, SEL selector, BOOL animated, void (^completion)(void)) {
    if (target == delayedPermissionAlert) { permissionDismissalCompletion = [completion copy]; return; }
    ((void (*)(id, SEL, BOOL, void (^)(void)))originalPermissionDismiss)(target, selector, animated, completion);
}
static void CheckPermissionExplanationPresentation(void) {
    Method languages = class_getClassMethod(NSLocale.class, @selector(preferredLanguages));
    IMP originalLanguages = method_setImplementation(languages, (IMP)PermissionLanguages);
    for (NSArray<NSString *> *preferred in @[@[@"zh-Hans"], @[@"en-US"], @[@"fr-FR"], @[]]) {
        permissionLanguages = preferred;
        PermissionPage *page = [[PermissionPage alloc] initWithFrame:CGRectZero];
        __block NSUInteger replies = 0;
        [page explainMediaPermissions:@[AVMediaTypeVideo, AVMediaTypeAudio] fileCapture:NO completion:^(BOOL accepted) { Require(!accepted, @"Explanation cancellation granted permission"); replies++; }];
        UIAlertController *alert = page.permissionExplanation;
        BOOL chinese = [preferred.firstObject hasPrefix:@"zh"];
        Require([alert.title isEqual:chinese ? @"权限使用说明" : @"Permission usage"] &&
            [alert.actions.firstObject.title isEqual:chinese ? @"取消" : @"Cancel"] &&
            [alert.actions.lastObject.title isEqual:chinese ? @"我已了解，继续" : @"Continue"] &&
            [alert.message containsString:chinese ? @"相机和麦克风" : @"Camera and microphone"], @"Permission explanation must follow system Chinese or English fallback");
        [page finishPermissionExplanation:alert accepted:NO];
        Require(replies == 1, @"A dismissed explanation must cancel once");
        [page hrv_removeFromSuperview];
    }
    method_setImplementation(languages, originalLanguages);
    permissionLanguages = nil;

    Method presenter = class_getInstanceMethod(UIViewController.class, @selector(presentingViewController));
    Method dismiss = class_getInstanceMethod(UIViewController.class, @selector(dismissViewControllerAnimated:completion:));
    originalPermissionPresenter = method_setImplementation(presenter, (IMP)PermissionPresentingController);
    originalPermissionDismiss = method_setImplementation(dismiss, (IMP)PermissionDismiss);
    for (NSNumber *accepted in @[@NO, @YES]) {
        PermissionPage *page = [[PermissionPage alloc] initWithFrame:CGRectZero];
        __block NSUInteger replies = 0;
        [page explainMediaPermissions:@[AVMediaTypeVideo] fileCapture:NO completion:^(BOOL value) { Require(value == accepted.boolValue, @"Dismissal changed explanation result"); replies++; }];
        delayedPermissionAlert = page.permissionExplanation;
        delayedPermissionPresenter = page.permissionPresenter;
        [page finishPermissionExplanation:delayedPermissionAlert accepted:accepted.boolValue];
        Require(page.permissionExplanation == nil && replies == 0 && permissionDismissalCompletion, @"Explanation must detach old state but await real dismissal before completing");
        [page explainMediaPermissions:@[AVMediaTypeAudio] fileCapture:NO completion:^(BOOL value) {}];
        UIAlertController *fresh = page.permissionExplanation;
        permissionDismissalCompletion(); permissionDismissalCompletion = nil;
        [page finishPermissionExplanation:delayedPermissionAlert accepted:YES];
        Require(replies == 1 && page.permissionExplanation == fresh, @"Late dismissal must settle once and preserve the new explanation");
        delayedPermissionAlert = nil; delayedPermissionPresenter = nil;
        [page hrv_removeFromSuperview];
    }
    method_setImplementation(presenter, originalPermissionPresenter);
    method_setImplementation(dismiss, originalPermissionDismiss);
    puts("PASS: Native permission explanation Chinese/English fallback and delayed dismissal ordering/reentry (UIKit presentation fixtures)");
}
static AVAuthorizationStatus capturePermissionStatus;
static BOOL microphoneDenied;
static AVAuthorizationStatus CapturePermissionStatus(id target, SEL selector, AVMediaType mediaType) { return microphoneDenied && [mediaType isEqual:AVMediaTypeAudio] ? AVAuthorizationStatusDenied : capturePermissionStatus; }
static BOOL CompleteHostExplanation(GYWebView *page, NSString *requestId, id accepted) {
    __block BOOL received = NO, result = NO;
    NSDictionary *value = @{@"requestId": requestId ?: @"", @"accepted": accepted ?: NSNull.null};
    [page hrv_callWithMethod:@"completePermissionExplanation" params:RequestJSON(value) callback:^(id response) {
        RequireBoolean(response[@"result"], [response[@"result"] boolValue], @"Host explanation receipt");
        received = YES; result = [response[@"result"] boolValue];
    }];
    Require(received, @"Host explanation command must always return a receipt");
    return result;
}
@interface HostFileProvider : NSObject <GYWebFileSelectionProvider>
@property(nonatomic, copy) void (^reply)(NSArray<NSURL *> *, NSString *, NSArray<NSString *> *, dispatch_block_t);
@property(nonatomic) NSUInteger selections;
@property(nonatomic) BOOL capture;
@end
@implementation HostFileProvider
- (void)selectFiles:(NSArray<NSString *> *)types multiple:(BOOL)multiple capture:(BOOL)capture presenter:(UIViewController *)presenter completion:(void (^)(NSArray<NSURL *> *, NSString *, NSArray<NSString *> *, dispatch_block_t))completion { self.selections++; self.capture = capture; self.reply = completion; }
- (void)cancelFileSelection { self.reply = nil; }
@end
static void CheckBackgroundFileMetadata(void) {
    for (NSNumber *capture in @[@NO, @YES]) {
        PermissionPage *page = [[PermissionPage alloc] initWithFrame:CGRectZero];
        FileInputWebView *owner = [[FileInputWebView alloc] initWithFrame:CGRectZero]; page.webView = owner;
        [page hrv_setPropWithKey:@"pageOwnerActive" propValue:@YES];
        HostFileProvider *provider = [HostFileProvider new]; page.fileSelectionProvider = provider;
        page.request = @{@"security": @{@"fileChooserEnabled": @YES, @"mediaCaptureEnabled": @YES, @"trustedOrigins": @{@"urls": @[@"https://safe.example"]}}};
        PermissionFrame *frame = [PermissionFrame new]; frame.probeWebView = owner;
        __block NSUInteger replies = 0;
        [page webView:owner runOpenPanelWithParameters:(WKOpenPanelParameters *)[FileInputParameters new] initiatedByFrame:(WKFrameInfo *)frame completionHandler:^(NSArray *files) { Require(!files, @"Cancelled metadata fixture returned files"); replies++; }];
        Require(owner.metadataReply != nil, @"Production picker did not read metadata");
        [page hrv_setPropWithKey:@"visible" propValue:@NO];
        owner.metadataReply(RequestJSON(@{@"accept": @"image/png", @"capture": capture}), nil); owner.metadataReply = nil;
        Require(provider.selections == 0 && replies == 0 && page.pendingFilePickerAction != nil && !page.permissionExplanation, @"Background metadata result opened new picker or cancelled owned request");
        capturePermissionStatus = AVAuthorizationStatusAuthorized;
        [page hrv_setPropWithKey:@"visible" propValue:@YES];
        Require(provider.selections == 1 && provider.capture == capture.boolValue, @"Foreground did not resume the owned picker action once");
        [page cancelFilePicker]; Require(replies == 1, @"Metadata fixture did not settle once");
        page.webView = nil; [page hrv_removeFromSuperview];
    }
    puts("PASS: Native owned background metadata preserves request and defers document/capture picker UI until visible (system/provider fixtures)");
}
static void CheckHostFileSelection(void) {
    Method statusMethod = class_getClassMethod(AVCaptureDevice.class, @selector(authorizationStatusForMediaType:));
    IMP oldStatus = method_setImplementation(statusMethod, (IMP)CapturePermissionStatus);
    CheckBackgroundFileMetadata();
    for (NSString *mode in @[@"selected", @"hidden", @"cancel", @"late", @"wrongType", @"oversize", @"denied", @"blocked", @"restricted", @"explanation"]) {
        PermissionPage *page = [[PermissionPage alloc] initWithFrame:CGRectZero];
        page.webView = [[UploadWebView alloc] initWithFrame:CGRectZero]; page.pageOwnerActive = @YES;
        HostFileProvider *provider = [HostFileProvider new]; page.fileSelectionProvider = provider;
        page.request = @{@"permissionPresentation": @"HOST", @"security": @{@"fileChooserEnabled": @YES, @"mediaCaptureEnabled": @YES, @"trustedOrigins": @{@"urls": @[@"https://safe.example"]}}};
        page.fileOrigin = @"https://safe.example"; page.fileTypes = @[UTTypePNG]; page.filePickerGeneration = page.callbackGeneration;
        __block NSUInteger replies = 0, releases = 0, settings = 0; __block NSDictionary *explanation;
        page.filePickerCompletion = ^(NSArray<NSURL *> *files) { replies++; Require((files != nil) == [@[@"selected", @"hidden"] containsObject:mode], @"Host result selection state was changed"); };
        page.onEvent = ^(id value) { if ([value[@"type"] isEqual:@"permissionSettingsRequired"]) settings++; if ([value[@"type"] isEqual:@"permissionExplanationRequested"]) explanation = value; };
        capturePermissionStatus = [mode isEqual:@"explanation"] ? AVAuthorizationStatusNotDetermined : AVAuthorizationStatusAuthorized;
        [page captureFile:page.webView];
        if ([mode isEqual:@"explanation"]) {
            Require(provider.selections == 0 && explanation, @"HOST explanation must precede native media selection");
            Require(CompleteHostExplanation(page, explanation[@"requestId"], @YES), @"HOST file explanation did not resume provider");
        }
        Require(provider.selections == 1 && provider.capture, @"Capture did not reach its per-view host provider");
        void (^reply)(NSArray *, NSString *, NSArray *, dispatch_block_t) = provider.reply;
        NSURL *file = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:[@"host-file-fixture" stringByAppendingPathExtension:[mode isEqual:@"wrongType"] ? @"txt" : @"png"]]];
        [@"fixture" writeToURL:file atomically:YES encoding:NSUTF8StringEncoding error:nil];
        if ([mode isEqual:@"oversize"]) { NSFileHandle *handle = [NSFileHandle fileHandleForWritingAtPath:file.path]; [handle truncateFileAtOffset:50 * 1024 * 1024 + 1]; [handle closeFile]; }
        dispatch_block_t release = ^{ releases++; [NSFileManager.defaultManager removeItemAtURL:file error:nil]; };
        if ([mode isEqual:@"hidden"]) [page hrv_setPropWithKey:@"visible" propValue:@NO];
        if ([mode isEqual:@"cancel"] || [mode isEqual:@"late"]) [page cancelFilePicker];
        if ([mode isEqual:@"late"]) { page.filePickerRevision++; page.filePickerGeneration = page.callbackGeneration; page.filePickerCompletion = ^(NSArray *files) { Require(!files, @"Old URL reached a new request"); replies++; }; }
        NSString *result = [@[@"denied", @"blocked", @"restricted"] containsObject:mode] ? mode : [mode isEqual:@"explanation"] ? @"cancelled" : @"selected";
        reply(@[file], result, @[@"CAMERA"], release);
        if ([mode isEqual:@"hidden"]) { Require(replies == 0 && releases == 0, @"Hidden result was delivered before host visibility"); [page hrv_setPropWithKey:@"visible" propValue:@YES]; }
        Require(replies == 1 && settings == ([mode isEqual:@"blocked"] ? 1 : 0), @"First denial/cancel/settings or once contract failed");
        if ([@[@"selected", @"hidden"] containsObject:mode]) { Require(releases == 0 && [NSFileManager.defaultManager fileExistsAtPath:file.path], @"Delivered media lease was released before document revocation"); [page cancelFilePicker]; Require(releases == 0, @"A later cancellation deleted accepted media"); }
        if ([mode isEqual:@"selected"]) { [page hrv_setPropWithKey:@"visible" propValue:@NO]; Require(releases == 0 && [NSFileManager.defaultManager fileExistsAtPath:file.path], @"Temporary owner-preserving hide deleted an accepted upload"); [page hrv_setPropWithKey:@"visible" propValue:@YES]; }
        if ([mode isEqual:@"late"]) [page cancelFilePicker];
        [page revokeFilePicker]; [page revokeFilePicker];
        Require(releases == 1 && ![NSFileManager.defaultManager fileExistsAtPath:file.path], @"Media owner release was lost or repeated");
        page.webView = nil;
    }
    PermissionPage *mixed = [[PermissionPage alloc] initWithFrame:CGRectZero];
    mixed.webView = [[UploadWebView alloc] initWithFrame:CGRectZero]; mixed.fileOrigin = @"https://safe.example"; mixed.fileTypes = @[UTTypeImage, UTTypeMovie]; mixed.filePickerGeneration = mixed.callbackGeneration;
    mixed.request = @{@"security": @{@"fileChooserEnabled": @YES, @"mediaCaptureEnabled": @YES, @"trustedOrigins": @{@"urls": @[@"https://safe.example"]}}};
    HostFileProvider *provider = [HostFileProvider new]; mixed.fileSelectionProvider = provider;
    mixed.filePickerCompletion = ^(NSArray *files) {};
    capturePermissionStatus = AVAuthorizationStatusAuthorized; microphoneDenied = YES;
    [mixed captureFile:mixed.webView];
    Require(mixed.captureChoice && provider.selections == 0, @"Mixed capture must choose photo/video before permissions");
    [mixed finishCaptureChoice:mixed.captureChoice video:NO owner:mixed.webView revision:mixed.filePickerRevision];
    Require(provider.selections == 1 && [mixed.fileTypes isEqual:@[UTTypeImage]] && !mixed.permissionExplanation, @"Mixed photo was blocked by denied microphone or requested video permissions");
    [mixed cancelFilePicker]; mixed.webView = nil; microphoneDenied = NO;
    method_setImplementation(statusMethod, oldStatus);
    puts("PASS: Neutral host file selection: HOST before native, first denial vs blocked settings, hidden delivery, MIME/50MiB, once, stale owner revision and media-owned lease release");
}
static void CheckHostPermissionExplanation(void) {
    GYWebView *validation = [[GYWebView alloc] initWithFrame:CGRectZero];
    NSMutableDictionary *request = [@{@"content": @{@"type": @"url", @"url": @"https://safe.example"}} mutableCopy];
    Require([validation validRequest:request], @"Missing permission presentation must keep the native default");
    for (id presentation in @[@"NATIVE", @"HOST", @"host", @YES, NSNull.null]) {
        request[@"permissionPresentation"] = presentation;
        Require([validation validRequest:request] == [@[@"NATIVE", @"HOST"] containsObject:presentation], @"Permission presentation wire accepted an invalid mode");
    }
    [request removeObjectForKey:@"permissionPresentation"];
    for (id sensitive in @[@YES, @NO, @1, @"true", NSNull.null]) {
        request[@"sensitiveDiagnostics"] = sensitive;
        Require([validation validRequest:request] == (sensitive == (__bridge id)kCFBooleanTrue || sensitive == (__bridge id)kCFBooleanFalse), @"Sensitive diagnostics must require a real JSON boolean");
    }
    PermissionRequestPage *sensitivePage = [[PermissionRequestPage alloc] initWithFrame:CGRectZero];
    request[@"sensitiveDiagnostics"] = @YES;
    [sensitivePage hrv_setPropWithKey:@"request" propValue:RequestJSON(request)];
    Require([sensitivePage.request[@"sensitiveDiagnostics"] boolValue], @"Sensitive protection must be set before native load");
    request[@"sensitiveDiagnostics"] = @NO;
    [sensitivePage hrv_setPropWithKey:@"request" propValue:RequestJSON(request)];
    Require([sensitivePage.request[@"sensitiveDiagnostics"] boolValue] && [sensitivePage.loadedRequest[@"sensitiveDiagnostics"] boolValue], @"Native request replacement must not downgrade sensitive diagnostics");
    [sensitivePage hrv_removeFromSuperview];
    [validation hrv_removeFromSuperview];
    for (NSNumber *accepted in @[@NO, @YES]) {
        PermissionPage *page = [[PermissionPage alloc] initWithFrame:CGRectZero];
        page.request = @{@"permissionPresentation": @"HOST"};
        __block NSDictionary *event;
        __block NSUInteger replies = 0, events = 0;
        page.onEvent = ^(id value) { event = JSONRoundTrip(value); events++; };
        [page explainMediaPermissions:@[AVMediaTypeVideo, AVMediaTypeAudio] fileCapture:NO completion:^(BOOL value) {
            Require(value == accepted.boolValue, @"Host explanation changed its answer"); replies++;
        }];
        NSString *requestId = event[@"requestId"];
        Require([event[@"type"] isEqual:@"permissionExplanationRequested"] && requestId.length &&
            [event[@"permissions"] isEqual:@[@"CAMERA", @"MICROPHONE"]] && !page.permissionExplanation && !page.permissionPresenter,
            @"HOST must emit wire capabilities without creating a native presenter");
        for (id invalid in @[@1, @"true", NSNull.null]) Require(!CompleteHostExplanation(page, requestId, invalid), @"Host explanation accepted a non-Boolean answer");
        Require(!CompleteHostExplanation(page, @"stale", accepted) && replies == 0, @"Stale host id completed a pending explanation");
        Require(CompleteHostExplanation(page, requestId, accepted) && replies == 1 && events == 1, @"Host answer must settle exactly once without a cancellation echo");
        Require(!CompleteHostExplanation(page, requestId, @YES) && replies == 1, @"Duplicate host answer settled twice");
        [page hrv_removeFromSuperview];
        Require(!CompleteHostExplanation(page, requestId, @YES), @"Released owner accepted a host answer");
    }
    for (NSString *mode in @[@"hide", @"navigate", @"stop", @"leave", @"file", @"release", @"reentrant"]) {
        PermissionPage *page = [[PermissionPage alloc] initWithFrame:CGRectZero];
        page.webView = [[UploadWebView alloc] initWithFrame:CGRectZero];
        page.request = @{@"permissionPresentation": @"HOST"};
        __block NSMutableArray *events = [NSMutableArray array];
        __block NSUInteger replies = 0, freshReplies = 0;
        __weak PermissionPage *weakPage = page;
        page.onEvent = ^(id value) {
            [events addObject:JSONRoundTrip(value)];
            if ([mode isEqual:@"reentrant"] && [value[@"type"] isEqual:@"permissionExplanationCancelled"])
                [weakPage explainMediaPermissions:@[AVMediaTypeAudio] fileCapture:NO completion:^(BOOL accepted) { freshReplies++; }];
        };
        [page explainMediaPermissions:@[AVMediaTypeVideo] fileCapture:YES completion:^(BOOL value) { Require(!value, @"Revoked HOST explanation was accepted"); replies++; }];
        NSString *old = page.permissionExplanationRequestId;
        if ([mode isEqual:@"hide"]) [page hrv_setPropWithKey:@"visible" propValue:@NO];
        else if ([mode isEqual:@"navigate"]) [page webView:page.webView didStartProvisionalNavigation:nil];
        else if ([mode isEqual:@"stop"]) [page hrv_callWithMethod:@"stopLoading" params:nil callback:nil];
        else if ([mode isEqual:@"leave"]) [page hrv_setPropWithKey:@"pageOwnerActive" propValue:@NO];
        else if ([mode isEqual:@"release"]) { page.webView = nil; [page hrv_removeFromSuperview]; }
        else [page cancelFilePicker];
        Require(replies == 1 && [events[1][@"type"] isEqual:@"permissionExplanationCancelled"] && [events[1][@"requestId"] isEqual:old], @"Lifecycle cancellation must notify HOST and settle once");
        Require(!CompleteHostExplanation(page, old, @YES) && replies == 1, @"Cancelled HOST explanation accepted a late answer");
        // 导航还会发 pageStarted；一次性约束针对说明事件，不把其他生命周期事件算成撤销。
        NSArray *cancelled = [events filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"type == %@", @"permissionExplanationCancelled"]];
        NSArray *requested = [events filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"type == %@", @"permissionExplanationRequested"]];
        Require(cancelled.count == 1 && [cancelled.firstObject[@"requestId"] isEqual:old], [NSString stringWithFormat:@"%@ must cancel only the old HOST id once: %@", mode, events]);
        Require(requested.count == ([mode isEqual:@"reentrant"] ? 2 : 1) && [requested.firstObject[@"requestId"] isEqual:old], @"Lifecycle cancellation changed the explanation request owner or count");
        if ([mode isEqual:@"reentrant"]) Require(page.permissionExplanationRequestId && ![page.permissionExplanationRequestId isEqual:old] &&
            [requested.lastObject[@"requestId"] isEqual:page.permissionExplanationRequestId] && [events[2][@"type"] isEqual:@"permissionExplanationRequested"] && freshReplies == 0,
            @"Old cancellation cleared or reordered a reentrant HOST explanation");
        page.onEvent = nil; page.webView = nil;
        [page hrv_removeFromSuperview];
    }
    for (NSNumber *policyOnly in @[@YES, @NO]) for (NSNumber *validOuter in @[@YES, @NO]) {
        PermissionRequestPage *page = [[PermissionRequestPage alloc] initWithFrame:CGRectZero];
        NSDictionary *initial = @{@"content": @{@"type": @"url", @"url": @"https://safe.example/initial"}, @"permissionPresentation": @"HOST"};
        NSMutableDictionary *replacement = [initial mutableCopy];
        if (policyOnly.boolValue) replacement[@"navigationPolicy"] = @{@"allowedOrigins": @[@"https://safe.example"]};
        else replacement[@"content"] = @{@"type": @"url", @"url": @"https://safe.example/reentrant"};
        [page hrv_setPropWithKey:@"request" propValue:RequestJSON(initial)];
        WKWebView *oldOwner = page.webView;
        __block WKWebView *freshOwner;
        __block NSString *freshId;
        __block NSUInteger cancellations = 0, replies = 0, freshReplies = 0;
        __weak PermissionRequestPage *weakPage = page;
        page.onEvent = ^(id event) {
            if (![event[@"type"] isEqual:@"permissionExplanationCancelled"]) return;
            cancellations++;
            [weakPage hrv_setPropWithKey:@"request" propValue:RequestJSON(replacement)];
            freshOwner = weakPage.webView;
            [weakPage explainMediaPermissions:@[AVMediaTypeAudio] fileCapture:NO completion:^(BOOL accepted) { freshReplies++; }];
            freshId = weakPage.permissionExplanationRequestId;
        };
        [page explainMediaPermissions:@[AVMediaTypeVideo] fileCapture:NO completion:^(BOOL accepted) { Require(!accepted, @"Replacing request accepted its old HOST explanation"); replies++; }];
        NSString *oldId = page.permissionExplanationRequestId;
        NSDictionary *outer = validOuter.boolValue ? @{@"content": @{@"type": @"url", @"url": @"https://safe.example/outer"}, @"permissionPresentation": @"HOST"} : @{};
        [page hrv_setPropWithKey:@"request" propValue:RequestJSON(outer)];
        Require(cancellations == 1 && replies == 1 && freshReplies == 0 && freshOwner && freshOwner != oldOwner && page.webView == freshOwner,
            @"Old request setter cleared the reentrant owner or HOST explanation");
        Require([page.request isEqual:replacement] && [page.loadedRequest isEqual:replacement] && page.loads == 2 && [page.permissionExplanationRequestId isEqual:freshId],
            @"Old request setter overwrote a reentrant content or navigationPolicy-only request");
        Require(!CompleteHostExplanation(page, oldId, @YES) && freshReplies == 0, @"Old request id completed the reentrant explanation");
        Require(CompleteHostExplanation(page, freshId, @YES) && freshReplies == 1, @"Reentrant HOST explanation did not remain usable");
        page.onEvent = nil;
        [page hrv_removeFromSuperview];
    }
    puts("PASS: HOST explanation wire: strict answers, confirmation/decline, stale/duplicate receipts, lifecycle cancellation, release and event reentry");
}
static void CheckHostMediaPermissionContinuation(void) {
    Method status = class_getClassMethod(AVCaptureDevice.class, @selector(authorizationStatusForMediaType:));
    IMP originalStatus = method_setImplementation(status, (IMP)CapturePermissionStatus);
    for (NSString *mode in @[@"accept", @"decline", @"denied", @"restricted", @"frame", @"child", @"source", @"owner", @"hidden", @"inactive", @"generation", @"sync"]) {
        PermissionPage *page = [[PermissionPage alloc] initWithFrame:CGRectZero];
        WKWebView *owner = [[UploadWebView alloc] initWithFrame:CGRectZero]; page.webView = owner;
        page.request = @{@"permissionPresentation": @"HOST", @"security": @{@"mediaCaptureEnabled": @YES, @"trustedOrigins": @{@"urls": @[@"https://safe.example"]}}};
        PermissionFrame *frame = [PermissionFrame new]; frame.probeWebView = owner;
        capturePermissionStatus = AVAuthorizationStatusNotDetermined;
        __block NSUInteger replies = 0, settings = 0, explanations = 0;
        __block WKPermissionDecision decision = WKPermissionDecisionGrant;
        __weak PermissionPage *weakPage = page;
        page.onEvent = ^(id event) {
            if ([event[@"type"] isEqual:@"permissionSettingsRequired"]) settings++;
            if ([event[@"type"] isEqual:@"permissionExplanationRequested"]) {
                explanations++;
                Require([event[@"permissions"] isEqual:@[@"CAMERA", @"MICROPHONE"]], @"WebRTC HOST lost native media capabilities");
                if ([mode isEqual:@"sync"]) Require(CompleteHostExplanation(weakPage, event[@"requestId"], @YES), @"Synchronous HOST answer failed");
            }
        };
        [page webView:owner requestMediaCapturePermissionForOrigin:(WKSecurityOrigin *)[PermissionOrigin new] initiatedByFrame:(WKFrameInfo *)frame type:WKMediaCaptureTypeCameraAndMicrophone decisionHandler:^(WKPermissionDecision value) { replies++; decision = value; }];
        NSString *requestId = page.permissionExplanationRequestId;
        if (![mode isEqual:@"sync"]) {
            Require(replies == 0 && requestId.length, @"WebRTC must wait for HOST explanation");
            __block NSUInteger concurrentReplies = 0;
            [page webView:owner requestMediaCapturePermissionForOrigin:(WKSecurityOrigin *)[PermissionOrigin new] initiatedByFrame:(WKFrameInfo *)frame type:WKMediaCaptureTypeCamera decisionHandler:^(WKPermissionDecision value) { Require(value == WKPermissionDecisionDeny, @"Concurrent media request replaced HOST owner"); concurrentReplies++; }];
            Require(concurrentReplies == 1 && [requestId isEqual:page.permissionExplanationRequestId], @"Concurrent media request displaced the explanation");
            if ([mode isEqual:@"denied"]) capturePermissionStatus = AVAuthorizationStatusDenied;
            if ([mode isEqual:@"restricted"]) capturePermissionStatus = AVAuthorizationStatusRestricted;
            if ([mode isEqual:@"frame"]) frame.probeURL = @"https://safe.example/changed";
            if ([mode isEqual:@"child"]) frame.childFrame = YES;
            if ([mode isEqual:@"source"]) page.request = @{@"permissionPresentation": @"HOST", @"security": @{@"mediaCaptureEnabled": @NO}};
            if ([mode isEqual:@"owner"]) frame.probeWebView = [[UploadWebView alloc] initWithFrame:CGRectZero];
            if ([mode isEqual:@"hidden"]) page.pageVisible = NO;
            if ([mode isEqual:@"inactive"]) page.pageOwnerActive = @NO;
            if ([mode isEqual:@"generation"]) page.callbackGeneration++;
            Require(CompleteHostExplanation(page, requestId, [mode isEqual:@"decline"] ? @NO : @YES), @"Current HOST receipt failed");
            Require(!CompleteHostExplanation(page, requestId, @YES), @"WebRTC accepted duplicate HOST answer");
        }
        Require(replies == 1 && explanations == 1 && settings == ([mode isEqual:@"denied"] ? 1 : 0), @"WebRTC HOST continuation did not settle or inspect current AV status");
        Require(decision == ([@[@"accept", @"sync"] containsObject:mode] ? WKPermissionDecisionPrompt : WKPermissionDecisionDeny), @"HOST confirmation bypassed WebKit Prompt or current frame/source/owner/visibility checks");
        page.onEvent = nil; page.webView = nil; [page hrv_removeFromSuperview];
    }
    method_setImplementation(status, originalStatus);
    puts("PASS: HOST WebRTC continuations retain real frame/source/owner/AV authorization, cancellation and reentry gates");
}
static void CheckGeolocationPermissionContinuation(void) {
#if __IPHONE_OS_VERSION_MAX_ALLOWED >= 270000
    if (@available(iOS 27.0, *)) {
        for (NSString *mode in @[@"accept", @"child", @"decline", @"cross", @"disabled", @"hidden", @"inactive", @"owner", @"generation", @"cancel"]) {
            PermissionPage *page = [[PermissionPage alloc] initWithFrame:CGRectZero];
            WKWebView *owner = [[UploadWebView alloc] initWithFrame:CGRectZero]; page.webView = owner;
            page.request = @{@"permissionPresentation": @"HOST", @"security": @{@"geolocationEnabled": @YES, @"trustedOrigins": @{@"urls": @[@"https://safe.example"]}}};
            PermissionFrame *frame = [PermissionFrame new]; frame.probeWebView = owner;
            if ([mode isEqual:@"child"]) frame.childFrame = YES;
            if ([mode isEqual:@"cross"]) frame.probeURL = @"https://other.example/page";
            if ([mode isEqual:@"disabled"]) page.request = @{@"security": @{}};
            __block NSUInteger replies = 0, explanations = 0;
            __block WKPermissionDecision decision = WKPermissionDecisionGrant;
            page.onEvent = ^(id event) { if ([event[@"type"] isEqual:@"permissionExplanationRequested"]) {
                explanations++; Require([event[@"permissions"] isEqual:@[@"LOCATION"]], @"Geolocation HOST lost LOCATION purpose");
            }};
            [page webView:owner requestGeolocationPermissionForOrigin:(WKSecurityOrigin *)[PermissionOrigin new] initiatedByFrame:(WKFrameInfo *)frame decisionHandler:^(WKPermissionDecision value) { replies++; decision = value; }];
            NSString *requestId = page.permissionExplanationRequestId;
            if (requestId) {
                if ([mode isEqual:@"hidden"]) page.pageVisible = NO;
                if ([mode isEqual:@"inactive"]) page.pageOwnerActive = @NO;
                if ([mode isEqual:@"owner"]) frame.probeWebView = [[UploadWebView alloc] initWithFrame:CGRectZero];
                if ([mode isEqual:@"generation"]) page.callbackGeneration++;
                if ([mode isEqual:@"cancel"]) [page hrv_setPropWithKey:@"visible" propValue:@NO];
                else Require(CompleteHostExplanation(page, requestId, [mode isEqual:@"decline"] ? @NO : @YES), @"Current geolocation HOST receipt failed");
                Require(!CompleteHostExplanation(page, requestId, @YES), @"Old geolocation HOST receipt was accepted twice");
            }
            Require(replies == 1, @"Geolocation request must settle exactly once");
            Require(decision == ([@[@"accept", @"child"] containsObject:mode] ? WKPermissionDecisionPrompt : WKPermissionDecisionDeny), @"Geolocation bypassed WebKit Prompt or current owner/source/visibility gates");
            Require(explanations == ([@[@"cross", @"disabled"] containsObject:mode] ? 0 : 1), @"Invalid geolocation requested system explanation");
            page.onEvent = nil; page.webView = nil; [page hrv_removeFromSuperview];
        }
        puts("PASS: HOST geolocation continuation preserves same-origin frames, native owner/generation, one-shot cancellation and WebKit Prompt (iOS27+)");
    }
#endif
}
static void CheckWebRTCPermissionSettings(void) {
    Method status = class_getClassMethod(AVCaptureDevice.class, @selector(authorizationStatusForMediaType:));
    IMP original = method_setImplementation(status, (IMP)CapturePermissionStatus);
    for (NSString *mode in @[@"camera", @"microphone", @"both", @"restricted", @"authorized", @"undetermined", @"cancel", @"hidden", @"ownedHidden", @"inactive", @"oldFrame", @"oldOwner", @"childFrame", @"reentrant", @"hideExplanation", @"navigateExplanation", @"cancelReentrant", @"changedDenied"]) {
        PermissionPage *page = [[PermissionPage alloc] initWithFrame:CGRectZero];
        WKWebView *owner = [[UploadWebView alloc] initWithFrame:CGRectZero]; page.webView = owner;
        page.request = @{@"security": @{@"mediaCaptureEnabled": @YES, @"trustedOrigins": @{@"urls": @[@"https://safe.example"]}}};
        PermissionFrame *frame = [PermissionFrame new]; frame.probeWebView = owner;
        if ([mode isEqual:@"oldFrame"]) frame.probeURL = @"https://safe.example/old";
        if ([mode isEqual:@"oldOwner"]) page.webView = [[UploadWebView alloc] initWithFrame:CGRectZero];
        if ([mode isEqual:@"childFrame"]) frame.childFrame = YES;
        if ([mode isEqual:@"hidden"] || [mode isEqual:@"ownedHidden"]) page.pageVisible = NO;
        if ([mode isEqual:@"ownedHidden"]) page.pageOwnerActive = @YES;
        if ([mode isEqual:@"inactive"]) page.pageOwnerActive = @NO;
        capturePermissionStatus = [mode isEqual:@"restricted"] ? AVAuthorizationStatusRestricted : [mode isEqual:@"authorized"] ? AVAuthorizationStatusAuthorized : ([@[@"undetermined", @"cancel", @"hideExplanation", @"navigateExplanation", @"cancelReentrant", @"changedDenied"] containsObject:mode] ? AVAuthorizationStatusNotDetermined : AVAuthorizationStatusDenied);
        __block NSUInteger events = 0, replies = 0, freshReplies = 0;
        __block NSDictionary *event;
        __block WKPermissionDecision result = WKPermissionDecisionGrant;
        __weak PermissionPage *weakPage = page;
        page.onEvent = ^(id value) {
            if (![value[@"type"] isEqual:@"permissionSettingsRequired"]) return;
            events++; event = value;
            if ([mode isEqual:@"reentrant"]) {
                weakPage.callbackGeneration++;
                weakPage.webView = [[UploadWebView alloc] initWithFrame:CGRectZero];
                capturePermissionStatus = AVAuthorizationStatusNotDetermined;
                [weakPage explainMediaPermissions:@[AVMediaTypeVideo] fileCapture:NO completion:^(BOOL accepted) { freshReplies++; }];
            }
        };
        WKMediaCaptureType type = [mode isEqual:@"microphone"] ? WKMediaCaptureTypeMicrophone : [mode isEqual:@"both"] ? WKMediaCaptureTypeCameraAndMicrophone : WKMediaCaptureTypeCamera;
        [page webView:owner requestMediaCapturePermissionForOrigin:(WKSecurityOrigin *)[PermissionOrigin new] initiatedByFrame:(WKFrameInfo *)frame type:type decisionHandler:^(WKPermissionDecision value) {
            replies++; result = value;
            if ([mode isEqual:@"cancelReentrant"]) [weakPage explainMediaPermissions:@[AVMediaTypeAudio] fileCapture:NO completion:^(BOOL accepted) { freshReplies++; }];
        }];
        UIAlertController *alert = page.permissionExplanation;
        if ([@[@"undetermined", @"cancel", @"hideExplanation", @"navigateExplanation", @"cancelReentrant", @"changedDenied"] containsObject:mode]) {
            Require(alert && replies == 0 && alert.actions.count == 2 && [alert.message containsString:[NSLocale.preferredLanguages.firstObject.lowercaseString hasPrefix:@"zh"] ? @"相机" : @"Camera"], @"WebRTC must explain the requested capability before WebKit Prompt");
            if ([mode isEqual:@"hideExplanation"]) [page hrv_setPropWithKey:@"visible" propValue:@NO];
            else if ([mode isEqual:@"navigateExplanation"]) [page webView:owner didStartProvisionalNavigation:nil];
            else {
                if ([mode isEqual:@"changedDenied"]) capturePermissionStatus = AVAuthorizationStatusDenied;
                [page finishPermissionExplanation:alert accepted:[@[@"undetermined", @"changedDenied"] containsObject:mode]];
            }
            [page finishPermissionExplanation:alert accepted:YES];
            if ([mode isEqual:@"cancel"]) {
                [page explainMediaPermissions:@[AVMediaTypeVideo] fileCapture:NO completion:^(BOOL accepted) { freshReplies++; }];
                Require(page.permissionExplanation != nil, @"Cancelling explanation must allow a later user request to explain again");
            }
        }
        BOOL settingsExpected = [@[@"camera", @"microphone", @"both", @"reentrant", @"changedDenied"] containsObject:mode];
        Require(events == (settingsExpected ? 1 : 0) && replies == 1, @"Only current visible OS denial may emit settings, and WebKit must settle once");
        if (settingsExpected) {
            NSArray *expected = [mode isEqual:@"both"] ? @[@"CAMERA", @"MICROPHONE"] : @[[mode isEqual:@"microphone"] ? @"MICROPHONE" : @"CAMERA"];
            Require([event[@"type"] isEqual:@"permissionSettingsRequired"] && [event[@"permissions"] isEqual:expected], @"WebRTC settings capabilities must match the native request");
        }
        Require(result == ([@[@"authorized", @"undetermined"] containsObject:mode] ? WKPermissionDecisionPrompt : WKPermissionDecisionDeny), @"WebKit must retain site consent; OS denial/restriction or cancelled explanations must deny");
        if ([@[@"reentrant", @"cancelReentrant"] containsObject:mode]) Require(page.permissionExplanation && freshReplies == 0, @"Old request cleanup cancelled a reentrant explanation");
        page.onEvent = nil;
        page.webView = nil;
        [page hrv_removeFromSuperview];
    }
    method_setImplementation(status, original);
    puts("PASS: Native WebRTC permission wire: OS denial/restriction, WebKit Prompt, explanation confirmation/cancellation/retry, owner/frame/visibility gates and reentry (system authorization fixtures)");
}
static void CheckPictureInPictureScriptWire(void) {
    GYWebView *page = [[GYWebView alloc] initWithFrame:CGRectMake(0, 0, 200, 200)];
    [page hrv_setPropWithKey:@"pictureInPicturePageActive" propValue:@YES];
    [page hrv_setPropWithKey:@"request" propValue:RequestJSON(@{
        @"content": @{@"type": @"html", @"html": @"<html><body><video id='video'></video></body></html>", @"baseUrl": @"https://safe.example/video"},
        @"settings": @{@"javaScriptEnabled": @YES}})];
    WKWebView *owner = page.webView;
    WaitUntil(^BOOL { return !owner.loading && [Evaluate(owner, @"Boolean(document.getElementById('video'))") boolValue]; }, @"PiP script fixture failed to load");
    Require([Evaluate(owner, @"typeof window.webkit.messageHandlers.ComposeWebViewMedia === 'undefined'") boolValue], @"The webpage must not access the isolated media handler");
    __block BOOL entered = NO; __block NSError *failure;
    [owner evaluateJavaScript:@"const v=document.getElementById('video');Object.defineProperty(v,'webkitPresentationMode',{value:'picture-in-picture',configurable:true});v.dispatchEvent(new Event('webkitpresentationmodechanged'));true"
        inFrame:nil inContentWorld:WKContentWorld.defaultClientWorld completionHandler:^(id value, NSError *error) { entered = YES; failure = error; }];
    WaitUntil(^BOOL { return entered; }, @"Isolated PiP event fixture timed out");
    Require(!failure, @"Isolated PiP event fixture failed");
    WaitUntil(^BOOL { return [[page valueForKey:@"pictureInPictureFrameId"] length] > 0; }, @"Production isolated script did not deliver PiP state");
    NSString *oldToken = [page valueForKey:@"pictureInPictureDocumentToken"];
    [page hrv_setPropWithKey:@"visible" propValue:@NO];
    Require([[page valueForKey:@"pictureInPictureDocumentToken"] isEqual:oldToken], @"Background Bridge revocation must retain the media document identity");
    [page hrv_setPropWithKey:@"request" propValue:RequestJSON(@{
        @"content": @{@"type": @"html", @"html": @"<html><body>next</body></html>", @"baseUrl": @"https://safe.example/next"}})];
    SendPictureInPicture(page, @"old-document", YES, oldToken);
    Require([page valueForKey:@"pictureInPictureFrameId"] == nil, @"Replaced documents must reject late media messages");
    [page hrv_removeFromSuperview];
    puts("PASS: Real WKWebView isolated media handler, production event delivery, hidden document identity and replacement revocation (synthetic PiP DOM state, no system PiP UI)");
}
static void CheckNativeCommandCancellation(NSDictionary *request, NSString *otherURL) {
    NSArray *modes = getenv("WEBVIEW_STOP_ONLY") ? @[@"stopLoading", @"reentrantStop"] : @[@"hide", @"request", @"release", @"reload", @"stopLoading", @"reentrantHide", @"reentrantStop"];
    for (NSString *mode in modes) {
        GYWebView *view = [[GYWebView alloc] initWithFrame:CGRectMake(0, 0, 200, 200)];
        [view hrv_setPropWithKey:@"request" propValue:RequestJSON(request)];
        WKWebView *old = view.webView;
        NSString *initialURL = request[@"content"][@"url"];
        WaitUntil(^BOOL { return !old.loading && [old.URL.absoluteString isEqual:initialURL]; }, @"Cancellation fixture initial page failed");
        [old loadRequest:[NSURLRequest requestWithURL:[NSURL URLWithString:otherURL]]];
        WaitUntil(^BOOL { return !old.loading && [old.URL.absoluteString isEqual:otherURL]; }, @"Cancellation fixture history page failed");
        Require(old.canGoBack, @"Cancellation fixture has no backward history");
        // 控制真实 WK JS Promise 的完成时机；此用例验证回执生命周期，不声称发生真实全屏 UI。
        Evaluate(old, @"window.__nativeFullscreen=true;window.__nativeExitEntered=false;window.__nativeExitPromise=new Promise(function(resolve,reject){window.__finishNativeExit=function(success){window.__nativeFullscreen=false;success?resolve():reject(new Error('late failure'));};});Object.defineProperty(document,'fullscreenElement',{configurable:true,get:function(){return window.__nativeFullscreen?document.body:null;}});document.exitFullscreen=function(){window.__nativeExitEntered=true;return window.__nativeExitPromise;};true");
        view.fullscreen = YES;
        NSMutableDictionary *replacement = [request mutableCopy];
        replacement[@"content"] = @{@"type": @"html", @"html": @"<html><body>replacement</body></html>", @"baseUrl": @"https://safe.example/replacement"};
        __block NSUInteger count = 0;
        [view hrv_callWithMethod:@"goBack" params:nil callback:^(id result) {
            count++; RequireBoolean(result[@"result"], NO, @"Cancelled native command result");
            if ([mode isEqual:@"reentrantHide"] || [mode isEqual:@"reentrantStop"]) [view hrv_setPropWithKey:@"request" propValue:RequestJSON(replacement)];
        }];
        Require([Evaluate(old, @"window.__nativeExitEntered === true") boolValue], @"Production fullscreen script did not await real WebKit Promise");
        if ([mode isEqual:@"hide"] || [mode isEqual:@"reentrantHide"]) [view hrv_setPropWithKey:@"visible" propValue:@NO];
        else if ([mode isEqual:@"request"]) [view hrv_setPropWithKey:@"request" propValue:RequestJSON(replacement)];
        else if ([mode isEqual:@"reload"]) [view hrv_callWithMethod:@"reload" params:nil callback:nil];
        else if ([mode isEqual:@"stopLoading"] || [mode isEqual:@"reentrantStop"]) [view hrv_callWithMethod:@"stopLoading" params:nil callback:nil];
        else [view hrv_removeFromSuperview];
        Require(count == 1, @"Owner invalidation must synchronously deliver one false terminal result");
        WKWebView *current = view.webView;
        NSString *token = view.documentToken;
        NSUInteger generation = view.callbackGeneration;
        if (current && current != old) WaitUntil(^BOOL { return !current.loading && current.URL != nil; }, @"Replacement owner did not finish loading");
        // pageStarted 对新 owner 合法推进 generation，在晚完成前记录最终新状态。
        token = view.documentToken; generation = view.callbackGeneration;
        NSString *currentURL = current.URL.absoluteString;
        Evaluate(old, [mode isEqual:@"hide"] ? @"window.__finishNativeExit(true);true" : @"window.__finishNativeExit(false);true");
        NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:0.5];
        while (deadline.timeIntervalSinceNow > 0) [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
        Require(count == 1 && [old.URL.absoluteString isEqual:otherURL], @"Late cancelled fullscreen callback repeated result or navigated old history");
        Require(view.webView == current && view.callbackGeneration == generation && (!token || [token isEqual:view.documentToken]) && (!currentURL || [currentURL isEqual:current.URL.absoluteString]), @"Late cancelled command changed current owner state");
        [view hrv_removeFromSuperview];
    }
}
static void CheckNavigationOwnerReplacement(NSDictionary *request) {
    for (NSString *mode in @[@"create", @"delegate"]) {
        GYWebView *view = [[GYWebView alloc] initWithFrame:CGRectMake(0, 0, 200, 200)];
        NSMutableDictionary *replacement = [request mutableCopy];
        replacement[@"content"] = @{@"type": @"html", @"html": @"<html><body>replacement</body></html>", @"baseUrl": @"https://safe.example/reentrant"};
        __block BOOL replaced = NO; __block NSUInteger messages = 0;
        __weak GYWebView *weakView = view;
        [view hrv_setPropWithKey:@"onEvent" propValue:^(id event) {
            if ([event[@"type"] isEqual:@"pageMessage"]) messages++;
            if (!replaced && [event[@"type"] isEqual:@"navigation"] && ([mode isEqual:@"create"] || weakView.webView)) {
                replaced = YES;
                [weakView hrv_setPropWithKey:@"request" propValue:RequestJSON(replacement)];
            }
        }];
        [view hrv_setPropWithKey:@"request" propValue:RequestJSON(request)];
        WaitUntil(^BOOL { return replaced && messages > 0 && !view.webView.loading; }, @"Reentrant native navigation event revoked or replaced the new owner's channel");
        Require([view.webView.URL.absoluteString isEqual:@"https://safe.example/reentrant"] && !view.pageMessageRevoked && messages == 1, @"Old navigation continued against the reentrant owner");
        [view hrv_removeFromSuperview];
    }
}

static void CheckHtmlContent(void) {
    NSUInteger fixtureIndex = 0;
    for (NSDictionary *fixture in @[@{@"encoding": @"UTF-8", @"html": @"中文 <script>window.mimeExecuted=true</script>"},
            @{@"encoding": @"UTF-8", @"mime": @"text/html", @"html": @"中文 <script>window.mimeExecuted=true</script>"},
            @{@"encoding": @"ISO-8859-1", @"html": @"Café <b>literal</b>"},
            @{@"encoding": @"unknown-fixture-charset", @"html": @"text", @"error": @YES},
            @{@"encoding": @"US-ASCII", @"html": @"中文", @"error": @YES},
            @{@"encoding": @"UTF-8", @"html": @" \n", @"error": @YES, @"errorKind": @"EMPTY_CONTENT"},
            @{@"encoding": @"UTF-8", @"html": @"same history", @"base": @"https://safe.example/page", @"history": @"https://safe.example/page"},
            @{@"encoding": @"UTF-8", @"html": @"different history", @"base": @"https://safe.example/page", @"history": @"https://safe.example/other", @"error": @YES},
            @{@"encoding": @"UTF-8", @"html": @"foreign history", @"base": @"https://safe.example/page", @"history": @"https://foreign.example/", @"error": @YES}]) {
        printf("PHASE: HTML fixture %lu MIME=%s encoding=%s\n", (unsigned long)++fixtureIndex,
            [fixture[@"mime"] ?: @"text/plain" UTF8String], [fixture[@"encoding"] UTF8String]);
        GYWebView *view = [[GYWebView alloc] initWithFrame:CGRectMake(0, 0, 100, 100)];
        [UIApplication.sharedApplication.keyWindow.rootViewController.view addSubview:view];
        __block BOOL finished = NO, failed = NO;
        __block NSString *failureKind;
        [view hrv_setPropWithKey:@"onEvent" propValue:^(id event) {
            if ([event[@"type"] isEqual:@"pageFinished"]) finished = YES;
            if ([event[@"type"] isEqual:@"loadFailed"]) {
                fprintf(stderr, "EVENT: HTML fixture %lu %s\n", (unsigned long)fixtureIndex, [event description].UTF8String);
                failureKind = event[@"kind"]; failed = YES;
            }
        }];
        [view hrv_setPropWithKey:@"request" propValue:RequestJSON(@{@"content": @{@"type": @"html", @"html": fixture[@"html"], @"baseUrl": fixture[@"base"] ?: NSNull.null, @"historyUrl": fixture[@"history"] ?: NSNull.null, @"mimeType": fixture[@"mime"] ?: @"text/plain", @"encoding": fixture[@"encoding"]}, @"settings": @{@"javaScriptEnabled": @YES}})];
        WaitUntil(^BOOL { return finished || failed; }, @"HTML MIME fixture never finished");
        Require(failed == [fixture[@"error"] boolValue], @"Invalid or lossy charset was falsely accepted");
        if (failed) Require([failureKind isEqual:fixture[@"errorKind"] ?: @"LOAD_EXCEPTION"], @"Unexpected HTML failure kind");
        if (!failed) {
            BOOL html = [fixture[@"mime"] isEqual:@"text/html"];
            Require([Evaluate(view.webView, @"document.contentType") isEqual:html ? @"text/html" : @"text/plain"], @"Declared HTML MIME was ignored");
            Require([Evaluate(view.webView, @"document.body.innerText") containsString:html ? @"中文" : fixture[@"html"]], @"Declared charset changed content");
            Require([Evaluate(view.webView, @"window.mimeExecuted === true") boolValue] == html, @"MIME script execution policy changed");
        }
        [view hrv_removeFromSuperview];
    }
}

static void CheckFullscreenWithoutContentJavaScript(void) {
    NSString *initial = NSProcessInfo.processInfo.environment[@"WEBVIEW_WIRE_PAGE_URL"];
    NSString *other = [[[NSURL URLWithString:initial] URLByDeletingLastPathComponent].absoluteString stringByAppendingString:@"other"];
    NSString *movie = [[NSData dataWithContentsOfURL:[NSBundle.mainBundle URLForResource:@"capture" withExtension:@"mov"]] base64EncodedStringWithOptions:0];
    Require(initial.length && movie.length, @"Fullscreen fixture requires page URL and movie");
    GYWebView *view = [[GYWebView alloc] initWithFrame:UIScreen.mainScreen.bounds];
    [UIApplication.sharedApplication.keyWindow.rootViewController.view addSubview:view];
    __block BOOL fullscreen = NO;
    [view hrv_setPropWithKey:@"onEvent" propValue:^(id event) {
        if ([event[@"type"] isEqual:@"fullscreenChanged"]) fullscreen = [event[@"isFullscreen"] boolValue];
        if ([event[@"type"] isEqual:@"loadFailed"]) fprintf(stderr, "EVENT: %s\n", [event description].UTF8String);
    }];
    [view hrv_setPropWithKey:@"request" propValue:RequestJSON(@{@"content": @{@"type": @"url", @"url": initial}, @"settings": @{@"javaScriptEnabled": @NO}})];
    WKWebView *owner = view.webView;
    puts("PHASE: Fullscreen initial document");
    WaitUntil(^BOOL { return !owner.loading && [owner.URL.absoluteString isEqual:initial]; }, @"Fullscreen initial document failed");
    [owner loadRequest:[NSURLRequest requestWithURL:[NSURL URLWithString:other]]];
    WaitUntil(^BOOL { return !owner.loading && [owner.URL.absoluteString isEqual:other]; }, @"Fullscreen history document failed");
    Require(owner.canGoBack, @"Fullscreen fixture did not create backward history");
    Require(![Evaluate(owner, @"window.contentScriptExecuted === true") boolValue], @"Disabled page JavaScript executed");
    Evaluate(owner, [NSString stringWithFormat:@"var video=document.createElement('video');video.controls=true;video.src='data:video/quicktime;base64,%@';document.body.appendChild(video);true", movie]);
    WaitUntil(^BOOL { return [Evaluate(owner, @"video.readyState >= 1 && video.webkitSupportsFullscreen") boolValue]; }, @"Native video fullscreen unavailable");
    for (NSString *command in @[@"exitFullscreen", @"goBack"]) {
        printf("PHASE: Fullscreen %s enter\n", command.UTF8String);
        // UIKit 已完成动画时 WebKit 模式切换仍可能未确认；仅重试原生进入 setup。
        WaitUntil(^BOOL { return [Evaluate(owner, @"try { video.webkitEnterFullscreen(); } catch(error) { if(error.name !== 'InvalidStateError') throw error; } video.webkitDisplayingFullscreen") boolValue]; }, @"Real native video did not enter fullscreen");
        WaitUntil(^BOOL { return fullscreen; }, @"JS-disabled native fullscreen event was not observed");
        // 视频状态事件早于 UIKit 动画完成；播放器由 WebKit 的独立 window 呈现。
        __block UIViewController *player = nil;
        WaitUntil(^BOOL {
            for (UIWindow *window in UIApplication.sharedApplication.windows) {
                if (window.hidden) continue;
                UIViewController *controller = window.rootViewController.presentedViewController;
                if (controller && !controller.beingPresented && !controller.beingDismissed && !controller.transitionCoordinator) { player = controller; return YES; }
            }
            return NO;
        }, @"Native video presentation did not complete");
        __block NSInteger replies = 0; __block BOOL consumed = NO;
        [view hrv_callWithMethod:command params:nil callback:^(id value) { replies++; consumed = [value[@"result"] boolValue]; }];
        WaitUntil(^BOOL { return replies == 1 && !fullscreen; }, @"Native fullscreen exit did not settle");
        printf("PHASE: Fullscreen %s reply settled\n", command.UTF8String);
        Require(consumed && ![Evaluate(owner, @"video.webkitDisplayingFullscreen") boolValue], @"Fullscreen command did not exit real video");
        Require([owner.URL.absoluteString isEqual:other] && owner.canGoBack, @"Fullscreen command consumed backward history");
        WaitUntil(^BOOL { return !player.presentingViewController && !player.beingDismissed && !player.transitionCoordinator; }, @"Native video dismissal did not complete");
        printf("PHASE: Fullscreen %s dismissal completed\n", command.UTF8String);
    }
    [view hrv_removeFromSuperview];
    puts("PASS: Native JS-disabled real video fullscreen events, exitFullscreen and goBack preserve history; page script blocked");
}

@interface ServerTrustSpace : NSURLProtectionSpace
@property(nonatomic, assign) SecTrustRef fixtureTrust;
@end
@implementation ServerTrustSpace
- (SecTrustRef)serverTrust { return self.fixtureTrust; }
@end

static void CheckServerCertificatePolicy(void) {
    // 本地测试证书仅构造 serverTrust，不联网、不依赖其当前有效期。
    NSData *data = [[NSData alloc] initWithBase64EncodedString:@"MIICIDCCAcYCCQCs5OYwh7LW6DAKBggqhkjOPQQDAjAeMRwwGgYDVQQDDBN0bHMtZml4dHVyZS5pbnZhbGlkMB4XDTI2MTExMTAzMDI0N1oXDTI2MTExMjAzMDI0N1owHjEcMBoGA1UEAwwTdGxzLWZpeHR1cmUuaW52YWxpZDCCAUswggEDBgcqhkjOPQIBMIH3AgEBMCwGByqGSM49AQECIQD/////AAAAAQAAAAAAAAAAAAAAAP///////////////zBbBCD/////AAAAAQAAAAAAAAAAAAAAAP///////////////AQgWsY12Ko6k+ez671VdpiGvGUdBrDMU7D2O848PifSYEsDFQDEnTYIhucEk2pmeOETnSa3gZ9+kARBBGsX0fLhLEJH+Lzm5WOkQPJ3A32BLeszoPShOUXYmMKWT+NC4v4af5uO5+tKfA+eFivOM1drMV7Oy7ZAaDe/UfUCIQD/////AAAAAP//////////vOb6racXnoTzucrC/GMlUQIBAQNCAARs8rUVFz7IEOwyRdL2WvRSpo3IpafSbkzO1Oe1zFg5F+Yt88J6ShzrVb6rZs6kXVCl0Y8p8Uos/ToQGQdUN+8rMAoGCCqGSM49BAMCA0gAMEUCIQCWm6LQ5pdblE5+Z3MIlC1PFIexz/cSRzMEfpXcwfddxgIgN1JwGxkwlaVMlhQkXqYFG5R/VthWL8KJKRTpKGprFBU=" options:0];
    SecCertificateRef certificate = SecCertificateCreateWithData(NULL, (__bridge CFDataRef)data);
    SecPolicyRef policy = SecPolicyCreateSSL(true, CFSTR("tls-fixture.invalid"));
    SecTrustRef trust = NULL;
    Require(certificate && SecTrustCreateWithCertificates(certificate, policy, &trust) == errSecSuccess, @"TLS fixture trust creation failed");
    GYWebView *page = [GYWebView new];
    page.webView = [WKWebView new];
    WKWebView *old = [WKWebView new];
    for (id verify in @[NSNull.null, @YES, @NO]) {
        page.request = @{@"settings": verify == NSNull.null ? @{} : @{@"verifyServerCertificate": verify}};
        for (NSString *method in @[NSURLAuthenticationMethodServerTrust, NSURLAuthenticationMethodHTTPBasic, NSURLAuthenticationMethodClientCertificate]) {
            ServerTrustSpace *space = [[ServerTrustSpace alloc] initWithHost:@"tls-fixture.invalid" port:443 protocol:@"https" realm:nil authenticationMethod:method];
            space.fixtureTrust = trust;
            NSURLAuthenticationChallenge *challenge = [[NSURLAuthenticationChallenge alloc] initWithProtectionSpace:space proposedCredential:nil previousFailureCount:0 failureResponse:nil error:nil sender:nil];
            for (WKWebView *owner in @[page.webView, old]) {
                __block NSUInteger completions = 0;
                [page webView:owner didReceiveAuthenticationChallenge:challenge completionHandler:^(NSURLSessionAuthChallengeDisposition disposition, NSURLCredential *credential) {
                    completions++;
                    BOOL compatibility = verify == (__bridge id)kCFBooleanFalse && [method isEqual:NSURLAuthenticationMethodServerTrust];
                    NSURLSessionAuthChallengeDisposition expected = owner != page.webView ? NSURLSessionAuthChallengeCancelAuthenticationChallenge :
                        compatibility ? NSURLSessionAuthChallengeUseCredential : NSURLSessionAuthChallengePerformDefaultHandling;
                    Require(disposition == expected && (credential != nil) == (owner == page.webView && compatibility), @"Server trust opt-in or authentication-method isolation failed");
                }];
                Require(completions == 1, @"Authentication challenge must finish exactly once");
            }
        }
    }
    for (id value in @[@"false", @0, NSNull.null])
        Require(![page validRequest:@{@"content": @{@"type": @"url", @"url": @"https://safe.example"}, @"settings": @{@"verifyServerCertificate": value}}], @"Certificate setting must require a JSON boolean");
    page.released = YES;
    NSURLProtectionSpace *space = [[NSURLProtectionSpace alloc] initWithHost:@"tls-fixture.invalid" port:443 protocol:@"https" realm:nil authenticationMethod:NSURLAuthenticationMethodHTTPBasic];
    NSURLAuthenticationChallenge *challenge = [[NSURLAuthenticationChallenge alloc] initWithProtectionSpace:space proposedCredential:nil previousFailureCount:0 failureResponse:nil error:nil sender:nil];
    [page webView:page.webView didReceiveAuthenticationChallenge:challenge completionHandler:^(NSURLSessionAuthChallengeDisposition disposition, NSURLCredential *credential) {
        Require(disposition == NSURLSessionAuthChallengeCancelAuthenticationChallenge && !credential, @"Released owner cannot authenticate");
    }];
    page.webView = nil;
    CFRelease(trust); CFRelease(policy); CFRelease(certificate);
}

static void CheckHttpErrorResponseBody(void) {
    NSURL *initial = [NSURL URLWithString:NSProcessInfo.processInfo.environment[@"WEBVIEW_WIRE_PAGE_URL"]];
    for (NSNumber *status in @[@404, @500]) {
        NSURL *url = [[initial URLByDeletingLastPathComponent] URLByAppendingPathComponent:
            [NSString stringWithFormat:@"http-%@", status]];
        GYWebView *page = [[GYWebView alloc] initWithFrame:UIScreen.mainScreen.bounds];
        [UIApplication.sharedApplication.keyWindow.rootViewController.view addSubview:page];
        __block NSUInteger failures = 0;
        __block BOOL finished = NO;
        [page hrv_setPropWithKey:@"onEvent" propValue:^(id event) {
            if ([event[@"type"] isEqual:@"pageFinished"]) finished = YES;
            if (![event[@"type"] isEqual:@"loadFailed"]) return;
            Require([event[@"kind"] isEqual:@"HTTP"] && [event[@"httpStatus"] isEqual:status], [NSString stringWithFormat:@"HTTP status not reported: %@", event]);
            failures++;
        }];
        [page hrv_setPropWithKey:@"request" propValue:RequestJSON(@{
            @"content": @{@"type": @"url", @"url": url.absoluteString},
            @"settings": @{@"javaScriptEnabled": @YES},
            @"security": @{@"trustedOrigins": @{@"urls": @[initial.absoluteString]}}
        })];
        WaitUntil(^BOOL { return failures > 0 && !page.webView.loading && [page.webView.URL isEqual:url]; }, @"HTTP response did not load");
        Require([Evaluate(page.webView, @"document.body.innerText") isEqual:[NSString stringWithFormat:@"server error body %@", status]],
            @"WKWebView did not display the HTTP response body");
        __block BOOL returned = NO;
        [page hrv_callWithMethod:@"evaluateJavascript" params:RequestJSON(@{@"script": @"'unexpected capability'"}) callback:^(id reply) {
            Require(reply[@"result"] == NSNull.null, @"Failed document retained native JS capability");
            returned = YES;
        }];
        Require(returned && failures == 1 && !finished, @"HTTP document must remain failed after rendering its body");
        [page hrv_removeFromSuperview];
    }
    puts("PASS: HTTP 404/500 response bodies display and retain failure state");
}

static void CheckNavigationErrors(void) {
    GYWebView *page = [[GYWebView alloc] initWithFrame:CGRectZero];
    page.webView = [[WKWebView alloc] initWithFrame:CGRectZero];
    for (NSString *key in @[@"estimatedProgress", @"title", @"canGoBack", @"canGoForward"])
        [page.webView addObserver:page forKeyPath:key options:0 context:nil];
    NSMutableArray<NSDictionary *> *events = [NSMutableArray array];
    page.onEvent = ^(id event) { [events addObject:event]; };
    NSArray<NSNumber *> *codes = @[@(NSURLErrorTimedOut), @(NSURLErrorNotConnectedToInternet),
        @(NSURLErrorAppTransportSecurityRequiresSecureConnection), @(NSURLErrorSecureConnectionFailed),
        @(NSURLErrorServerCertificateHasBadDate), @(NSURLErrorServerCertificateUntrusted),
        @(NSURLErrorServerCertificateHasUnknownRoot), @(NSURLErrorServerCertificateNotYetValid),
        @(NSURLErrorClientCertificateRejected), @(NSURLErrorClientCertificateRequired)];
    for (NSNumber *code in codes) {
        NSError *error = [NSError errorWithDomain:NSURLErrorDomain code:code.integerValue userInfo:nil];
        [page webView:page.webView didFailProvisionalNavigation:nil withError:error];
        NSDictionary *event = events.lastObject;
        NSString *kind = code.integerValue == NSURLErrorTimedOut ? @"TIMEOUT" :
            (code.integerValue == NSURLErrorNotConnectedToInternet ? @"NETWORK" : @"SSL");
        Require([event[@"kind"] isEqual:kind] && [event[@"errorCode"] isEqual:code], @"Native navigation errors retain normalized kind and original code");
        NSDictionary *reasons = @{@(NSURLErrorSecureConnectionFailed): @"TLS_HANDSHAKE_FAILED",
            @(NSURLErrorServerCertificateHasBadDate): @"CERTIFICATE_DATE_INVALID",
            @(NSURLErrorServerCertificateNotYetValid): @"CERTIFICATE_NOT_YET_VALID",
            @(NSURLErrorServerCertificateUntrusted): @"CERTIFICATE_UNTRUSTED",
            @(NSURLErrorServerCertificateHasUnknownRoot): @"CERTIFICATE_UNTRUSTED"};
        Require([event[@"sslReason"] isEqual:reasons[code] ?: NSNull.null], @"TLS reason must match actual Foundation evidence");
        RequireBoolean(event[@"isMainFrame"], YES, @"navigation failure belongs to the main document");
    }
    NSUInteger count = events.count;
    [page webView:page.webView didFailNavigation:nil withError:[NSError errorWithDomain:NSURLErrorDomain code:NSURLErrorCancelled userInfo:nil]];
    Require(events.count == count, @"Cancelled navigation is not a load failure");
    [page webView:[WKWebView new] didFailNavigation:nil withError:[NSError errorWithDomain:NSURLErrorDomain code:NSURLErrorTimedOut userInfo:nil]];
    Require(events.count == count, @"Old WebView cannot report a failure");
    [page webView:page.webView didFailNavigation:nil withError:[NSError errorWithDomain:@"OtherDomain" code:NSURLErrorTimedOut userInfo:nil]];
    Require([events.lastObject[@"kind"] isEqual:@"UNKNOWN"], @"Native error codes are scoped to their domain");
    for (NSNumber *code in @[@(NSURLErrorSecureConnectionFailed), @(NSURLErrorServerCertificateHasBadDate)]) {
        [page webView:page.webView didFailNavigation:nil withError:[NSError errorWithDomain:@"OtherDomain" code:code.integerValue userInfo:nil]];
        Require(events.lastObject[@"sslReason"] == NSNull.null, @"Foreign domain must not acquire a certificate diagnosis");
    }
    [page hrv_removeFromSuperview];
}

static void Check(void) {
    CheckServerCertificatePolicy();
    CheckNavigationErrors();
    CheckHttpErrorResponseBody();
    CheckPermissionExplanationPresentation();
    CheckHostPermissionExplanation();
    CheckHostMediaPermissionContinuation();
    CheckGeolocationPermissionContinuation();
    CheckWebRTCPermissionSettings();
    puts("PHASE: System WebKit readiness");
    NSString *startupURL = [NSProcessInfo.processInfo.environment[@"WEBVIEW_WIRE_PAGE_URL"] stringByReplacingOccurrencesOfString:@"/page" withString:@"/other"];
    Require(startupURL.length, @"Missing WebKit readiness fixture");
    WKWebView *startup = [[WKWebView alloc] initWithFrame:CGRectMake(0, 0, 100, 100)];
    [UIApplication.sharedApplication.keyWindow.rootViewController.view addSubview:startup];
    [startup loadRequest:[NSURLRequest requestWithURL:[NSURL URLWithString:startupURL]]];
    // iOS 18 冷启动的系统 AppSSO 配置曾阻塞 27 秒；先确认环境就绪，行为断言仍限 20 秒。
    NSDate *startupDeadline = [NSDate dateWithTimeIntervalSinceNow:60];
    while ((startup.loading || ![startup.URL.absoluteString isEqual:startupURL]) && startupDeadline.timeIntervalSinceNow > 0)
        [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    Require(!startup.loading && [startup.URL.absoluteString isEqual:startupURL], @"System WebKit readiness failed");
    Require([Evaluate(startup, @"document.body.innerText") containsString:@"page message history fixture"], @"System WebKit readiness did not load fixture");
    CheckFileInputDOM(startup);
    printf("PASS: System WebKit readiness %.3fs\n", 60 - startupDeadline.timeIntervalSinceNow);
    [startup removeFromSuperview];
    startup = nil;
#if WEBVIEW_HOST_MEDIA
    CheckHostMediaIntegration();
#endif
    puts("PHASE: Picture in Picture media policy");
    CheckPictureInPictureMediaVisibility();
    CheckPictureInPictureScriptWire();
    puts("PHASE: Stop-loading cancellation");
    CheckStopLoadingCancellation();
    CheckPageOwnershipCallbacks();
    CheckOwnedBackgroundDocument();
    if (getenv("WEBVIEW_STOP_ONLY")) {
        NSString *url = NSProcessInfo.processInfo.environment[@"WEBVIEW_WIRE_PAGE_URL"];
        Require(url.length > 0, @"Stop fixture requires loopback page URL");
        NSString *other = [[[NSURL URLWithString:url] URLByDeletingLastPathComponent].absoluteString stringByAppendingString:@"other"];
        CheckNativeCommandCancellation(@{@"content": @{@"type": @"url", @"url": url}, @"settings": @{@"javaScriptEnabled": @YES}}, other);
        printf("PASS: Native stop JS/file cancellation, reentry and fresh operations; real WK Promise terminal once\n"); fflush(stdout); exit(0);
    }
    puts("PHASE: Real fullscreen");
    CheckFullscreenWithoutContentJavaScript();
    puts("PHASE: HTML MIME");
    CheckHtmlContent();
    puts("PHASE: Native policy, zoom and image rules");
    for (NSArray *pair in @[@[@"2001:0db8:0000:0:0:0:0:1", @"2001:db8::1"], @[@"::ffff:192.0.2.1", @"::ffff:c000:201"], @[@"0:0:0:0:0:0:0:0", @"::"], @[@"1:0:0:2:0:0:3:4", @"1::2:0:0:3:4"]]) {
        NSString *raw = [NSString stringWithFormat:@"https://[%@]:8443", pair[0]];
        NSString *canonical = [NSString stringWithFormat:@"https://[%@]:8443/next", pair[1]];
        Require([GYOrigin(raw) isEqual:GYOrigin(canonical)], @"IPv6 equivalent origin failed");
    }
    for (NSString *host in @[@"1::2::3", @"1:2:3", @"::ffff:192.00.2.1", @"::ffff:256.0.0.1"])
        Require(!GYOrigin([NSString stringWithFormat:@"https://[%@]", host]), [NSString stringWithFormat:@"Invalid IPv6 trusted: %@", host]);
    NSDictionary *mall = @{@"type": @"hostSuffix", @"suffix": @"jd.com", @"scheme": @"https", @"includeRoot": @NO, @"rejectUserInfo": @YES};
    Require(GYRuleMatches(mall, @"https://shop.jd.com/item"), @"HTTPS subdomain combination failed");
    for (NSString *value in @[@"http://shop.jd.com/item", @"https://jd.com/item", @"https://shop.jd.com.evil/item", @"https://shop.jd.com..", @"https://shop..jd.com", @"https://user@shop.jd.com", @"https://@shop.jd.com", @"https://:@shop.jd.com"])
        Require(!GYRuleMatches(mall, value), @"Mall rule widened scheme/root/domain boundary");
    Require(!GYOrigin(@"https://trusted.example..") && !GYOrigin(@"https://sub..trusted.example") && !GYOrigin(@"https://[::1]."), @"Empty DNS label origin accepted");
    for (NSNumber *enabled in @[@NO, @YES]) for (NSNumber *javascript in @[@NO, @YES]) {
        GYWebView *zoom = [[GYWebView alloc] initWithFrame:CGRectMake(0, 0, 100, 100)];
        [UIApplication.sharedApplication.keyWindow.rootViewController.view addSubview:zoom];
        __block BOOL zoomFinished = NO;
        [zoom hrv_setPropWithKey:@"onEvent" propValue:^(id event) { if ([event[@"type"] isEqual:@"pageFinished"]) zoomFinished = YES; }];
        [zoom hrv_setPropWithKey:@"request" propValue:RequestJSON(@{@"content": @{@"type": @"html", @"html": @"<meta name='viewport' content='width=device-width,initial-scale=1'><p style='width:1000px'>zoom</p>"}, @"settings": @{@"supportZoom": enabled, @"javaScriptEnabled": javascript}})];
        WaitUntil(^BOOL { return zoomFinished; }, @"Zoom document never finished");
        if (@available(iOS 16.4, *)) {
#if DEBUG
            Require(zoom.webView.inspectable, @"Debug WebView must be inspectable");
            puts("PASS: Native inspectable policy DEBUG=1");
#else
            Require(!zoom.webView.inspectable, @"Release WebView must not be inspectable");
            puts("PASS: Native inspectable policy DEBUG=0");
#endif
        }
        [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.2]];
        NSString *viewport = Evaluate(zoom.webView, @"document.querySelector('meta[name=viewport]').content");
        Require([viewport containsString:@"width=device-width"] && [viewport containsString:@"initial-scale=1"] &&
          [viewport containsString:@"user-scalable=no"] == !enabled.boolValue && !zoom.webView.configuration.ignoresViewportScaleLimits,
          @"Production author viewport policy was ignored");
        if (!enabled.boolValue) {
            Evaluate(zoom.webView, @"document.querySelector('meta[name=viewport]').content='width=device-width;initial-scale=2;viewport-fit=cover;user-scalable=yes';true");
            NSString *updated = Evaluate(zoom.webView, @"document.querySelector('meta[name=viewport]').content");
            Require([updated containsString:@"initial-scale=2"] && [updated containsString:@"viewport-fit=cover"] &&
                [updated containsString:@"user-scalable=no"] && ![updated containsString:@"user-scalable=yes"], @"Dynamic author viewport parameters were lost");
        }
        [zoom hrv_removeFromSuperview];
    }
    NSString *fixture = NSProcessInfo.processInfo.environment[@"WEBVIEW_WIRE_PAGE_URL"];
    NSString *imageURL = [[[NSURL URLWithString:fixture] URLByDeletingLastPathComponent].absoluteString stringByAppendingString:@"mixed-image"];
    for (NSString *policy in @[@"NEVER_ALLOW", @"COMPATIBILITY", @"ALWAYS_ALLOW"]) {
        for (NSString *scheme in @[@"https", @"http"]) {
            GYWebView *mixed = [[GYWebView alloc] initWithFrame:CGRectMake(0, 0, 100, 100)];
            [UIApplication.sharedApplication.keyWindow.rootViewController.view addSubview:mixed];
            NSString *html = [NSString stringWithFormat:@"<img src='%@?%@-%@' onload='window.mixedResult=1' onerror='window.mixedResult=2'>", imageURL, policy, scheme];
            [mixed hrv_setPropWithKey:@"request" propValue:RequestJSON(@{@"content": @{@"type": @"html", @"html": html, @"baseUrl": [scheme isEqual:@"http"] ? fixture : @"https://safe.example/"}, @"settings": @{@"javaScriptEnabled": @YES, @"mixedContentPolicy": policy}, @"blockedResourceRules": @[@{@"type": @"exactHost", @"host": @"unrelated.example"}]})];
            __block NSNumber *result = nil;
            WaitUntil(^BOOL{
                [mixed.webView evaluateJavaScript:@"window.mixedResult || 0" completionHandler:^(id value, NSError *error) { if ([value integerValue]) result = value; }];
                return result != nil;
            }, @"Real WebKit mixed image request did not finish");
            BOOL blocked = [scheme isEqual:@"https"] && ![policy isEqual:@"ALWAYS_ALLOW"];
            Require(result.integerValue == (blocked ? 2 : 1), [NSString stringWithFormat:@"Mixed content %@ under %@ gave %@", policy, scheme, result]);
            [mixed hrv_removeFromSuperview];
        }
    }
    for (NSString *mode in @[@"default", @"network"]) for (NSNumber *dataImage in @[@NO, @YES]) {
        GYWebView *images = [[GYWebView alloc] initWithFrame:CGRectMake(0, 0, 100, 100)];
        [UIApplication.sharedApplication.keyWindow.rootViewController.view addSubview:images];
        NSString *source = dataImage.boolValue ? @"data:image/gif;base64,R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7" : [imageURL stringByAppendingFormat:@"?images-%@", mode];
        NSString *html = [NSString stringWithFormat:@"<img src='%@' onload='window.imageResult=1' onerror='window.imageResult=2'>", source];
        [images hrv_setPropWithKey:@"request" propValue:RequestJSON(@{@"content": @{@"type": @"html", @"html": html, @"baseUrl": fixture}, @"settings": @{@"javaScriptEnabled": @YES, @"mixedContentPolicy": @"ALWAYS_ALLOW", @"blockNetworkImage": [mode isEqual:@"network"] ? @YES : @NO}})];
        __block NSNumber *result = nil;
        WaitUntil(^BOOL { [images.webView evaluateJavaScript:@"window.imageResult || 0" completionHandler:^(id value, NSError *error) { if ([value integerValue]) result = value; }]; return result != nil; }, [NSString stringWithFormat:@"Actual image rule did not complete: %@ data=%@", mode, dataImage]);
        BOOL blocked = [mode isEqual:@"network"] && !dataImage.boolValue;
        Require(result.integerValue == (blocked ? 2 : 1), [NSString stringWithFormat:@"Image rule %@ data=%@ gave %@", mode, dataImage, result]);
        [images hrv_removeFromSuperview];
    }
    for (NSNumber *allow in @[@NO, @YES]) {
        GYWebView *http = [[GYWebView alloc] initWithFrame:CGRectMake(0, 0, 100, 100)];
        [UIApplication.sharedApplication.keyWindow.rootViewController.view addSubview:http];
        NSString *html = [NSString stringWithFormat:@"<img src='%@?http-policy-%@' onload='window.imageResult=1' onerror='window.imageResult=2'>", imageURL, allow];
        [http hrv_setPropWithKey:@"request" propValue:RequestJSON(@{@"content": @{@"type": @"html", @"html": html, @"baseUrl": @"https://safe.example/"}, @"settings": @{@"javaScriptEnabled": @YES, @"mixedContentPolicy": @"ALWAYS_ALLOW"}, @"allowedHttpOrigins": allow.boolValue ? @[fixture] : @[]})];
        __block NSNumber *result = nil;
        WaitUntil(^BOOL { [http.webView evaluateJavaScript:@"window.imageResult || 0" completionHandler:^(id value, NSError *error) { if ([value integerValue]) result = value; }]; return result != nil; }, @"HTTP policy first load did not complete");
        Require(result.integerValue == (allow.boolValue ? 1 : 2), @"HTTP resource rule first-load decision mismatch");
        [http hrv_removeFromSuperview];
    }
    GYWebView *view = [[GYWebView alloc] initWithFrame:CGRectZero];
    view.request = @{@"content": @{@"type": @"url", @"url": @"http://shop.example:8080/page"},
        @"security": @{@"appBridgeEnabled": @YES, @"trustedOrigins": @{@"urls": @[@"http://shop.example:8080"], @"trustedHostSuffixes": @[]}}};
    Require([view validRequest:view.request] && [view trusted:@"http://shop.example:8080/next"] &&
        ![view trusted:@"https://shop.example:8080/next"], @"HTTP exact trust must preserve scheme and port");
    for (NSArray *origins in @[@[], @[@"http://allowed.test:80"]]) {
        NSDictionary *request = @{@"content": @{@"type": @"url", @"url": @"https://safe.example"}, @"allowedHttpOrigins": origins};
        Require([view validRequest:request], @"HTTP origin array rejected");
        Require(GYHttpRequestAllowed(request, @"http://allowed.test/a") == (origins.count > 0), @"HTTP origin default port mismatch");
        for (NSString *url in @[@"http://other.test", @"http://allowed.test:81", @"http://user@allowed.test"])
            Require(!GYHttpRequestAllowed(request, url), @"HTTP origin crossed authority boundary");
        Require(GYHttpRequestAllowed(request, @"https://other.test"), @"HTTP policy restricted HTTPS");
    }
    for (id origins in @[@"http://allowed.test", NSNull.null, @[@"https://allowed.test"], @[@"http://user@allowed.test"]])
        Require(![view validRequest:@{@"content": @{@"type": @"url", @"url": @"https://safe.example"}, @"allowedHttpOrigins": origins}], @"Malformed HTTP origins accepted");
    NSDictionary *chooserInput = @{@"content": @{@"type": @"url", @"url": @"https://safe.example"},
        @"security": @{@"fileChooserEnabled": @YES, @"trustedOrigins": @{@"urls": @[@"https://safe.example"]}}};
    NSDictionary *oldSystem = GYPlatformRequest(chooserInput, NO);
    Require([view validRequest:chooserInput] && [view validRequest:oldSystem], @"Old-system chooser fallback rejected valid page");
    Require(![oldSystem[@"security"][@"fileChooserEnabled"] boolValue] && [chooserInput[@"security"][@"fileChooserEnabled"] boolValue], @"Chooser fallback must not mutate the original request");
    Require(GYPlatformRequest(chooserInput, YES) == chooserInput, @"Supported system must preserve chooser request");
    NSDictionary *invalidChooser = @{@"content": chooserInput[@"content"], @"security": @{@"fileChooserEnabled": @YES}};
    Require(![view validRequest:invalidChooser], @"Chooser fallback must not bypass original trust validation");
    NSDictionary *malformed = @{@"content": chooserInput[@"content"], @"security": @{@"fileChooserEnabled": @1}};
    Require(GYPlatformRequest(malformed, NO) == malformed && ![view validRequest:malformed], @"Malformed chooser flag must not be normalized");
    view.request = @{@"security": @{@"trustedOrigins": @{@"urls": @[@"https://[::ffff:192.0.2.1]:8443", @"https://trusted.example."], @"trustedHostSuffixes": @[]}}};
    Require([[view trustExpression] containsString:@"[::ffff:c000:201]"], @"JS trust must use browser IPv6 representation");
    Require([[view trustExpression] containsString:@"location.hostname === \"trusted.example.\""], @"JS trust must preserve trailing-dot origin contract");
    for (id flag in @[@YES, @NO, @0, @1, @"true", NSNull.null]) {
        NSDictionary *request = @{@"content": @{@"type": @"url", @"url": @"https://safe.example"},
                                  @"security": @{@"pageBridgeEnabled": flag}};
        BOOL valid = CFGetTypeID((__bridge CFTypeRef)flag) == CFBooleanGetTypeID();
        Require([view validRequest:request] == valid, @"Native security flags require genuine JSON Booleans");
    }
    for (NSString *initial in @[@"http://legacy.example/captcha", @"http://legacy.example:8080/captcha", @"https://legacy.example:8443/captcha"]) {
        NSDictionary *security = @{@"pageBridgeEnabled": @YES, @"trustedOrigins": @{@"urls": @[], @"trustedHostSuffixes": @[]}};
        NSDictionary *policy = @{@"allowedSchemes": @[@"http", @"https"], @"allowedUrls": @[initial]};
        view.request = @{@"content": @{@"type": @"url", @"url": initial}, @"settings": @{@"javaScriptEnabled": @YES}, @"security": security, @"navigationPolicy": policy};
        Require([view validRequest:view.request], @"Initial page script scope rejected valid HTTP/HTTPS input");
        Require([view bridgeAllowed:initial], @"Initial page origin lost low privilege Bridge");
        Require(![view trusted:initial], @"Page Bridge must not grant high privilege trust");
        Require([[view trustExpression] containsString:GYQuote([GYOrigin(initial)[@"scheme"] stringByAppendingString:@":"])], @"Early script lost initial page scheme");
        Require([view allows:initial mainFrame:YES newWindow:NO gesture:NO], @"Exact URL rejected its configured document");
        for (NSString *target in @[[initial stringByReplacingOccurrencesOfString:@"/captcha" withString:@"/other"], [initial stringByAppendingString:@"?extra=1"], [initial stringByAppendingString:@"#next"]]) {
            Require(![view allows:target mainFrame:YES newWindow:NO gesture:NO], @"Exact URL normalized path/query/fragment");
            Require([view allows:target mainFrame:NO newWindow:NO gesture:NO], @"Exact main frame URLs blocked subframes");
        }
        for (NSString *target in @[@"http://legacy.example:9090/captcha", @"https://evil.example/captcha"])
            Require(![view bridgeAllowed:target], @"Page Bridge crossed scheme/host/port boundary");
        NSMutableDictionary *mixed = [view.request mutableCopy];
        mixed[@"security"] = @{@"appBridgeEnabled": @YES, @"pageBridgeEnabled": @YES, @"trustedOrigins": @{@"urls": @[@"https://trusted.example"], @"trustedHostSuffixes": @[]}};
        Require(![view validRequest:mixed], @"Mixed Bridge flags accepted");
        view.request = mixed;
        Require(![view bridgeAllowed:initial], @"Page Bridge bypassed app Bridge precedence");
    }
    for (id allowedUrls in @[NSNull.null, @"https://safe.example", @[@1], @[@"javascript:evil"], @[@"http://user@legacy.example/captcha"], @[@"http://legacy.example:0/captcha"], @[@" http://legacy.example/captcha"]]) {
        Require(![view validRequest:@{@"content": @{@"type": @"url", @"url": @"https://safe.example"}, @"navigationPolicy": @{@"allowedUrls": allowedUrls}}], @"Malformed exact URL wire accepted");
    }
    NSDictionary *independent = @{@"exactOrigins": @[@"https://safe.example", @"http://legacy.example:8080"], @"hostSuffixOrigins": @[@"https://shop.example:8443"]};
    view.request = @{@"content": @{@"type": @"url", @"url": @"https://safe.example"},
        @"security": @{@"appBridgeEnabled": @YES, @"trustedOrigins": @{@"urls": @[@"https://safe.example"], @"trustedHostSuffixes": @[]}},
        @"navigationPolicy": @{@"allowedSchemes": @[@"http", @"https"], @"navigationOrigins": independent}};
    Require([view validRequest:view.request], @"Independent origins rejected");
    NSMutableDictionary *wideRequest = [view.request mutableCopy];
    wideRequest[@"navigationPolicy"] = @{@"allowedSchemes": @[@"http", @"https"],
        @"navigationOrigins": @{@"exactOrigins": @[], @"hostSuffixOrigins": @[], @"allowAnyHttpOrigin": @YES}};
    view.request = wideRequest;
    Require([view validRequest:view.request], @"Open Web navigation rejected");
    Require([view allows:@"http://outside.example:8080/path" mainFrame:YES newWindow:NO gesture:NO], @"Cross-origin Web navigation blocked");
    Require(![view bridgeAllowed:@"http://outside.example:8080/path"], @"Open navigation granted Bridge");
    Require(![view allows:@"custom://outside.example" mainFrame:YES newWindow:NO gesture:NO], @"Open navigation accepted a custom scheme");
    NSDictionary *anyPort = @{ @"exactOrigins": @[], @"hostSuffixOrigins": @[], @"hostSuffixAnyPortOrigins": @[@"http://shop.example", @"https://shop.example"] };
    view.request = @{ @"content": @{ @"type": @"url", @"url": @"https://safe.example" }, @"security": @{}, @"navigationPolicy": @{ @"allowedSchemes": @[@"http", @"https"], @"navigationOrigins": anyPort } };
    Require([view validRequest:view.request], @"Any-port origin rejected");
    Require([view allows:@"http://a.shop.example:8080/path" mainFrame:YES newWindow:NO gesture:NO], @"HTTP non-default port blocked");
    Require([view allows:@"https://shop.example:9443/path" mainFrame:YES newWindow:NO gesture:NO], @"HTTPS non-default port blocked");
    Require(![view allows:@"https://shop.example.evil:9443/path" mainFrame:YES newWindow:NO gesture:NO], @"Any-port origin matched lookalike");
    Require(![view allows:@"http://user@shop.example:8080/path" mainFrame:YES newWindow:NO gesture:NO], @"Any-port origin accepted credentials");
    view.request = @{ @"content": @{ @"type": @"url", @"url": @"https://safe.example" }, @"security": @{}, @"navigationPolicy": @{ @"allowedSchemes": @[@"http", @"https"], @"navigationOrigins": @{ @"exactOrigins": @[], @"hostSuffixOrigins": @[], @"hostSuffixAnyPortOrigins": @[@"https://shop.example"] } } };
    Require(![view allows:@"http://shop.example:8080/path" mainFrame:YES newWindow:NO gesture:NO], @"Any-port origin broadened its scheme");
    view.request = @{ @"content": @{ @"type": @"url", @"url": @"https://safe.example" }, @"security": @{ @"appBridgeEnabled": @YES, @"trustedOrigins": @{ @"urls": @[@"https://safe.example"], @"trustedHostSuffixes": @[] } }, @"navigationPolicy": @{ @"allowedSchemes": @[@"http", @"https"], @"navigationOrigins": independent } };
    for (NSString *target in @[@"http://legacy.example:8080/a", @"https://shop.example:8443", @"https://a.shop.example:8443/a"]) {
        Require([view allows:target mainFrame:YES newWindow:NO gesture:NO], @"Independent navigation rejected");
        Require(![view bridgeAllowed:target], @"Navigation granted Bridge");
    }
    for (NSString *target in @[@"https://shop.example", @"http://shop.example:8443", @"https://badshop.example:8443", @"https://shop.example.evil:8443", @"https://user@shop.example:8443"])
        Require(![view allows:target mainFrame:YES newWindow:NO gesture:NO], @"Independent origin boundary bypassed");
    for (id origins in @[NSNull.null, @{}, @{@"exactOrigins": @[], @"hostSuffixOrigins": @[@"https://[::1]"]}, @{@"exactOrigins": @[], @"hostSuffixOrigins": @[], @"hostSuffixAnyPortOrigins": @[@"https://shop.example:8443"]}, @{@"exactOrigins": @[], @"hostSuffixOrigins": @[], @"hostSuffixAnyPortOrigins": @YES}])
        Require(![view validRequest:@{@"content": @{@"type": @"url", @"url": @"https://safe.example"}, @"navigationPolicy": @{@"navigationOrigins": origins}}], @"Malformed navigation origins accepted");
    view.request = @{@"navigationPolicy": @{@"allowedSchemes": @[@"https"]}, @"security": @{}};
    __block NSDictionary *event;
    [view hrv_setPropWithKey:@"onEvent" propValue:^(id value) { event = JSONRoundTrip(value); }];
    for (NSNumber *allowed in @[@YES, @NO]) {
        BOOL expected = allowed.boolValue;
        BOOL result = [view allows:expected ? @"https://safe.example" : @"file:///private/example"
                        mainFrame:YES newWindow:NO gesture:NO];
        Require(result == expected, @"Navigation policy result changed");
        RequireBoolean(event[@"blocked"], !expected, @"blocked");
        RequireBoolean(event[@"isMainFrame"], YES, @"isMainFrame");
        RequireBoolean(event[@"hasUserGesture"], NO, @"hasUserGesture");
    }
    [view allows:@"https://safe.example" mainFrame:NO newWindow:YES gesture:YES];
    RequireBoolean(event[@"blocked"], YES, @"new window blocked");
    RequireBoolean(event[@"isMainFrame"], NO, @"subframe");
    RequireBoolean(event[@"hasUserGesture"], YES, @"gesture");

    for (NSString *command in @[@"reload", @"stopLoading", @"goBack", @"goForward"]) {
        [view hrv_callWithMethod:command params:nil callback:^(id value) {
            RequireBoolean(JSONRoundTrip(value)[@"result"], NO, command);
        }];
    }

    RuleProbe *probe = [[RuleProbe alloc] initWithFrame:CGRectZero];
    probe.webView = [[WKWebView alloc] initWithFrame:CGRectZero];
    NSDictionary *policyBase = @{@"content": @{@"type": @"url", @"url": @"https://safe.example"}, @"security": @{}, @"navigationPolicy": @{@"allowedSchemes": @[@"http", @"https"]}};
    probe.request = policyBase;
    WKWebView *policyOwner = probe.webView;
    NSMutableDictionary *policyUpdated = [policyBase mutableCopy];
    policyUpdated[@"navigationPolicy"] = @{@"allowedSchemes": @[@"https"], @"blockedRules": @[mall]};
    [probe hrv_setPropWithKey:@"request" propValue:[[NSString alloc] initWithData:[NSJSONSerialization dataWithJSONObject:policyUpdated options:0 error:nil] encoding:NSUTF8StringEncoding]];
    Require(probe.webView == policyOwner && [probe.request isEqual:policyUpdated], @"Policy update replaced current document");

    for (NSString *key in @[@"estimatedProgress", @"title", @"canGoBack", @"canGoForward"])
        [probe.webView addObserver:probe forKeyPath:key options:0 context:nil];
    for (NSString *command in @[@"reload", @"stopLoading"]) {
        [probe hrv_callWithMethod:command params:nil callback:^(id value) {
            RequireBoolean(JSONRoundTrip(value)[@"result"], YES, command);
        }];
    }
    SEL selector = @selector(compileContentRuleListForIdentifier:encodedContentRuleList:completionHandler:);
    Method method = class_getInstanceMethod(WKContentRuleListStore.class, selector);
    originalRuleCompiler = method_setImplementation(method, (IMP)CompileRules);
    NSArray *rules = @[
        @{@"type": @"contains", @"value": @"/ads/", @"ignoreCase": @NO},
        @{@"type": @"contains", @"value": @"/ads/", @"ignoreCase": @YES},
        @{@"type": @"exactHost", @"host": @"ads.example"},
        @{@"type": @"hostSuffix", @"suffix": @"ads.example"},
        mall
    ];
    __block BOOL failed = NO;
    [probe hrv_setPropWithKey:@"onEvent" propValue:^(id value) {
        if ([value[@"type"] isEqual:@"loadFailed"]) failed = YES;
    }];
    for (NSUInteger index = 0; index < rules.count; index++) {
        probe.loaded = NO;
        probe.request = @{@"blockedResourceRules": @[rules[index]]};
        [probe installResourceRulesAndLoad];
        RequireBoolean(lastTrigger[@"url-filter-is-case-sensitive"], index == 0, @"rule case sensitivity");
        if (index >= 2 && index <= 3) {
            NSRegularExpression *filter = [NSRegularExpression regularExpressionWithPattern:lastTrigger[@"url-filter"] options:0 error:nil];
            for (NSString *url in @[@"https://ads.example", @"https://ads.example:443/path", @"https://ads.example/path?q=1"]) {
                Require([filter numberOfMatchesInString:url options:0 range:NSMakeRange(0, url.length)] == 1, @"Host rule lost valid host/port/path");
            }
            for (NSString *url in @[@"https://ads.example.evil/path", @"https://notads.example/path"]) {
                Require([filter numberOfMatchesInString:url options:0 range:NSMakeRange(0, url.length)] == 0, @"Host rule crossed an authority boundary");
            }
            NSString *subdomain = @"https://sub.ads.example/path";
            Require([filter numberOfMatchesInString:subdomain options:0 range:NSMakeRange(0, subdomain.length)] == (index == 3 ? 1 : 0), @"Exact/suffix host semantics changed");
        }
        NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:15];
        while (!probe.loaded && !failed && deadline.timeIntervalSinceNow > 0)
            [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
        Require(probe.loaded && !failed, @"WebKit rejected production resource rules");
    }
    method_setImplementation(method, originalRuleCompiler);
    for (id channels in @[NSNull.null, @"NativeChannel", @[@1], @[@"window"], @[@"_private"], @[@"ComposeWebViewDanger"]]) {
        Require(![view validRequest:@{@"content": @{@"type": @"url", @"url": @"https://safe.example/page"}, @"pageMessageChannels": channels}], @"Malformed channel wire accepted");
    }
    Require(![view validRequest:@{@"content": @{@"type": @"html", @"html": @"empty origin"}, @"pageMessageChannels": @[@"NativeChannel"]}], @"Channel without HTTP(S) document origin accepted");
    for (NSString *declared in @[@"https://safe.example", @"HTTPS://SAFE.EXAMPLE:443?q=a%20b#part"]) {
        view.request = @{@"content": @{@"type": @"url", @"url": declared}, @"settings": @{@"javaScriptEnabled": @YES}, @"pageMessageChannels": @[@"NativeChannel"]};
        NSString *actual = GYPageMessageDocumentURL(declared);
        Require([view pageMessageAllowed:actual], @"Browser-normalized initial URL rejected");
        for (NSString *suffix in @[@"/other", @"?extra=1", @"#next"])
            Require(![view pageMessageAllowed:[actual stringByAppendingString:suffix]], @"Distinct document accepted");
        NSMutableDictionary *policy = [view.request mutableCopy];
        policy[@"navigationPolicy"] = @{@"allowedUrls": @[declared]}; view.request = policy;
        Require(![view pageMessageAllowed:actual], @"Exact allowedUrls normalized unexpectedly");
    }
    NSString *escaped = @"https://safe.example/a%2Fb?q=a%20b&q=second#part";
    for (NSString *other in @[@"https://safe.example/a/b?q=a%20b&q=second#part", @"https://safe.example/a%2fb?q=a%20b&q=second#part", @"https://safe.example/a%2Fb?q=a+b&q=second#part", @"https://safe.example/a%2Fb?q=second&q=a%20b#part", @"https://user@safe.example/a%2Fb?q=a%20b&q=second#part", @"https://safe.example/A%2Fb?q=a%20b&q=second#part"])
        Require(![GYPageMessageDocumentURL(escaped) isEqual:GYPageMessageDocumentURL(other)], @"Escaped document components collapsed");
    for (NSString *other in @[@"https://safe.example/?", @"https://safe.example/#", @"https://safe.example./"])
        Require(![GYPageMessageDocumentURL(@"https://safe.example") isEqual:GYPageMessageDocumentURL(other)], @"Empty query/fragment or distinct host collapsed");
    GYWebView *page = [[GYWebView alloc] initWithFrame:CGRectMake(0, 0, 200, 200)];
    __block NSMutableArray<NSDictionary *> *messages = [NSMutableArray array];
    [page hrv_setPropWithKey:@"onEvent" propValue:^(id value) { if ([value[@"type"] isEqual:@"pageMessage"]) [messages addObject:value]; }];
    NSDictionary *pageRequest = @{@"content": @{@"type": @"html", @"html": @"<html><body>channel</body></html>", @"baseUrl": @"https://safe.example"},
        @"settings": @{@"javaScriptEnabled": @YES}, @"pageMessageChannels": @[@"NativeChannel"],
        @"navigationPolicy": @{@"allowedSchemes": @[@"http", @"https", @"about"]},
        @"scripts": @[@{@"id": @"early", @"source": @"window.NativeChannel.onmessage=function(event){window.replyData=event.data;};window.NativeChannel.postMessage('early');", @"injectionTime": @"DOCUMENT_START", @"onlyForTrustedMainFrame": @NO}]};
    [page hrv_setPropWithKey:@"request" propValue:[[NSString alloc] initWithData:[NSJSONSerialization dataWithJSONObject:pageRequest options:0 error:nil] encoding:NSUTF8StringEncoding]];
    NSDate *pageDeadline = [NSDate dateWithTimeIntervalSinceNow:20];
    while (!messages.count && pageDeadline.timeIntervalSinceNow > 0) [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    if (!messages.count) {
        __block BOOL diagnosed = NO;
        [page.webView evaluateJavaScript:@"JSON.stringify({href:location.href,channel:typeof window.NativeChannel,reply:typeof window.__GY_WEBVIEW_PAGE_MESSAGE_REPLY__})" completionHandler:^(id value, NSError *error) { fprintf(stderr, "Channel diagnosis: %s / %s\n", [value description].UTF8String, error.description.UTF8String); diagnosed = YES; }];
        NSDate *diagnosisDeadline = [NSDate dateWithTimeIntervalSinceNow:5];
        while (!diagnosed && diagnosisDeadline.timeIntervalSinceNow > 0) [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
        fprintf(stderr, "Native channel diagnosis: token=%s URL=%s loading=%d scripts=%lu revoked=%d\n", page.documentToken.UTF8String, page.webView.URL.absoluteString.UTF8String, page.webView.loading, (unsigned long)page.webView.configuration.userContentController.userScripts.count, page.pageMessageRevoked);
    }
    Require(messages.count == 1 && [messages[0][@"data"] isEqual:@"early"], @"Document-start channel was not available before business script");
    [page hrv_callWithMethod:@"goBack" params:nil callback:^(id value) { RequireBoolean(value[@"result"], NO, @"No actual backward history"); }];
    [page hrv_callWithMethod:@"goForward" params:nil callback:^(id value) { RequireBoolean(value[@"result"], NO, @"No actual forward history"); }];
    Require(!page.pageMessageRevoked && page.pageMessageReplies.count == 1, @"Missing history revoked an active channel");
    NSString *firstReply = messages[0][@"replyId"];
    NSString *replyParams = [[NSString alloc] initWithData:[NSJSONSerialization dataWithJSONObject:@{@"replyId": firstReply, @"data": @"reply\"雪"} options:0 error:nil] encoding:NSUTF8StringEncoding];
    [page hrv_callWithMethod:@"replyPageMessage" params:replyParams callback:^(id value) { RequireBoolean(value[@"result"], YES, @"page reply accepted"); }];
    [page hrv_callWithMethod:@"replyPageMessage" params:replyParams callback:^(id value) { RequireBoolean(value[@"result"], NO, @"page reply single use"); }];
    __block BOOL replied = NO;
    [page.webView evaluateJavaScript:@"window.replyData" completionHandler:^(id value, NSError *error) { Require(!error && [value isEqual:@"reply\"雪"], @"Reply string did not reach onmessage(event.data)"); replied = YES; }];
    pageDeadline = [NSDate dateWithTimeIntervalSinceNow:20];
    while (!replied && pageDeadline.timeIntervalSinceNow > 0) [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    Require(replied, @"Page reply did not complete");
    NSString *oldToken = page.documentToken;
    [page.webView evaluateJavaScript:@"window.NativeChannel.postMessage('before-hide')" completionHandler:nil];
    pageDeadline = [NSDate dateWithTimeIntervalSinceNow:20];
    while (messages.count < 2 && pageDeadline.timeIntervalSinceNow > 0) [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    Require(messages.count == 2, @"Second channel message lost");
    NSString *hiddenReply = [[NSString alloc] initWithData:[NSJSONSerialization dataWithJSONObject:@{@"replyId": messages[1][@"replyId"], @"data": @"hidden"} options:0 error:nil] encoding:NSUTF8StringEncoding];
    [page hrv_setPropWithKey:@"visible" propValue:@NO];
    [page hrv_setPropWithKey:@"visible" propValue:@YES];
    [page hrv_callWithMethod:@"replyPageMessage" params:hiddenReply callback:^(id value) { RequireBoolean(value[@"result"], NO, @"Hidden document reply remained revoked after show"); }];
    __block BOOL rejected = NO;
    NSString *stale = [NSString stringWithFormat:@"window.NativeChannel.postMessage('late');window.webkit.messageHandlers.ComposeWebViewPageMessage.postMessage({token:%@,channel:'NativeChannel',data:'old-token'});true", GYQuote(oldToken)];
    [page.webView evaluateJavaScript:stale completionHandler:^(id value, NSError *error) { rejected = YES; }];
    pageDeadline = [NSDate dateWithTimeIntervalSinceNow:20];
    while (!rejected && pageDeadline.timeIntervalSinceNow > 0) [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    Require(rejected && messages.count == 2, @"Hidden or old token channel reopened");
    [page.webView evaluateJavaScript:@"location.reload();true" completionHandler:nil];
    pageDeadline = [NSDate dateWithTimeIntervalSinceNow:1];
    while (pageDeadline.timeIntervalSinceNow > 0) [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    Require(page.pageMessageRevoked && messages.count == 2, @"H5 reload restored a hidden channel without host authorization");
    WKWebView *oldOwner = page.webView;
    [page hrv_callWithMethod:@"reload" params:nil callback:nil];
    Require(page.webView != oldOwner, @"Explicit channel reload retained the old native owner");
    pageDeadline = [NSDate dateWithTimeIntervalSinceNow:20];
    while (messages.count < 3 && pageDeadline.timeIntervalSinceNow > 0) [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    Require(messages.count == 3, @"New document did not restore channel");
    Require(![oldToken isEqual:page.documentToken], @"Reload reused prior document token");
    [page hrv_callWithMethod:@"replyPageMessage" params:hiddenReply callback:^(id value) { RequireBoolean(value[@"result"], NO, @"Old document reply entered new document"); }];
    NSUInteger acceptedMessages = messages.count;
    NSString *iframeMessage = [NSString stringWithFormat:@"parent.iframeAttempted=true;window.webkit.messageHandlers.ComposeWebViewPageMessage.postMessage({token:%@,channel:'NativeChannel',data:'iframe'});", GYQuote(page.documentToken)];
    NSString *iframeHTML = [NSString stringWithFormat:@"<script>%@</script>", iframeMessage];
    NSString *rejectSource = [NSString stringWithFormat:@"window.webkit.messageHandlers.ComposeWebViewPageMessage.postMessage({token:%@,channel:'NativeChannel',data:'stale-new-document'});var frame=document.createElement('iframe');frame.srcdoc=%@;document.body.appendChild(frame);true;", GYQuote(oldToken), GYQuote(iframeHTML)];
    __block BOOL sourceExecuted = NO;
    [page.webView evaluateJavaScript:rejectSource completionHandler:^(id value, NSError *error) { Require(!error, @"Source rejection probe failed to execute"); sourceExecuted = YES; }];
    pageDeadline = [NSDate dateWithTimeIntervalSinceNow:2];
    while (pageDeadline.timeIntervalSinceNow > 0) [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    __block BOOL iframeAttempted = NO;
    [page.webView evaluateJavaScript:@"window.iframeAttempted === true" completionHandler:^(id value, NSError *error) { Require(!error && [value boolValue], @"Real iframe did not attempt its native handler call"); iframeAttempted = YES; }];
    pageDeadline = [NSDate dateWithTimeIntervalSinceNow:5];
    while (!iframeAttempted && pageDeadline.timeIntervalSinceNow > 0) [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    Require(iframeAttempted && sourceExecuted && messages.count == acceptedMessages, @"Old same-origin document token or iframe entered active channel");
    for (NSString *foreignURL in @[@"https://safe.example/other", @"https://foreign.example/page"]) {
        [page.webView loadHTMLString:@"<html><body>foreign</body></html>" baseURL:[NSURL URLWithString:foreignURL]];
        __block BOOL loaded = NO;
        pageDeadline = [NSDate dateWithTimeIntervalSinceNow:20];
        while (!loaded && pageDeadline.timeIntervalSinceNow > 0) {
            [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
            loaded = !page.webView.loading && [page.webView.URL.absoluteString isEqual:foreignURL];
        }
        Require(loaded, @"Foreign document did not load");
        __block BOOL attacked = NO;
        NSString *attack = [NSString stringWithFormat:@"window.webkit.messageHandlers.ComposeWebViewPageMessage.postMessage({token:%@,channel:'NativeChannel',data:'foreign'});true", GYQuote(page.documentToken)];
        [page.webView evaluateJavaScript:attack completionHandler:^(id value, NSError *error) { Require(!error, @"Foreign frame attack did not execute"); attacked = YES; }];
        pageDeadline = [NSDate dateWithTimeIntervalSinceNow:2];
        while (pageDeadline.timeIntervalSinceNow > 0) [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
        Require(attacked && messages.count == acceptedMessages, @"Other same-origin path or foreign origin entered channel");
    }
    [page hrv_callWithMethod:@"reload" params:nil callback:nil];
    pageDeadline = [NSDate dateWithTimeIntervalSinceNow:20];
    while (messages.count == acceptedMessages && pageDeadline.timeIntervalSinceNow > 0) [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    Require(messages.count == acceptedMessages + 1, @"Restored document did not create a pending reply");
    NSString *cancelledReply = [[NSString alloc] initWithData:[NSJSONSerialization dataWithJSONObject:@{@"replyId": messages.lastObject[@"replyId"], @"data": @"cancelled"} options:0 error:nil] encoding:NSUTF8StringEncoding];
    [page hrv_callWithMethod:@"stopLoading" params:nil callback:nil];
    [page hrv_callWithMethod:@"replyPageMessage" params:cancelledReply callback:^(id value) { RequireBoolean(value[@"result"], NO, @"Cancelled document reply"); }];
    NSString *historyURL = NSProcessInfo.processInfo.environment[@"WEBVIEW_WIRE_PAGE_URL"];
    Require(historyURL.length && [historyURL hasPrefix:@"http://127.0.0.1:"], @"Missing loopback-only history fixture");
    GYWebView *historyPage = [[GYWebView alloc] initWithFrame:CGRectMake(0, 0, 200, 200)];
    __block NSUInteger historyMessages = 0;
    [historyPage hrv_setPropWithKey:@"onEvent" propValue:^(id value) { if ([value[@"type"] isEqual:@"pageMessage"]) historyMessages++; }];
    NSMutableDictionary *historyRequest = [pageRequest mutableCopy];
    historyRequest[@"content"] = @{@"type": @"url", @"url": historyURL};
    [historyPage hrv_setPropWithKey:@"request" propValue:[[NSString alloc] initWithData:[NSJSONSerialization dataWithJSONObject:historyRequest options:0 error:nil] encoding:NSUTF8StringEncoding]];
    pageDeadline = [NSDate dateWithTimeIntervalSinceNow:20];
    while ((!historyMessages || historyPage.webView.loading) && pageDeadline.timeIntervalSinceNow > 0) [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    Require(historyMessages == 1, @"Loopback initial document did not publish early channel message");
    NSString *otherHistoryURL = [historyURL stringByReplacingOccurrencesOfString:@"/page" withString:@"/other"];
    [historyPage.webView evaluateJavaScript:[NSString stringWithFormat:@"location.href=%@", GYQuote(otherHistoryURL)] completionHandler:nil];
    pageDeadline = [NSDate dateWithTimeIntervalSinceNow:20];
    while ((historyPage.webView.loading || ![historyPage.webView.URL.absoluteString isEqual:otherHistoryURL]) && pageDeadline.timeIntervalSinceNow > 0) [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    Require(historyPage.webView.canGoBack && historyPage.pageMessageRevoked, @"Same-origin self-navigation did not revoke native channel");
    [historyPage.webView evaluateJavaScript:@"history.back();true" completionHandler:nil];
    pageDeadline = [NSDate dateWithTimeIntervalSinceNow:20];
    while ((historyPage.webView.loading || ![historyPage.webView.URL.absoluteString isEqual:historyURL]) && pageDeadline.timeIntervalSinceNow > 0) [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    Require([historyPage.webView.URL.absoluteString isEqual:historyURL] && historyPage.pageMessageRevoked && historyMessages == 1, @"H5 history restored initial-page channel authorization");
    // 已有真实历史项，补一个待回复值以核验命令发起导航前就同步清表。
    historyPage.pageMessageRevoked = NO;
    historyPage.pageMessageReplies[@"navigation-reply"] = @{@"channel": @"NativeChannel", @"source": historyURL};
    [historyPage hrv_callWithMethod:@"goForward" params:nil callback:^(id value) { RequireBoolean(value[@"result"], YES, @"Actual forward navigation"); }];
    Require(historyPage.pageMessageRevoked && historyPage.pageMessageReplies.count == 0, @"Forward navigation left a synchronous reply window");
    historyPage.pageMessageRevoked = NO;
    historyPage.pageMessageReplies[@"failed-reply"] = @{@"channel": @"NativeChannel", @"source": historyURL};
    [historyPage fail:@"NETWORK" message:@"fixture failure" url:historyURL code:@(-1009)];
    NSString *failedReply = [[NSString alloc] initWithData:[NSJSONSerialization dataWithJSONObject:@{@"replyId": @"failed-reply", @"data": @"late"} options:0 error:nil] encoding:NSUTF8StringEncoding];
    [historyPage hrv_callWithMethod:@"replyPageMessage" params:failedReply callback:^(id value) { RequireBoolean(value[@"result"], NO, @"Failed document reply"); }];
    [historyPage hrv_removeFromSuperview];
    CheckNativeCommandCancellation(historyRequest, otherHistoryURL);
    CheckNavigationOwnerReplacement(pageRequest);
    CheckUserLinkRouting();
    CheckDiagnosticObservation();
    [page hrv_removeFromSuperview];
    __block BOOL destroyedReply = NO;
    [page hrv_callWithMethod:@"replyPageMessage" params:hiddenReply callback:^(id value) { RequireBoolean(value[@"result"], NO, @"Destroyed owner reply"); destroyedReply = YES; }];
    Require(destroyedReply, @"Destroyed page reply did not reject");
    CheckHostFileSelection();
    [probe hrv_removeFromSuperview];
    [view hrv_removeFromSuperview];
    puts("PASS: Native Boolean wire, navigation, command results, early page channel document gates and real WebKit rules");
    fflush(stdout);
    exit(0);
}

@interface WireCheckApp : UIResponder <UIApplicationDelegate>
@end
@implementation WireCheckApp
@end

@interface WireCheckScene : UIResponder <UIWindowSceneDelegate>
@property(nonatomic, strong) UIWindow *window;
@property(nonatomic) BOOL checksStarted;
@end
@implementation WireCheckScene
- (void)runChecks { Check(); }
- (void)scene:(UIScene *)scene willConnectToSession:(UISceneSession *)session options:(UISceneConnectionOptions *)options {
    self.window = [[UIWindow alloc] initWithWindowScene:(UIWindowScene *)scene];
    self.window.rootViewController = [UIViewController new];
    [self.window makeKeyAndVisible];
}
- (void)sceneDidBecomeActive:(UIScene *)scene {
    if (self.checksStarted) return;
    self.checksStarted = YES;
    [self performSelector:@selector(runChecks) withObject:nil afterDelay:0];
}
@end

int main(int argc, char *argv[]) {
    // simctl 的 console 连接可能先于进程末尾输出关闭，保留同一次运行的完整断言结果。
    const char *resultPath = getenv("WEBVIEW_WIRE_RESULT_PATH");
    if (resultPath && (!freopen(resultPath, "w", stdout) || dup2(fileno(stdout), STDERR_FILENO) < 0)) return 2;
    setbuf(stdout, NULL);
    setbuf(stderr, NULL);
    printf("START: Native Boolean wire DEBUG=%d\n", DEBUG);
    @autoreleasepool { return UIApplicationMain(argc, argv, nil, NSStringFromClass(WireCheckApp.class)); }
}
