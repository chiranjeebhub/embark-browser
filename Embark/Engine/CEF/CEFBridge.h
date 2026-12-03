// Objective-C face of the Chromium Embedded Framework, so Swift never touches C++.
#import <AppKit/AppKit.h>

NS_ASSUME_NONNULL_BEGIN

@class EMBCEFBrowser;

/// Per-site permissions shown in page info. Values match `SitePermission` in Swift.
typedef NS_ENUM(NSInteger, EMBSitePermission) {
    EMBSitePermissionCamera,
    EMBSitePermissionMicrophone,
    EMBSitePermissionNotifications,
    EMBSitePermissionSound,
    EMBSitePermissionAutoPictureInPicture,
};

/// A permission's setting for a site. Values match `PermissionValue` in Swift.
typedef NS_ENUM(NSInteger, EMBPermissionValue) {
    EMBPermissionValueDefault,
    EMBPermissionValueAllow,
    EMBPermissionValueBlock,
    EMBPermissionValueAsk,
};

/// The page's TLS certificate, for page info.
@interface EMBCEFCertificate : NSObject
@property (nonatomic, copy) NSString *subject;
@property (nonatomic, copy) NSString *issuer;
@property (nonatomic, copy) NSDate *validFrom;
@property (nonatomic, copy) NSDate *validUntil;
@end

@protocol EMBCEFBrowserDelegate <NSObject>
- (void)cefBrowser:(EMBCEFBrowser *)browser didChangeTitle:(nullable NSString *)title;
- (void)cefBrowser:(EMBCEFBrowser *)browser didChangeURL:(nullable NSURL *)url NS_SWIFT_NAME(cefBrowser(_:didChangeURL:));
- (void)cefBrowser:(EMBCEFBrowser *)browser requestsNewTab:(NSURL *)url;
- (void)cefBrowserDidChangeNavigationState:(EMBCEFBrowser *)browser;
/// The page asks for permissions (`EMBSitePermission` values). Call `respond` once.
- (void)cefBrowser:(EMBCEFBrowser *)browser
    requestsPermissions:(NSArray<NSNumber *> *)permissions
                 origin:(NSString *)origin
              requestID:(uint64_t)requestID
                respond:(void (^)(BOOL allow))respond NS_SWIFT_NAME(cefBrowser(_:requestsPermissions:origin:requestID:respond:));
/// Chromium withdrew a request, e.g. after navigating away.
- (void)cefBrowser:(EMBCEFBrowser *)browser dismissedPermissionRequest:(uint64_t)requestID;
/// Matches for the current find; `active` counts from 1, 0 when none is selected.
- (void)cefBrowser:(EMBCEFBrowser *)browser didFindMatches:(NSInteger)count active:(NSInteger)active NS_SWIFT_NAME(cefBrowser(_:didFindMatches:active:));
/// The page started or stopped loading; `progress` runs from 0 to 1.
- (void)cefBrowser:(EMBCEFBrowser *)browser didChangeLoading:(BOOL)isLoading progress:(double)progress NS_SWIFT_NAME(cefBrowser(_:didChangeLoading:progress:));
/// The page's icon changed; `png` is nil when it has none.
- (void)cefBrowser:(EMBCEFBrowser *)browser didChangeFavicon:(nullable NSData *)png NS_SWIFT_NAME(cefBrowser(_:didChangeFavicon:));
/// A site asks for a user name and password (HTTP authentication). Call `respond` once, with
/// nil to cancel.
- (void)cefBrowser:(EMBCEFBrowser *)browser
    requestsCredentialsForHost:(NSString *)host
                         realm:(nullable NSString *)realm
                       isProxy:(BOOL)isProxy
                       respond:(void (^)(NSString *_Nullable user, NSString *_Nullable password))respond
    NS_SWIFT_NAME(cefBrowser(_:requestsCredentialsFor:realm:isProxy:respond:));
/// The site's certificate isn't trusted. Call `respond` once: YES visits it anyway.
- (void)cefBrowser:(EMBCEFBrowser *)browser
    certificateErrorForURL:(NSURL *)url
               description:(NSString *)description
                   respond:(void (^)(BOOL proceed))respond
    NS_SWIFT_NAME(cefBrowser(_:certificateErrorFor:description:respond:));
/// A console line from the sign-in script (it starts with `loginMessagePrefix`), without the prefix.
- (void)cefBrowser:(EMBCEFBrowser *)browser didPostLoginMessage:(NSString *)message
    NS_SWIFT_NAME(cefBrowser(_:didPostLoginMessage:));
/// A console line from the media script (it starts with `mediaMessagePrefix`), without the prefix.
- (void)cefBrowser:(EMBCEFBrowser *)browser didPostMediaMessage:(NSString *)message
    NS_SWIFT_NAME(cefBrowser(_:didPostMediaMessage:));
/// A console line from a script run with `runScript:` that reports its result (it starts with
/// `scriptResultPrefix`), without the prefix.
- (void)cefBrowser:(EMBCEFBrowser *)browser didReturnScriptResult:(NSString *)result
    NS_SWIFT_NAME(cefBrowser(_:didReturnScriptResult:));
/// A message from the passkey script (Resources/Passkeys/Passkeys.js). `frameURL` is the
/// address of the frame that sent it and `topURL` the tab's page, as Chromium knows them. Call
/// `reply` once with the answer, on the main thread.
- (void)cefBrowser:(EMBCEFBrowser *)browser
    passkeyMessage:(NSString *)message
          frameURL:(NSString *)frameURL
            topURL:(NSString *)topURL
             reply:(void (^)(NSString *reply))reply
    NS_SWIFT_NAME(cefBrowser(_:passkeyMessage:frameURL:topURL:reply:));
/// The page's renderer process ended, from a crash or from running out of memory.
- (void)cefBrowser:(EMBCEFBrowser *)browser renderProcessTerminatedOutOfMemory:(BOOL)outOfMemory
    NS_SWIFT_NAME(cefBrowser(_:renderProcessTerminatedOutOfMemory:));
/// A video or other element went full screen inside the page, or came out of it.
- (void)cefBrowser:(EMBCEFBrowser *)browser didChangeFullscreen:(BOOL)fullscreen NS_SWIFT_NAME(cefBrowser(_:didChangeFullscreen:));
@end

/// Process-wide CEF setup. Call `startWithCacheRoot:` once, before any window appears.
@interface EMBCEFRuntime : NSObject
+ (BOOL)startWithCacheRoot:(NSURL *)cacheRoot;
@property (class, nonatomic, readonly) BOOL hasOpenBrowsers;
/// Closes every browser and calls `completion` once they are gone. Call before `shutdown`.
+ (void)closeAllBrowsers:(void (^)(void))completion;
+ (void)shutdown;
@end

typedef NS_ENUM(NSInteger, EMBDownloadState) {
    EMBDownloadStateInProgress,
    EMBDownloadStateComplete,
    EMBDownloadStateCanceled,
    EMBDownloadStateFailed,
};

/// A snapshot of one download, sent on every change.
@interface EMBCEFDownload : NSObject
@property (nonatomic) uint32_t identifier;
@property (nonatomic, copy, nullable) NSURL *url;
@property (nonatomic, copy) NSString *fileName;
@property (nonatomic, copy, nullable) NSURL *fileURL;
@property (nonatomic) int64_t receivedBytes;
/// -1 while the size is unknown.
@property (nonatomic) int64_t totalBytes;
@property (nonatomic) int64_t bytesPerSecond;
@property (nonatomic) EMBDownloadState state;
@end

@protocol EMBCEFDownloadObserver <NSObject>
/// Where to save a new download. Return nil to cancel it.
- (nullable NSURL *)cefDownloadDestinationForSuggestedName:(NSString *)name NS_SWIFT_NAME(cefDownloadDestination(suggestedName:));
- (void)cefDownloadDidUpdate:(EMBCEFDownload *)download;
@end

/// Downloads from every tab and profile go to one observer.
@interface EMBCEFDownloads : NSObject
@property (class, nonatomic, weak, nullable) id<EMBCEFDownloadObserver> observer;
+ (void)cancel:(uint32_t)identifier;
@end

/// Settings ▸ Privacy and Clear Browsing Data.
@interface EMBCEFRuntime (Settings)
/// Blocks or allows third-party cookies in every profile, including ones opened later.
+ (void)setBlocksThirdPartyCookies:(BOOL)block;
/// Deletes every cookie in a profile, then calls `completion` on the main thread.
+ (void)deleteCookiesInProfileDirectory:(NSURL *)directory completion:(void (^)(void))completion
    NS_SWIFT_NAME(deleteCookies(inProfileDirectory:completion:));
/// Forgets a site's saved setting for a permission, so it asks again.
+ (void)resetPermission:(EMBSitePermission)permission origin:(NSString *)origin profileDirectory:(NSURL *)directory
    NS_SWIFT_NAME(resetPermission(_:origin:profileDirectory:));

/// Ads and trackers. `list` has one domain per line (subdomains included, `#` starts a comment).
/// Requests a page makes to another site on the list are cancelled. Returns how many domains
/// the list has. Safe to call from any thread; the parsing is the slow part.
+ (NSInteger)setContentBlockList:(NSData *)list;
/// Turns blocking on or off without dropping the list.
+ (void)setBlocksContent:(BOOL)block;
/// Hosts such as "cnn.com" whose pages, and their subdomains' pages, load everything.
+ (void)setContentBlockingAllowedSites:(NSArray<NSString *> *)sites;
@end

/// One Chromium browser (tab). `profileDirectory` keeps its cookies and logins apart.
@interface EMBCEFBrowser : NSObject
- (instancetype)initWithURL:(NSURL *)url profileDirectory:(NSURL *)profileDirectory;
/// A tab of a private window: cookies and storage stay in memory, shared by the tabs with
/// the same `sessionID`, and are gone after `endPrivateSession:`.
- (instancetype)initWithURL:(NSURL *)url privateSessionID:(NSString *)sessionID;
+ (void)endPrivateSession:(NSString *)sessionID;
@property (nonatomic, readonly) NSView *view;
@property (nonatomic, weak, nullable) id<EMBCEFBrowserDelegate> delegate;
@property (nonatomic, readonly) BOOL canGoBack;
@property (nonatomic, readonly) BOOL canGoForward;
- (void)loadURL:(NSURL *)url;
- (void)goBack;
- (void)goForward;
- (void)reload;
- (void)close;

/// Highlights matches of `text`. `findNext` moves to the next match of the same text.
- (void)find:(NSString *)text forward:(BOOL)forward findNext:(BOOL)findNext;
- (void)stopFinding;
/// Takes a full-screen element back into the page.
- (void)exitFullscreen;

@property (nonatomic, readonly) BOOL isLoading;
- (void)stopLoading;
/// 1 is 100%. Chromium keeps it for the page until it navigates to another site.
@property (nonatomic) double zoomFactor;
- (void)print;
- (void)showDevTools;
/// A PNG of the page as it shows now, or nil if it couldn't be made. `completion` runs on the
/// main thread. One capture at a time: a second one while the first is being made gets nil.
- (void)captureVisiblePage:(void (^)(NSData * _Nullable png))completion;
/// Runs in the main frame of every page this browser loads, once it has loaded.
@property (nonatomic, copy, nullable) NSString *documentScript;
/// The passkey script, set before the first tab opens. Each frame's renderer runs it before the
/// page's own scripts (see HelperMain.mm). Nil leaves WebAuthn to Chromium.
@property (class, nonatomic, copy, nullable) NSString *passkeyScript;
/// Console lines starting with this go to `cefBrowser:didPostLoginMessage:` and aren't logged.
@property (nonatomic, copy, nullable) NSString *loginMessagePrefix;
/// Console lines starting with this go to `cefBrowser:didPostMediaMessage:` and aren't logged.
@property (nonatomic, copy, nullable) NSString *mediaMessagePrefix;
/// Console lines starting with this go to `cefBrowser:didReturnScriptResult:` and aren't logged.
@property (nonatomic, copy, nullable) NSString *scriptResultPrefix;
/// Runs JavaScript in the main frame of the current page.
- (void)runScript:(NSString *)script;

/// The visible page came over a secure connection with a valid certificate.
@property (nonatomic, readonly) BOOL isSecure;
@property (nonatomic, readonly) BOOL hasCertificateError;
@property (nonatomic, readonly, nullable) EMBCEFCertificate *certificate;
/// Permissions for the current page's site, kept by its profile.
- (EMBPermissionValue)permission:(EMBSitePermission)permission;
/// What the profile uses for sites without their own setting.
- (EMBPermissionValue)defaultPermission:(EMBSitePermission)permission;
- (void)setPermission:(EMBSitePermission)permission value:(EMBPermissionValue)value;
- (void)setAudioMuted:(BOOL)muted;
/// Muted from the tab's speaker button. It stays across pages, on top of the site's sound setting.
@property (nonatomic) BOOL tabAudioMuted;
/// Cookies sent to the current page.
- (void)countCookies:(void (^)(NSInteger count))completion;
/// Deletes the site's cookies (its whole registrable domain) and the origin's storage.
- (void)clearSiteData:(void (^)(void))completion;
/// Ad and tracker requests blocked since the current page started loading.
@property (nonatomic, readonly) NSInteger blockedRequestCount;
@end

NS_ASSUME_NONNULL_END
