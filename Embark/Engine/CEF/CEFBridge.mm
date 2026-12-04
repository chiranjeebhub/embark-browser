#import "CEFBridge.h"

#include "include/cef_app.h"
#include "include/cef_application_mac.h"
#include "include/cef_browser.h"
#include "include/cef_client.h"
#include "include/cef_context_menu_handler.h"
#include "include/cef_cookie.h"
#include "include/cef_devtools_message_observer.h"
#include "include/cef_download_handler.h"
#include "include/cef_find_handler.h"
#include "include/cef_navigation_entry.h"
#include "include/cef_parser.h"
#include "include/cef_image.h"
#include "include/cef_permission_handler.h"
#include "include/cef_request_handler.h"
#include "include/cef_ssl_info.h"
#include "include/cef_ssl_status.h"
#include "include/cef_x509_certificate.h"
#include "include/cef_request_context.h"
#include "include/cef_request_context_handler.h"
#include "include/cef_values.h"
#include "include/wrapper/cef_library_loader.h"

#include <algorithm>
#include <atomic>
#include <cctype>
#include <cmath>
#include <cstring>
#include <map>
#include <memory>
#include <mutex>
#include <objc/runtime.h>
#include <string>
#include <string_view>
#include <unordered_set>
#include <vector>

// MARK: - Application

// CEF needs NSApp to implement CefAppProtocol. SwiftUI's App lifecycle creates its own
// NSApplication subclass and ignores NSPrincipalClass, so the methods are added at runtime.
namespace {

BOOL gHandlingSendEvent = NO;
IMP gOriginalSendEvent = nullptr;

void SendEventTrackingCEF(id self, SEL _cmd, NSEvent *event) {
    CefScopedSendingEvent sendingEventScoper;
    ((void (*)(id, SEL, NSEvent *))gOriginalSendEvent)(self, _cmd, event);
}

void InstallCefAppProtocol(NSApplication *app) {
    Class cls = [app class];
    if ([cls conformsToProtocol:@protocol(CefAppProtocol)]) return;
    class_addMethod(cls, @selector(isHandlingSendEvent),
                    imp_implementationWithBlock(^BOOL(id) { return gHandlingSendEvent; }), "B@:");
    class_addMethod(cls, @selector(setHandlingSendEvent:),
                    imp_implementationWithBlock(^(id, BOOL handling) { gHandlingSendEvent = handling; }), "v@:B");
    Method sendEvent = class_getInstanceMethod(cls, @selector(sendEvent:));
    gOriginalSendEvent = method_getImplementation(sendEvent);
    // Add an override on this class so NSApplication itself stays untouched; replace only if
    // the class already defines its own sendEvent:.
    if (!class_addMethod(cls, @selector(sendEvent:), (IMP)SendEventTrackingCEF, method_getTypeEncoding(sendEvent))) {
        method_setImplementation(sendEvent, (IMP)SendEventTrackingCEF);
    }
    class_addProtocol(cls, @protocol(CefAppProtocol));
}

}  // namespace

// MARK: - Runtime and message pump

namespace {

CefScopedLibraryLoader *gLibraryLoader = nullptr;
// Passkeys: the script each renderer runs (EMBCEFBrowser.passkeyScript) and the messages it
// trades with the browser process. The names match HelperMain.mm.
NSString *gPasskeyScript = nil;
const char kPasskeyScriptKey[] = "embark.passkeys.script";
const char kPasskeyRequestMessage[] = "embark.passkeys.request";
const char kPasskeyReplyMessage[] = "embark.passkeys.reply";

// Every open browser, so they can all be closed before CefShutdown (which requires it).
std::map<int, CefRefPtr<CefBrowser>> gBrowsers;
void (^gAllBrowsersClosed)(void) = nil;

// Embark keeps AppKit's run loop and drives CEF with an external message pump, as cefclient
// does: one timer for the next piece of work, so a busy page asking for work thousands of
// times a second queues one job instead of thousands that crowd out clicks and scrolling.
// Work CEF asks for while it is already running is done right after it returns.

// No longer than this between pumps, in case CEF doesn't ask (cefclient uses the same).
constexpr int64_t kMaxPumpDelayMs = 1000 / 30;
NSTimer *gPumpTimer = nil;
CFAbsoluteTime gNextPumpFireTime = 0;
bool gPumping = false;
bool gPumpReentered = false;
bool gPumpStopped = false;
// An immediate pump is already queued on the main thread.
std::atomic<bool> gImmediatePumpQueued{false};

void SchedulePump(int64_t delayMs);

void Pump() {
    if (gPumpStopped) return;
    if (gPumping) { gPumpReentered = true; return; }
    gPumping = true;
    gPumpReentered = false;
    CefDoMessageLoopWork();
    gPumping = false;
    if (gPumpReentered) {
        SchedulePump(0);
    } else if (!gPumpTimer) {
        SchedulePump(kMaxPumpDelayMs);
    }
}

// Main thread. Keeps whichever of the pending and the new deadline comes first.
void ArmPumpTimer(int64_t delayMs) {
    if (gPumpStopped) return;
    NSTimeInterval delay = MIN(delayMs, kMaxPumpDelayMs) / 1000.0;
    CFAbsoluteTime target = CFAbsoluteTimeGetCurrent() + delay;
    if (gPumpTimer && gNextPumpFireTime <= target) return;
    [gPumpTimer invalidate];
    gNextPumpFireTime = target;
    gPumpTimer = [NSTimer timerWithTimeInterval:delay repeats:NO block:^(NSTimer *) {
        gPumpTimer = nil;
        gNextPumpFireTime = 0;
        Pump();
    }];
    // Common modes, so pages keep running while a window is resized or a menu is open.
    [NSRunLoop.mainRunLoop addTimer:gPumpTimer forMode:NSRunLoopCommonModes];
}

// Any thread.
void SchedulePump(int64_t delayMs) {
    if (delayMs <= 0) {
        if (gImmediatePumpQueued.exchange(true)) return;
        dispatch_async(dispatch_get_main_queue(), ^{
            gImmediatePumpQueued = false;
            [gPumpTimer invalidate];
            gPumpTimer = nil;
            gNextPumpFireTime = 0;
            Pump();
        });
    } else if (NSThread.isMainThread) {
        ArmPumpTimer(delayMs);
    } else {
        dispatch_async(dispatch_get_main_queue(), ^{ ArmPumpTimer(delayMs); });
    }
}

class EmbarkApp : public CefApp, public CefBrowserProcessHandler {
public:
    CefRefPtr<CefBrowserProcessHandler> GetBrowserProcessHandler() override { return this; }

    void OnBeforeCommandLineProcessing(const CefString &process_type,
                                       CefRefPtr<CefCommandLine> command_line) override {
        if (process_type.empty()) {
            // Skip Chromium background subsystems Kite doesn't use and enable GPU rasterization.
            command_line->AppendSwitch("disable-background-networking");
            command_line->AppendSwitch("disable-component-update");
            command_line->AppendSwitch("disable-domain-reliability");
            command_line->AppendSwitch("disable-sync");
            command_line->AppendSwitch("disable-default-apps");
            command_line->AppendSwitch("no-pings");
            command_line->AppendSwitch("no-first-run");
            command_line->AppendSwitch("no-default-browser-check");
            command_line->AppendSwitch("enable-gpu-rasterization");
            command_line->AppendSwitch("enable-zero-copy");
            // A copy with its own data folder (KITE_DATA_DIR: previews, benchmarks) never asks for
            // the login keychain's "Kite Safe Storage" key; Chromium uses a stand-in instead.
            const char *dataDir = getenv("KITE_DATA_DIR") ?: getenv("EMBARK_DATA_DIR");
            if (dataDir && dataDir[0] != '\0') command_line->AppendSwitch("use-mock-keychain");
        }
    }

    void OnScheduleMessagePumpWork(int64_t delayMs) override { SchedulePump(delayMs); }

private:
    IMPLEMENT_REFCOUNTING(EmbarkApp);
};

}  // namespace

@implementation EMBCEFRuntime

+ (BOOL)startWithCacheRoot:(NSURL *)cacheRoot {
    InstallCefAppProtocol(NSApplication.sharedApplication);
    gLibraryLoader = new CefScopedLibraryLoader();
    if (!gLibraryLoader->LoadInMain()) return NO;

    CefMainArgs args(0, nullptr);
    CefSettings settings;
    settings.external_message_pump = true;
    settings.log_severity = LOGSEVERITY_DISABLE;
    // Helper processes run in Chromium's sandbox (HelperMain.mm sets it up), as in Chrome.
    settings.no_sandbox = false;
    CefString(&settings.root_cache_path) = cacheRoot.path.UTF8String;
    CefString(&settings.cache_path) = [cacheRoot URLByAppendingPathComponent:@"Default"].path.UTF8String;
    // Our own keychain item for the cookie and password encryption key, instead of sharing
    // "Chromium Safe Storage" with a real Chromium install.
    CefString(&settings.keychain_service_name) = "Kite Safe Storage";
    CefString(&settings.keychain_account_name) = "Kite";
    // scripts/bench drives pages over the DevTools protocol, the same way it drives Chrome.
    // Only when launched with this variable set, and only on this Mac (127.0.0.1).
    if (const char *port = getenv("EMBARK_REMOTE_DEBUGGING_PORT")) {
        int value = atoi(port);
        if (value >= 1024 && value <= 65535) settings.remote_debugging_port = value;
    }

    if (!CefInitialize(args, settings, new EmbarkApp(), nullptr)) return NO;

    SchedulePump(0);
    return YES;
}

+ (BOOL)hasOpenBrowsers { return !gBrowsers.empty(); }

+ (void)closeAllBrowsers:(void (^)(void))completion {
    if (gBrowsers.empty()) { dispatch_async(dispatch_get_main_queue(), completion); return; }
    gAllBrowsersClosed = [completion copy];
    auto browsers = gBrowsers;
    for (auto &entry : browsers) entry.second->GetHost()->CloseBrowser(true);
}

+ (void)shutdown {
    gPumpStopped = true;
    [gPumpTimer invalidate];
    gPumpTimer = nil;
    CefShutdown();
    delete gLibraryLoader;
    gLibraryLoader = nullptr;
}

@end

// MARK: - Browser

@implementation EMBCEFCertificate
@end

@implementation EMBCEFDownload
@end

@interface EMBCEFBrowser ()
- (instancetype)initWithURL:(NSURL *)url context:(CefRefPtr<CefRequestContext>)context;
- (void)handleTitle:(NSString *)title;
- (void)handleURL:(NSString *)url;
- (void)handlePopup:(NSString *)url;
- (void)handleNavigationStateBack:(BOOL)back forward:(BOOL)forward;
- (void)handleLoading:(BOOL)isLoading progress:(double)progress;
- (void)handleFavicon:(nullable NSData *)png;
- (void)handleCredentialsForHost:(NSString *)host realm:(nullable NSString *)realm isProxy:(BOOL)isProxy
                         respond:(void (^)(NSString *, NSString *))respond;
- (void)handleCertificateErrorForURL:(NSURL *)url description:(NSString *)description respond:(void (^)(BOOL))respond;
- (void)handleCreated:(CefRefPtr<CefBrowser>)browser;
- (void)handlePermissionRequest:(NSArray<NSNumber *> *)permissions origin:(NSString *)origin
                      requestID:(uint64_t)requestID respond:(void (^)(BOOL))respond;
- (void)handlePermissionDismissed:(uint64_t)requestID;
- (void)handleFindCount:(int)count active:(int)active;
- (void)handleFullscreen:(BOOL)fullscreen;
- (void)handleRenderProcessTerminatedOutOfMemory:(BOOL)outOfMemory;
- (void)handleLoginMessage:(NSString *)message;
- (void)handleMediaMessage:(NSString *)message;
- (void)handlePasskeyMessage:(NSString *)message frameURL:(NSString *)frameURL topURL:(NSString *)topURL
                       reply:(void (^)(NSString *reply))reply;
- (void)handleScriptResult:(NSString *)result;
@end

namespace {

cef_content_setting_types_t ContentType(EMBSitePermission permission) {
    switch (permission) {
    case EMBSitePermissionCamera: return CEF_CONTENT_SETTING_TYPE_MEDIASTREAM_CAMERA;
    case EMBSitePermissionMicrophone: return CEF_CONTENT_SETTING_TYPE_MEDIASTREAM_MIC;
    case EMBSitePermissionNotifications: return CEF_CONTENT_SETTING_TYPE_NOTIFICATIONS;
    case EMBSitePermissionSound: return CEF_CONTENT_SETTING_TYPE_SOUND;
    case EMBSitePermissionAutoPictureInPicture: return CEF_CONTENT_SETTING_TYPE_AUTO_PICTURE_IN_PICTURE;
    }
}

cef_content_setting_values_t ContentValue(EMBPermissionValue value) {
    switch (value) {
    case EMBPermissionValueDefault: return CEF_CONTENT_SETTING_VALUE_DEFAULT;
    case EMBPermissionValueAllow: return CEF_CONTENT_SETTING_VALUE_ALLOW;
    case EMBPermissionValueBlock: return CEF_CONTENT_SETTING_VALUE_BLOCK;
    case EMBPermissionValueAsk: return CEF_CONTENT_SETTING_VALUE_ASK;
    }
}

EMBPermissionValue PermissionValue(cef_content_setting_values_t value) {
    switch (value) {
    case CEF_CONTENT_SETTING_VALUE_ALLOW: return EMBPermissionValueAllow;
    case CEF_CONTENT_SETTING_VALUE_BLOCK: return EMBPermissionValueBlock;
    case CEF_CONTENT_SETTING_VALUE_ASK: return EMBPermissionValueAsk;
    default: return EMBPermissionValueDefault;
    }
}

NSDate *DateFromBaseTime(const CefBaseTime &time) {
    // CefBaseTime counts microseconds since 1601-01-01.
    return [NSDate dateWithTimeIntervalSince1970:(double)time.val / 1e6 - 11644473600.0];
}

/// "accounts.google.com" -> "google.com", "news.bbc.co.uk" -> "bbc.co.uk". Zero-allocation
/// view heuristic in place of the public suffix list, used for first-party checks and cookies.
std::string_view RegistrableDomainView(std::string_view host) {
    size_t lastDot = host.rfind('.');
    if (lastDot == std::string_view::npos) return host;
    size_t secondLastDot = (lastDot == 0) ? std::string_view::npos : host.rfind('.', lastDot - 1);
    if (secondLastDot == std::string_view::npos) return host;
    size_t tldLen = host.size() - lastDot - 1;
    size_t sldLen = lastDot - secondLastDot - 1;
    if (tldLen == 2 && sldLen <= 3) {
        size_t thirdLastDot = (secondLastDot == 0) ? std::string_view::npos : host.rfind('.', secondLastDot - 1);
        return (thirdLastDot == std::string_view::npos) ? host : host.substr(thirdLastDot + 1);
    }
    return host.substr(secondLastDot + 1);
}

/// Counts the cookies for a URL and reports the total once the visit is over.
class CookieCounter : public CefCookieVisitor {
public:
    explicit CookieCounter(void (^completion)(NSInteger)) : completion_(completion) {}
    ~CookieCounter() override {
        auto completion = completion_;
        NSInteger count = count_;
        dispatch_async(dispatch_get_main_queue(), ^{ completion(count); });
    }
    bool Visit(const CefCookie &, int, int total, bool &) override {
        count_ = total;
        return false;
    }

private:
    void (^completion_)(NSInteger);
    NSInteger count_ = 0;
    IMPLEMENT_REFCOUNTING(CookieCounter);
};

/// Deletes every cookie whose domain is `site` or under it, then calls back.
class CookieDeleter : public CefCookieVisitor {
public:
    CookieDeleter(std::string site, void (^completion)(void)) : site_(std::move(site)), completion_(completion) {}
    ~CookieDeleter() override { dispatch_async(dispatch_get_main_queue(), completion_); }
    bool Visit(const CefCookie &cookie, int, int, bool &deleteCookie) override {
        std::string domain = CefString(&cookie.domain).ToString();
        if (!domain.empty() && domain[0] == '.') domain.erase(0, 1);
        deleteCookie = domain == site_ ||
                       (domain.size() > site_.size() && domain.compare(domain.size() - site_.size() - 1, std::string::npos, "." + site_) == 0);
        return true;
    }

private:
    std::string site_;
    void (^completion_)(void);
    IMPLEMENT_REFCOUNTING(CookieDeleter);
};

// MARK: Content blocking

static inline uint64_t HashDomainView(std::string_view sv) {
    uint64_t h = 14695981039346656037ULL;
    for (unsigned char c : sv) {
        h ^= c;
        h *= 1099511628211ULL;
    }
    h ^= h >> 33;
    h *= 0xff51afd7ed558ccdULL;
    h ^= h >> 33;
    return h;
}

/// Compact open-addressed domain set backed by one contiguous string arena: zero per-domain
/// heap allocations, ~4x smaller in RAM, and zero-allocation string_view lookups on the IO thread.
struct FlatDomainSet {
    struct Slot {
        uint32_t offset;
        uint16_t length;
        uint16_t tag;  // 0 = empty
    };
    std::string arena;
    std::vector<Slot> table;
    size_t mask = 0;
    size_t count = 0;

    bool empty() const { return count == 0; }
    size_t size() const { return count; }

    void reserveForBytes(size_t byteLen, size_t estimatedEntries) {
        arena.reserve(byteLen);
        size_t cap = 16;
        while (cap < estimatedEntries * 2) cap <<= 1;
        table.assign(cap, Slot{0, 0, 0});
        mask = cap - 1;
    }

    void rehash(size_t newCap) {
        std::vector<Slot> next(newCap, Slot{0, 0, 0});
        size_t newMask = newCap - 1;
        for (const auto &s : table) {
            if (s.tag == 0) continue;
            std::string_view sv(arena.data() + s.offset, s.length);
            size_t idx = HashDomainView(sv) & newMask;
            while (next[idx].tag != 0) idx = (idx + 1) & newMask;
            next[idx] = s;
        }
        table = std::move(next);
        mask = newMask;
    }

    bool insertLowercased(const char *start, size_t len) {
        if (len == 0 || len > 65535) return false;
        if (table.empty()) {
            table.assign(16, Slot{0, 0, 0});
            mask = 15;
        } else if ((count + 1) * 10 >= table.size() * 7) {
            rehash(table.size() * 2);
        }
        size_t offset = arena.size();
        arena.resize(offset + len);
        char *dst = arena.data() + offset;
        for (size_t i = 0; i < len; ++i) {
            unsigned char c = (unsigned char)start[i];
            dst[i] = (c >= 'A' && c <= 'Z') ? (char)(c + 32) : (char)c;
        }
        std::string_view sv(dst, len);
        uint64_t h = HashDomainView(sv);
        uint16_t tag = (uint16_t)(h >> 48) | 1;
        size_t idx = h & mask;
        while (table[idx].tag != 0) {
            if (table[idx].tag == tag && table[idx].length == len &&
                memcmp(arena.data() + table[idx].offset, dst, len) == 0) {
                arena.resize(offset);
                return false;
            }
            idx = (idx + 1) & mask;
        }
        table[idx] = Slot{(uint32_t)offset, (uint16_t)len, tag};
        count++;
        return true;
    }

    bool contains(std::string_view sv) const {
        if (count == 0 || sv.empty() || sv.size() > 65535) return false;
        uint64_t h = HashDomainView(sv);
        uint16_t tag = (uint16_t)(h >> 48) | 1;
        size_t idx = h & mask;
        while (true) {
            const Slot &s = table[idx];
            if (s.tag == 0) return false;
            if (s.tag == tag && s.length == sv.size() &&
                memcmp(arena.data() + s.offset, sv.data(), sv.size()) == 0) {
                return true;
            }
            idx = (idx + 1) & mask;
        }
    }
};

struct BlockingState {
    std::shared_ptr<const FlatDomainSet> blocked;
    std::shared_ptr<const FlatDomainSet> allowed;
};

// Both sets are snapshotted together under one lock so requests on the IO thread read a
// consistent state with a single lock acquisition.
std::mutex gBlockingLock;
std::shared_ptr<const BlockingState> gBlockingState = std::make_shared<BlockingState>();
std::atomic<bool> gBlocksContent{false};

std::shared_ptr<const BlockingState> SnapshotBlocking() {
    std::lock_guard<std::mutex> lock(gBlockingLock);
    return gBlockingState;
}

/// Fast-path ASCII host extraction directly into a stack buffer, avoiding CefParseURL and heap
/// allocations on normal http/https/ws URLs. Falls back to CefParseURL for non-ASCII, IPv6 or
/// userinfo URLs.
std::string_view LowercaseHostView(const CefString &url, char *buf, size_t bufCap, std::string &fallback) {
    size_t len = url.length();
    if (len == 0) return {};
    const auto *chars = url.c_str();
    size_t i = 0;
    // Scan scheme: [A-Za-z][A-Za-z0-9+.-]*://
    while (i < len) {
        uint32_t c = (uint32_t)chars[i];
        if (c == ':') break;
        if (!((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
              (i > 0 && ((c >= '0' && c <= '9') || c == '+' || c == '-' || c == '.')))) {
            goto slow_path;
        }
        ++i;
    }
    if (i + 3 >= len || chars[i] != ':' || chars[i + 1] != '/' || chars[i + 2] != '/') goto slow_path;
    i += 3;
    {
        size_t hostStart = i;
        size_t hostEnd = len;
        bool sawPort = false;
        while (i < len) {
            uint32_t c = (uint32_t)chars[i];
            if (c == '/' || c == '?' || c == '#') {
                if (!sawPort) hostEnd = i;
                break;
            }
            if (c == '@' || c == '[' || c == ']' || c <= ' ' || c >= 127) goto slow_path;
            if (c == ':' && !sawPort) {
                hostEnd = i;
                sawPort = true;
            }
            ++i;
        }
        size_t outLen = hostEnd - hostStart;
        if (outLen > bufCap) goto slow_path;
        for (size_t k = 0; k < outLen; ++k) {
            uint32_t c = (uint32_t)chars[hostStart + k];
            buf[k] = (c >= 'A' && c <= 'Z') ? (char)(c + 32) : (char)c;
        }
        return std::string_view(buf, outLen);
    }
slow_path:
    CefURLParts parts;
    if (!CefParseURL(url, parts)) return {};
    fallback = CefString(&parts.host).ToString();
    for (char &ch : fallback) {
        unsigned char c = (unsigned char)ch;
        if (c >= 'A' && c <= 'Z') ch = (char)(c + 32);
    }
    return fallback;
}

/// Whether a request to `host` made by a page on `pageHost` is an ad or tracker to cancel. A
/// site's own requests always go through, so visiting a listed site directly still works.
bool IsBlocked(std::string_view host, std::string_view pageHost, const BlockingState &state) {
    if (host.empty() || !state.blocked || state.blocked->empty()) return false;
    if (!pageHost.empty()) {
        if (RegistrableDomainView(host) == RegistrableDomainView(pageHost)) return false;
        // Exceptions are hosts ("cnn.com", "foo.github.io") covering their subdomains only, so
        // one github.io site's exception doesn't reach another's.
        if (state.allowed && !state.allowed->empty()) {
            const auto &allowed = *state.allowed;
            for (size_t start = 0; start < pageHost.size();) {
                if (allowed.contains(pageHost.substr(start))) return false;
                size_t dot = pageHost.find('.', start);
                if (dot == std::string_view::npos) break;
                start = dot + 1;
            }
        }
    }
    // "a.b.tracker.com", then "b.tracker.com", then "tracker.com".
    const auto &blocked = *state.blocked;
    for (size_t start = 0; start < host.size();) {
        if (blocked.contains(host.substr(start))) return true;
        size_t dot = host.find('.', start);
        if (dot == std::string_view::npos) break;
        start = dot + 1;
    }
    return false;
}

/// Answers a blocked request on the spot with an empty success, without touching the network.
/// Failing it instead (RV_CANCEL) made some ad scripts retry in a tight loop: on cnn.com one
/// blocked config file was requested 100,000 times in 15 seconds, at a full CPU core. An empty
/// answer of the expected kind reads as "nothing to show" and they stop.
class EmptyResponse : public CefResourceHandler {
public:
    explicit EmptyResponse(cef_resource_type_t type) {
        switch (type) {
        case RT_SCRIPT: mime_ = "text/javascript"; break;
        case RT_STYLESHEET: mime_ = "text/css"; break;
        case RT_SUB_FRAME: mime_ = "text/html"; break;
        case RT_IMAGE: case RT_FAVICON:
            // A transparent 1x1 GIF, so image error handlers don't fire either.
            mime_ = "image/gif";
            body_ = std::string("GIF89a\x01\x00\x01\x00\x80\x00\x00\x00\x00\x00\x00\x00\x00"
                                "!\xf9\x04\x01\x00\x00\x00\x00,\x00\x00\x00\x00\x01\x00\x01\x00\x00"
                                "\x02\x02\x44\x01\x00;", 43);
            break;
        case RT_XHR:
            mime_ = "application/json";
            body_ = "{}";
            break;
        default: mime_ = "text/plain"; break;
        }
    }

    bool Open(CefRefPtr<CefRequest> request, bool &handleRequest, CefRefPtr<CefCallback>) override {
        handleRequest = true;
        origin_ = request->GetHeaderByName("Origin").ToString();
        requestHeaders_ = request->GetHeaderByName("Access-Control-Request-Headers").ToString();
        return true;
    }

    void GetResponseHeaders(CefRefPtr<CefResponse> response, int64_t &length, CefString &) override {
        response->SetStatus(200);
        response->SetStatusText("OK");
        response->SetMimeType(mime_);
        // Cross-origin fetches and their preflights must pass CORS, or they fail and retry.
        CefResponse::HeaderMap headers;
        bool hasOrigin = !origin_.empty() && origin_ != "null";
        headers.insert({"Access-Control-Allow-Origin", hasOrigin ? origin_ : "*"});
        if (hasOrigin) headers.insert({"Access-Control-Allow-Credentials", "true"});
        headers.insert({"Access-Control-Allow-Methods", "GET, POST, PUT, OPTIONS"});
        if (!requestHeaders_.empty()) headers.insert({"Access-Control-Allow-Headers", requestHeaders_});
        headers.insert({"Cache-Control", "no-store"});
        response->SetHeaderMap(headers);
        length = (int64_t)body_.size();
    }

    bool Read(void *dataOut, int bytesToRead, int &bytesRead, CefRefPtr<CefResourceReadCallback>) override {
        size_t left = body_.size() - offset_;
        if (left == 0) { bytesRead = 0; return false; }
        size_t count = std::min(left, (size_t)bytesToRead);
        memcpy(dataOut, body_.data() + offset_, count);
        offset_ += count;
        bytesRead = (int)count;
        return true;
    }

    void Cancel() override {}

private:
    std::string mime_, body_, origin_, requestHeaders_;
    size_t offset_ = 0;
    IMPLEMENT_REFCOUNTING(EmptyResponse);
};

class BlockedRequest : public CefResourceRequestHandler {
public:
    CefRefPtr<CefResourceHandler> GetResourceHandler(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame>,
                                                     CefRefPtr<CefRequest> request) override {
        return new EmptyResponse(request->GetResourceType());
    }

private:
    IMPLEMENT_REFCOUNTING(BlockedRequest);
};

// MARK: Downloads

// Chromium numbers downloads per profile, so Embark gives each its own id across profiles.
std::map<std::pair<std::string, uint32_t>, uint32_t> gDownloadIDs;
std::map<uint32_t, CefRefPtr<CefDownloadItemCallback>> gDownloadCallbacks;
uint32_t gNextDownloadID = 1;
__weak id<EMBCEFDownloadObserver> gDownloadObserver;

uint32_t DownloadID(CefRefPtr<CefBrowser> browser, CefRefPtr<CefDownloadItem> item) {
    std::string profile = browser ? browser->GetHost()->GetRequestContext()->GetCachePath().ToString() : "";
    auto key = std::make_pair(profile, item->GetId());
    auto found = gDownloadIDs.find(key);
    if (found != gDownloadIDs.end()) return found->second;
    return gDownloadIDs[key] = gNextDownloadID++;
}

EMBCEFDownload *DownloadSnapshot(uint32_t identifier, CefRefPtr<CefDownloadItem> item) {
    EMBCEFDownload *download = [EMBCEFDownload new];
    download.identifier = identifier;
    std::string url = item->GetOriginalUrl().ToString();
    download.url = url.empty() ? nil : [NSURL URLWithString:@(url.c_str())];
    std::string path = item->GetFullPath().ToString();
    download.fileURL = path.empty() ? nil : [NSURL fileURLWithPath:@(path.c_str())];
    download.fileName = download.fileURL ? download.fileURL.lastPathComponent : @(item->GetSuggestedFileName().ToString().c_str());
    download.receivedBytes = item->GetReceivedBytes();
    download.totalBytes = item->GetTotalBytes() > 0 ? item->GetTotalBytes() : -1;
    download.bytesPerSecond = item->GetCurrentSpeed();
    if (item->IsComplete()) download.state = EMBDownloadStateComplete;
    else if (item->IsCanceled()) download.state = EMBDownloadStateCanceled;
    else if (item->IsInterrupted()) download.state = EMBDownloadStateFailed;
    else download.state = EMBDownloadStateInProgress;
    return download;
}

// MARK: Context menu

enum ContextMenuCommand {
    kOpenLinkInNewTab = MENU_ID_USER_FIRST,
    kCopyLink,
    kOpenImageInNewTab,
    kSaveImage,
    kCopyImageAddress,
    kInspectElement,
};

void CopyToPasteboard(const std::string &text) {
    NSPasteboard *pasteboard = NSPasteboard.generalPasteboard;
    [pasteboard clearContents];
    [pasteboard setString:@(text.c_str()) forType:NSPasteboardTypeString];
}

void ForgetBrowser(CefRefPtr<CefBrowser> browser) {
    gBrowsers.erase(browser->GetIdentifier());
    if (gBrowsers.empty() && gAllBrowsersClosed) {
        auto completion = gAllBrowsersClosed;
        gAllBrowsersClosed = nil;
        dispatch_async(dispatch_get_main_queue(), completion);
    }
}

/// Developer tools open in their own window. Tracked so quitting waits for it to close.
class DevToolsClient : public CefClient, public CefLifeSpanHandler {
public:
    CefRefPtr<CefLifeSpanHandler> GetLifeSpanHandler() override { return this; }
    void OnAfterCreated(CefRefPtr<CefBrowser> browser) override { gBrowsers[browser->GetIdentifier()] = browser; }
    void OnBeforeClose(CefRefPtr<CefBrowser> browser) override { ForgetBrowser(browser); }

private:
    IMPLEMENT_REFCOUNTING(DevToolsClient);
};

/// Waits for the answer to one Page.captureScreenshot and hands over its PNG.
class ScreenshotObserver : public CefDevToolsMessageObserver {
public:
    ScreenshotObserver(int messageID, void (^completion)(NSData *)) : messageID_(messageID), completion_([completion copy]) {}

    void OnDevToolsMethodResult(CefRefPtr<CefBrowser> browser, int message_id, bool success,
                                const void *result, size_t result_size) override {
        if (message_id != messageID_ || !completion_) return;
        NSData *png = nil;
        if (success && result && result_size > 0) {
            NSData *json = [NSData dataWithBytes:result length:result_size];
            id object = [NSJSONSerialization JSONObjectWithData:json options:0 error:nil];
            id data = [object isKindOfClass:NSDictionary.class] ? ((NSDictionary *)object)[@"data"] : nil;
            if ([data isKindOfClass:NSString.class]) png = [[NSData alloc] initWithBase64EncodedString:data options:0];
        }
        void (^completion)(NSData *) = completion_;
        completion_ = nil;
        // Afterwards, so the observer isn't let go of in the middle of its own call.
        dispatch_async(dispatch_get_main_queue(), ^{ completion(png); });
    }

private:
    int messageID_;
    void (^completion_)(NSData *);
    IMPLEMENT_REFCOUNTING(ScreenshotObserver);
};

// MARK: Page icons

/// Hands the downloaded icon to the page as PNG.
class FaviconReceiver : public CefDownloadImageCallback {
public:
    explicit FaviconReceiver(EMBCEFBrowser *owner) : owner_(owner) {}
    void OnDownloadImageFinished(const CefString &, int, CefRefPtr<CefImage> image) override {
        NSData *png = nil;
        if (image && !image->IsEmpty()) {
            int width = 0, height = 0;
            auto data = image->GetAsPNG(2, true, width, height);
            if (!data) data = image->GetAsPNG(1, true, width, height);
            if (data && data->GetSize() > 0) {
                NSMutableData *bytes = [NSMutableData dataWithLength:data->GetSize()];
                data->GetData(bytes.mutableBytes, data->GetSize(), 0);
                png = bytes;
            }
        }
        [owner_ handleFavicon:png];
    }

private:
    __weak EMBCEFBrowser *owner_;
    IMPLEMENT_REFCOUNTING(FaviconReceiver);
};

NSString *CertificateErrorDescription(cef_errorcode_t error) {
    switch (error) {
    case ERR_CERT_DATE_INVALID: return @"Its security certificate has expired or isn't valid yet.";
    case ERR_CERT_COMMON_NAME_INVALID: return @"Its security certificate is for a different site.";
    case ERR_CERT_AUTHORITY_INVALID: return @"Its security certificate isn't from an authority your Mac trusts.";
    case ERR_CERT_REVOKED: return @"Its security certificate has been revoked.";
    default: return @"Its security certificate isn't valid.";
    }
}

/// Media requests get ids above this, so they never collide with Chromium's prompt ids.
uint64_t gNextMediaRequestID = 1ull << 62;

class EmbarkClient : public CefClient,
                     public CefDisplayHandler,
                     public CefContextMenuHandler,
                     public CefDownloadHandler,
                     public CefFindHandler,
                     public CefLifeSpanHandler,
                     public CefLoadHandler,
                     public CefPermissionHandler,
                     public CefRequestHandler {
public:
    explicit EmbarkClient(EMBCEFBrowser *owner) : owner_(owner) {}

    CefRefPtr<CefDisplayHandler> GetDisplayHandler() override { return this; }
    CefRefPtr<CefContextMenuHandler> GetContextMenuHandler() override { return this; }
    CefRefPtr<CefDownloadHandler> GetDownloadHandler() override { return this; }
    CefRefPtr<CefFindHandler> GetFindHandler() override { return this; }
    CefRefPtr<CefLifeSpanHandler> GetLifeSpanHandler() override { return this; }
    CefRefPtr<CefLoadHandler> GetLoadHandler() override { return this; }
    CefRefPtr<CefPermissionHandler> GetPermissionHandler() override { return this; }
    CefRefPtr<CefRequestHandler> GetRequestHandler() override { return this; }

    // IO thread, before every request. Ads and trackers get a handler that answers them empty;
    // everything else gets none, so Chromium handles it as usual at no extra cost.
    CefRefPtr<CefResourceRequestHandler> GetResourceRequestHandler(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame> frame,
                                                                   CefRefPtr<CefRequest> request, bool isNavigation,
                                                                   bool isDownload, const CefString &initiator,
                                                                   bool &) override {
        if (isDownload) return nullptr;
        if (isNavigation && (!frame || frame->IsMain())) {
            std::lock_guard<std::mutex> lock(blockedLock_);
            blockedURLs_.clear();
            blocked_ = 0;
            return nullptr;
        }
        if (!gBlocksContent.load(std::memory_order_relaxed)) return nullptr;
        auto state = SnapshotBlocking();
        if (!state || !state->blocked || state->blocked->empty()) return nullptr;
        char reqBuf[256], pageBuf[256];
        std::string reqFallback, pageFallback;
        std::string_view reqHost = LowercaseHostView(request->GetURL(), reqBuf, sizeof(reqBuf), reqFallback);
        if (reqHost.empty()) return nullptr;
        std::string_view pageHost = LowercaseHostView(initiator, pageBuf, sizeof(pageBuf), pageFallback);
        if (pageHost.empty() && frame) {
            pageHost = LowercaseHostView(frame->GetURL(), pageBuf, sizeof(pageBuf), pageFallback);
        }
        if (!IsBlocked(reqHost, pageHost, *state)) return nullptr;
        {
            // Counted once per address, so a script asking again doesn't inflate page info.
            std::lock_guard<std::mutex> lock(blockedLock_);
            if (blockedURLs_.insert(request->GetURL().ToString()).second) blocked_++;
        }
        static CefRefPtr<BlockedRequest> blocker = new BlockedRequest();
        return blocker;
    }

    int BlockedCount() const { return blocked_.load(); }

    // Camera and microphone: use the site's saved choice, otherwise ask with Embark's prompt
    // and save the answer in the profile.
    bool OnRequestMediaAccessPermission(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame>, const CefString &origin,
                                        uint32_t requested, CefRefPtr<CefMediaAccessCallback> callback) override {
        uint32_t device = requested & (CEF_MEDIA_PERMISSION_DEVICE_AUDIO_CAPTURE | CEF_MEDIA_PERMISSION_DEVICE_VIDEO_CAPTURE);
        if (device == 0 || device != requested) return false;  // Screen capture keeps Chromium's handling.
        std::vector<cef_content_setting_types_t> types;
        NSMutableArray<NSNumber *> *permissions = [NSMutableArray array];
        if (requested & CEF_MEDIA_PERMISSION_DEVICE_VIDEO_CAPTURE) { types.push_back(CEF_CONTENT_SETTING_TYPE_MEDIASTREAM_CAMERA); [permissions addObject:@(EMBSitePermissionCamera)]; }
        if (requested & CEF_MEDIA_PERMISSION_DEVICE_AUDIO_CAPTURE) { types.push_back(CEF_CONTENT_SETTING_TYPE_MEDIASTREAM_MIC); [permissions addObject:@(EMBSitePermissionMicrophone)]; }
        auto context = browser->GetHost()->GetRequestContext();
        bool allAllowed = true, anyBlocked = false;
        for (auto type : types) {
            auto value = context->GetContentSetting(origin, origin, type);
            allAllowed &= value == CEF_CONTENT_SETTING_VALUE_ALLOW;
            anyBlocked |= value == CEF_CONTENT_SETTING_VALUE_BLOCK;
        }
        if (allAllowed) { callback->Continue(requested); return true; }
        if (anyBlocked || !owner_) { callback->Continue(CEF_MEDIA_PERMISSION_NONE); return true; }
        CefString savedOrigin = origin;
        [owner_ handlePermissionRequest:permissions origin:@(origin.ToString().c_str()) requestID:gNextMediaRequestID++
                                respond:^(BOOL allow) {
            for (auto type : types) {
                context->SetContentSetting(savedOrigin, savedOrigin, type,
                                           allow ? CEF_CONTENT_SETTING_VALUE_ALLOW : CEF_CONTENT_SETTING_VALUE_BLOCK);
            }
            callback->Continue(allow ? requested : CEF_MEDIA_PERMISSION_NONE);
        }];
        return true;
    }

    // Other prompts (notifications, and camera/mic through the Permissions API): Embark's
    // prompt instead of Chrome's bubble, which has no window to show in here. Chromium saves
    // the answer.
    bool OnShowPermissionPrompt(CefRefPtr<CefBrowser>, uint64_t promptID, const CefString &origin, uint32_t requested,
                                CefRefPtr<CefPermissionPromptCallback> callback) override {
        NSMutableArray<NSNumber *> *permissions = [NSMutableArray array];
        if (requested & CEF_PERMISSION_TYPE_CAMERA_STREAM) [permissions addObject:@(EMBSitePermissionCamera)];
        if (requested & CEF_PERMISSION_TYPE_MIC_STREAM) [permissions addObject:@(EMBSitePermissionMicrophone)];
        if (requested & CEF_PERMISSION_TYPE_NOTIFICATIONS) [permissions addObject:@(EMBSitePermissionNotifications)];
        if (permissions.count == 0 || !owner_) return false;
        [owner_ handlePermissionRequest:permissions origin:@(origin.ToString().c_str()) requestID:promptID respond:^(BOOL allow) {
            callback->Continue(allow ? CEF_PERMISSION_RESULT_ACCEPT : CEF_PERMISSION_RESULT_DENY);
        }];
        return true;
    }

    void OnDismissPermissionPrompt(CefRefPtr<CefBrowser>, uint64_t promptID, cef_permission_request_result_t) override {
        [owner_ handlePermissionDismissed:promptID];
    }

    void OnTitleChange(CefRefPtr<CefBrowser>, const CefString &title) override {
        [owner_ handleTitle:@(title.ToString().c_str())];
    }

    void OnAddressChange(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame> frame, const CefString &url) override {
        if (frame->IsMain()) [owner_ handleURL:@(url.ToString().c_str())];
    }

    void OnLoadingStateChange(CefRefPtr<CefBrowser>, bool isLoading, bool canGoBack, bool canGoForward) override {
        [owner_ handleNavigationStateBack:canGoBack forward:canGoForward];
        [owner_ handleLoading:isLoading progress:isLoading ? 0.1 : 1];
    }

    void OnLoadingProgressChange(CefRefPtr<CefBrowser> browser, double progress) override {
        if (browser->IsLoading()) [owner_ handleLoading:YES progress:progress];
    }

    void OnAfterCreated(CefRefPtr<CefBrowser> browser) override {
        gBrowsers[browser->GetIdentifier()] = browser;
        [owner_ handleCreated:browser];
    }

    // A tab is a child view of the shared window, so closing one must not send performClose:
    // to that window (CEF's default). Removing CEF's view instead finishes the close.
    bool DoClose(CefRefPtr<CefBrowser> browser) override {
        NSView *hostView = CAST_CEF_WINDOW_HANDLE_TO_NSVIEW(browser->GetHost()->GetWindowHandle());
        [hostView removeFromSuperview];
        return true;
    }

    void OnBeforeClose(CefRefPtr<CefBrowser> browser) override { ForgetBrowser(browser); }

    // Popups and target=_blank become tabs in the same space instead of new windows.
    bool OnBeforePopup(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame>, int, const CefString &targetURL,
                       const CefString &, WindowOpenDisposition, bool, const CefPopupFeatures &,
                       CefWindowInfo &, CefRefPtr<CefClient> &, CefBrowserSettings &,
                       CefRefPtr<CefDictionaryValue> &, bool *) override {
        [owner_ handlePopup:@(targetURL.ToString().c_str())];
        return true;
    }

    // Downloads go straight to the folder Embark picks, without a save panel, like Arc.
    bool OnBeforeDownload(CefRefPtr<CefBrowser>, CefRefPtr<CefDownloadItem>, const CefString &suggestedName,
                          CefRefPtr<CefBeforeDownloadCallback> callback) override {
        NSURL *destination = [gDownloadObserver cefDownloadDestinationForSuggestedName:@(suggestedName.ToString().c_str())];
        if (!destination) return false;
        callback->Continue(destination.path.UTF8String, false);
        return true;
    }

    void OnDownloadUpdated(CefRefPtr<CefBrowser> browser, CefRefPtr<CefDownloadItem> item,
                           CefRefPtr<CefDownloadItemCallback> callback) override {
        if (!item->IsValid()) return;
        uint32_t identifier = DownloadID(browser, item);
        if (item->IsComplete() || item->IsCanceled() || item->IsInterrupted()) gDownloadCallbacks.erase(identifier);
        else gDownloadCallbacks[identifier] = callback;
        [gDownloadObserver cefDownloadDidUpdate:DownloadSnapshot(identifier, item)];
    }

    // The page's own icon, rather than asking a web service for it.
    void OnFaviconURLChange(CefRefPtr<CefBrowser> browser, const std::vector<CefString> &urls) override {
        if (urls.empty()) { lastFaviconURL_.clear(); [owner_ handleFavicon:nil]; return; }
        // Pages report the same icon again on every navigation within a site; fetching and
        // re-encoding it each time cost main-thread time for nothing.
        // Keyed by the page's host too, since icons are saved per site.
        std::string url = urls.front().ToString(), host;
        CefURLParts parts;
        if (auto frame = browser->GetMainFrame(); frame && CefParseURL(frame->GetURL(), parts)) host = CefString(&parts.host).ToString();
        std::string key = host + " " + url;
        if (key == lastFaviconURL_) return;
        lastFaviconURL_ = key;
        browser->GetHost()->DownloadImage(urls.front(), true, 64, false, new FaviconReceiver(owner_));
    }

    bool GetAuthCredentials(CefRefPtr<CefBrowser>, const CefString &, bool isProxy, const CefString &host, int,
                            const CefString &realm, const CefString &, CefRefPtr<CefAuthCallback> callback) override {
        if (!owner_) return false;
        std::string realmText = realm.ToString();
        [owner_ handleCredentialsForHost:@(host.ToString().c_str())
                                   realm:realmText.empty() ? nil : @(realmText.c_str())
                                 isProxy:isProxy
                                 respond:^(NSString *user, NSString *password) {
            if (user && password) callback->Continue(user.UTF8String, password.UTF8String);
            else callback->Cancel();
        }];
        return true;
    }

    bool OnCertificateError(CefRefPtr<CefBrowser>, cef_errorcode_t error, const CefString &requestURL,
                            CefRefPtr<CefSSLInfo>, CefRefPtr<CefCallback> callback) override {
        NSURL *url = [NSURL URLWithString:@(requestURL.ToString().c_str())];
        if (!owner_ || !url) return false;
        [owner_ handleCertificateErrorForURL:url description:CertificateErrorDescription(error) respond:^(BOOL proceed) {
            if (proceed) callback->Continue();
            else callback->Cancel();
        }];
        return true;
    }

    void OnLoadEnd(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame> frame, int) override {
        NSString *script = owner_.documentScript;
        if (frame->IsMain() && script.length) frame->ExecuteJavaScript(script.UTF8String, frame->GetURL(), 0);
    }

    bool OnConsoleMessage(CefRefPtr<CefBrowser>, cef_log_severity_t, const CefString &message, const CefString &, int) override {
        // All Embark page-script messages start with '\x01'; skip UTF-16 -> NSString conversion
        // for ordinary webpage console logs.
        if (message.empty() || message.c_str()[0] != 0x01) return false;
        NSString *text = @(message.ToString().c_str());
        NSString *login = owner_.loginMessagePrefix, *media = owner_.mediaMessagePrefix;
        NSString *resultPrefix = owner_.scriptResultPrefix;
        if (resultPrefix.length && [text hasPrefix:resultPrefix]) {
            [owner_ handleScriptResult:[text substringFromIndex:resultPrefix.length]];
            return true;
        }
        if (login.length && [text hasPrefix:login]) {
            [owner_ handleLoginMessage:[text substringFromIndex:login.length]];
            return true;
        }
        if (media.length && [text hasPrefix:media]) {
            [owner_ handleMediaMessage:[text substringFromIndex:media.length]];
            return true;
        }
        return false;
    }

    // Requests from the passkey script, sent by HelperMain.mm's renderer code. The frame comes
    // from Chromium, so the site asking is known for sure.
    bool OnProcessMessageReceived(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame, CefProcessId,
                                  CefRefPtr<CefProcessMessage> message) override {
        if (message->GetName().ToString() != kPasskeyRequestMessage) return false;
        if (!owner_ || !frame) return true;
        auto args = message->GetArgumentList();
        int requestID = args->GetInt(0);
        NSString *json = [NSString stringWithUTF8String:args->GetString(1).ToString().c_str()] ?: @"";
        NSString *frameURL = [NSString stringWithUTF8String:frame->GetURL().ToString().c_str()] ?: @"";
        NSString *topURL = [NSString stringWithUTF8String:browser->GetMainFrame()->GetURL().ToString().c_str()] ?: @"";
        CefRefPtr<CefFrame> replyFrame = frame;
        void (^reply)(NSString *) = ^(NSString *reply) {
            if (!replyFrame->IsValid()) return;
            auto response = CefProcessMessage::Create(kPasskeyReplyMessage);
            response->GetArgumentList()->SetInt(0, requestID);
            response->GetArgumentList()->SetString(1, reply.UTF8String);
            replyFrame->SendProcessMessage(PID_RENDERER, response);
        };
        // Only the tab's page itself. A frame's URL doesn't show whether it's sandboxed (with no
        // origin of its own), so frames are left to Chromium, which knows their real origin.
        if (!frame->IsMain()) { reply(@"{\"fallback\":true}"); return true; }
        [owner_ handlePasskeyMessage:json frameURL:frameURL topURL:topURL reply:reply];
        return true;
    }

    void OnRenderProcessTerminated(CefRefPtr<CefBrowser>, TerminationStatus status, int, const CefString &) override {
        [owner_ handleRenderProcessTerminatedOutOfMemory:status == TS_PROCESS_OOM];
    }

    void OnFullscreenModeChange(CefRefPtr<CefBrowser>, bool fullscreen) override {
        [owner_ handleFullscreen:fullscreen];
    }

    void OnFindResult(CefRefPtr<CefBrowser>, int, int count, const CefRect &, int activeMatchOrdinal, bool) override {
        [owner_ handleFindCount:count active:activeMatchOrdinal];
    }

    // Chromium's menu plus what people expect from Chrome: link and image items on top,
    // Inspect Element at the bottom.
    void OnBeforeContextMenu(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame>, CefRefPtr<CefContextMenuParams> params,
                             CefRefPtr<CefMenuModel> model) override {
        size_t index = 0;
        if (!params->GetLinkUrl().empty()) {
            model->InsertItemAt(index++, kOpenLinkInNewTab, "Open Link in New Tab");
            model->InsertItemAt(index++, kCopyLink, "Copy Link");
            model->InsertSeparatorAt(index++);
        }
        if (params->GetMediaType() == CM_MEDIATYPE_IMAGE && !params->GetSourceUrl().empty()) {
            model->InsertItemAt(index++, kOpenImageInNewTab, "Open Image in New Tab");
            model->InsertItemAt(index++, kSaveImage, "Save Image");
            model->InsertItemAt(index++, kCopyImageAddress, "Copy Image Address");
            model->InsertSeparatorAt(index++);
        }
        size_t count = model->GetCount();
        if (count > 0 && model->GetTypeAt(count - 1) != MENUITEMTYPE_SEPARATOR) model->AddSeparator();
        model->AddItem(kInspectElement, "Inspect Element");
    }

    bool OnContextMenuCommand(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame>, CefRefPtr<CefContextMenuParams> params,
                              int commandID, EventFlags) override {
        switch (commandID) {
        case kOpenLinkInNewTab: [owner_ handlePopup:@(params->GetLinkUrl().ToString().c_str())]; return true;
        case kCopyLink: CopyToPasteboard(params->GetLinkUrl().ToString()); return true;
        case kOpenImageInNewTab: [owner_ handlePopup:@(params->GetSourceUrl().ToString().c_str())]; return true;
        case kSaveImage: browser->GetHost()->StartDownload(params->GetSourceUrl()); return true;
        case kCopyImageAddress: CopyToPasteboard(params->GetSourceUrl().ToString()); return true;
        case kInspectElement: {
            CefWindowInfo windowInfo;
            CefBrowserSettings settings;
            browser->GetHost()->ShowDevTools(windowInfo, new DevToolsClient(), settings,
                                             CefPoint(params->GetXCoord(), params->GetYCoord()));
            return true;
        }
        default: return false;
        }
    }

    void Detach() { owner_ = nil; }

private:
    __weak EMBCEFBrowser *owner_;
    // The site and icon last fetched for this page (see OnFaviconURLChange).
    std::string lastFaviconURL_;
    std::atomic<int> blocked_{0};
    std::mutex blockedLock_;
    std::unordered_set<std::string> blockedURLs_;
    IMPLEMENT_REFCOUNTING(EmbarkClient);
};

// Settings ▸ Privacy ▸ Block third-party cookies, applied to every profile.
bool gBlocksThirdPartyCookies = false;

void ApplyCookiePreference(CefRefPtr<CefRequestContext> context) {
    // 1 blocks third-party cookies, 0 allows them (Chrome's cookie_controls_mode).
    auto value = CefValue::Create();
    value->SetInt(gBlocksThirdPartyCookies ? 1 : 0);
    CefString error;
    if (context->CanSetPreference("profile.cookie_controls_mode")) {
        context->SetPreference("profile.cookie_controls_mode", value, error);
    }
}

// Preferences can only be set once a context has finished starting.
class ContextHandler : public CefRequestContextHandler {
public:
    void OnRequestContextInitialized(CefRefPtr<CefRequestContext> context) override { ApplyCookiePreference(context); }

private:
    IMPLEMENT_REFCOUNTING(ContextHandler);
};

std::map<std::string, CefRefPtr<CefRequestContext>> gContexts;

// One request context per profile directory, shared by every tab in that profile.
CefRefPtr<CefRequestContext> ContextForProfile(NSURL *directory) {
    std::string key = directory.path.UTF8String;
    auto found = gContexts.find(key);
    if (found != gContexts.end()) return found->second;
    [[NSFileManager defaultManager] createDirectoryAtURL:directory withIntermediateDirectories:YES attributes:nil error:nil];
    CefRequestContextSettings settings;
    CefString(&settings.cache_path) = key;
    settings.persist_session_cookies = true;
    auto context = CefRequestContext::CreateContext(settings, new ContextHandler());
    gContexts[key] = context;
    return context;
}

std::map<std::string, CefRefPtr<CefRequestContext>> gPrivateContexts;

// An in-memory request context: an empty cache path keeps nothing on disk.
CefRefPtr<CefRequestContext> ContextForPrivateSession(NSString *sessionID) {
    std::string key = sessionID.UTF8String;
    auto found = gPrivateContexts.find(key);
    if (found != gPrivateContexts.end()) return found->second;
    CefRequestContextSettings settings;
    auto context = CefRequestContext::CreateContext(settings, new ContextHandler());
    gPrivateContexts[key] = context;
    return context;
}

/// Calls back on the main thread once cookies are deleted.
class CookiesDeleted : public CefDeleteCookiesCallback {
public:
    explicit CookiesDeleted(void (^completion)(void)) : completion_(completion) {}
    void OnComplete(int) override { dispatch_async(dispatch_get_main_queue(), completion_); }

private:
    void (^completion_)(void);
    IMPLEMENT_REFCOUNTING(CookiesDeleted);
};

}  // namespace

@implementation EMBCEFDownloads

+ (id<EMBCEFDownloadObserver>)observer { return gDownloadObserver; }
+ (void)setObserver:(id<EMBCEFDownloadObserver>)observer { gDownloadObserver = observer; }

+ (void)cancel:(uint32_t)identifier {
    auto found = gDownloadCallbacks.find(identifier);
    if (found != gDownloadCallbacks.end()) found->second->Cancel();
}

@end

@implementation EMBCEFRuntime (Settings)

+ (void)setBlocksThirdPartyCookies:(BOOL)block {
    gBlocksThirdPartyCookies = block;
    for (auto &entry : gContexts) ApplyCookiePreference(entry.second);
    for (auto &entry : gPrivateContexts) ApplyCookiePreference(entry.second);
}

+ (NSInteger)setContentBlockList:(NSData *)list {
    auto domains = std::make_shared<FlatDomainSet>();
    domains->reserveForBytes(list.length, list.length / 16 + 16);
    const char *bytes = (const char *)list.bytes;
    const char *end = bytes + list.length;
    while (bytes < end) {
        const char *newline = (const char *)memchr(bytes, '\n', end - bytes);
        const char *lineEnd = newline ? newline : end;
        const char *start = bytes;
        while (start < lineEnd && (unsigned char)*start <= ' ') start++;
        const char *stop = lineEnd;
        while (stop > start && (unsigned char)stop[-1] <= ' ') stop--;
        if (stop - start >= 2 && start[0] == '*' && start[1] == '.') start += 2;
        if (start < stop && *start != '#' && *start != '!') {
            domains->insertLowercased(start, (size_t)(stop - start));
        }
        bytes = lineEnd + 1;
    }
    NSInteger count = (NSInteger)domains->size();
    std::lock_guard<std::mutex> lock(gBlockingLock);
    auto next = std::make_shared<BlockingState>(*gBlockingState);
    next->blocked = std::move(domains);
    gBlockingState = std::move(next);
    return count;
}

+ (void)setBlocksContent:(BOOL)block { gBlocksContent.store(block, std::memory_order_relaxed); }

+ (void)setContentBlockingAllowedSites:(NSArray<NSString *> *)sites {
    auto allowed = std::make_shared<FlatDomainSet>();
    allowed->reserveForBytes(sites.count * 24 + 16, sites.count + 4);
    for (NSString *site in sites) {
        const char *utf8 = site.UTF8String;
        if (utf8) allowed->insertLowercased(utf8, strlen(utf8));
    }
    std::lock_guard<std::mutex> lock(gBlockingLock);
    auto next = std::make_shared<BlockingState>(*gBlockingState);
    next->allowed = std::move(allowed);
    gBlockingState = std::move(next);
}

+ (void)deleteCookiesInProfileDirectory:(NSURL *)directory completion:(void (^)(void))completion {
    auto manager = ContextForProfile(directory)->GetCookieManager(nullptr);
    if (!manager || !manager->DeleteCookies(CefString(), CefString(), new CookiesDeleted(completion))) {
        dispatch_async(dispatch_get_main_queue(), completion);
    }
}

+ (void)resetPermission:(EMBSitePermission)permission origin:(NSString *)origin profileDirectory:(NSURL *)directory {
    CefString url = origin.UTF8String;
    ContextForProfile(directory)->SetContentSetting(url, url, ContentType(permission), CEF_CONTENT_SETTING_VALUE_DEFAULT);
}

@end

@implementation EMBCEFBrowser {
    NSView *_view;
    CefRefPtr<CefBrowser> _browser;
    CefRefPtr<EmbarkClient> _client;
    CefRefPtr<CefRegistration> _screenshotRegistration;
    int _screenshotCount;
    BOOL _canGoBack;
    BOOL _canGoForward;
}

- (instancetype)initWithURL:(NSURL *)url profileDirectory:(NSURL *)profileDirectory {
    return [self initWithURL:url context:ContextForProfile(profileDirectory)];
}

- (instancetype)initWithURL:(NSURL *)url privateSessionID:(NSString *)sessionID {
    return [self initWithURL:url context:ContextForPrivateSession(sessionID)];
}

+ (void)endPrivateSession:(NSString *)sessionID {
    gPrivateContexts.erase(sessionID.UTF8String);
}

- (instancetype)initWithURL:(NSURL *)url context:(CefRefPtr<CefRequestContext>)context {
    if ((self = [super init])) {
        _view = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 800, 600)];
        _view.autoresizesSubviews = YES;
        _client = new EmbarkClient(self);

        CefWindowInfo windowInfo;
        windowInfo.SetAsChild((__bridge void *)_view, CefRect(0, 0, 800, 600));
        CefBrowserSettings browserSettings;
        // Handed to the renderer processes of this tab (HelperMain.mm).
        CefRefPtr<CefDictionaryValue> extraInfo;
        if (gPasskeyScript.length) {
            extraInfo = CefDictionaryValue::Create();
            extraInfo->SetString(kPasskeyScriptKey, gPasskeyScript.UTF8String);
        }
        CefBrowserHost::CreateBrowser(windowInfo, _client, url.absoluteString.UTF8String, browserSettings,
                                      extraInfo, context);
    }
    return self;
}

- (NSView *)view { return _view; }
- (BOOL)canGoBack { return _canGoBack; }
- (BOOL)canGoForward { return _canGoForward; }

- (void)loadURL:(NSURL *)url { if (_browser) _browser->GetMainFrame()->LoadURL(url.absoluteString.UTF8String); }
- (void)goBack { if (_browser) _browser->GoBack(); }
- (void)goForward { if (_browser) _browser->GoForward(); }
- (void)reload { if (_browser) _browser->Reload(); }

- (void)find:(NSString *)text forward:(BOOL)forward findNext:(BOOL)findNext {
    if (_browser) _browser->GetHost()->Find(text.UTF8String, forward, false, findNext);
}

- (void)stopFinding { if (_browser) _browser->GetHost()->StopFinding(true); }
- (void)exitFullscreen { if (_browser) _browser->GetHost()->ExitFullscreen(true); }

- (BOOL)isLoading { return _browser && _browser->IsLoading(); }
- (void)stopLoading { if (_browser) _browser->StopLoad(); }
- (void)print { if (_browser) _browser->GetHost()->Print(); }

// Chromium zoom levels are powers of 1.2: level 1 is 120%.
- (double)zoomFactor { return _browser ? pow(1.2, _browser->GetHost()->GetZoomLevel()) : 1; }
- (void)setZoomFactor:(double)factor { if (_browser) _browser->GetHost()->SetZoomLevel(log(factor) / log(1.2)); }

- (void)showDevTools {
    if (!_browser) return;
    CefWindowInfo windowInfo;
    CefBrowserSettings settings;
    _browser->GetHost()->ShowDevTools(windowInfo, new DevToolsClient(), settings, CefPoint());
}

- (void)captureVisiblePage:(void (^)(NSData * _Nullable))completion {
    if (!_browser || _screenshotRegistration) { completion(nil); return; }
    // Ids well away from the 0 that Embark's other DevTools calls use.
    int messageID = 1000 + ++_screenshotCount;
    __weak EMBCEFBrowser *weakSelf = self;
    _screenshotRegistration = _browser->GetHost()->AddDevToolsMessageObserver(new ScreenshotObserver(messageID, ^(NSData *png) {
        EMBCEFBrowser *strongSelf = weakSelf;
        if (strongSelf) strongSelf->_screenshotRegistration = nullptr;
        completion(png);
    }));
    auto params = CefDictionaryValue::Create();
    params->SetString("format", "png");
    if (_browser->GetHost()->ExecuteDevToolsMethod(messageID, "Page.captureScreenshot", params) == 0) {
        _screenshotRegistration = nullptr;
        completion(nil);
    }
}

- (void)close {
    _screenshotRegistration = nullptr;
    if (_client) _client->Detach();
    if (_browser) _browser->GetHost()->CloseBrowser(true);
    _browser = nullptr;
    [_view removeFromSuperview];
}

- (void)handleCreated:(CefRefPtr<CefBrowser>)browser {
    _browser = browser;
    if (_tabAudioMuted) _browser->GetHost()->SetAudioMuted(true);
    // CEF adds its own NSView; make it follow our container's size.
    for (NSView *child in _view.subviews) {
        child.frame = _view.bounds;
        child.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    }
}

- (CefRefPtr<CefSSLStatus>)sslStatus {
    if (!_browser) return nullptr;
    auto entry = _browser->GetHost()->GetVisibleNavigationEntry();
    return entry ? entry->GetSSLStatus() : nullptr;
}

- (BOOL)isSecure {
    auto status = [self sslStatus];
    return status && status->IsSecureConnection() && !CefIsCertStatusError(status->GetCertStatus());
}

- (BOOL)hasCertificateError {
    auto status = [self sslStatus];
    return status && CefIsCertStatusError(status->GetCertStatus());
}

- (EMBCEFCertificate *)certificate {
    auto status = [self sslStatus];
    auto certificate = status ? status->GetX509Certificate() : nullptr;
    if (!certificate) return nil;
    EMBCEFCertificate *info = [EMBCEFCertificate new];
    info.subject = @(certificate->GetSubject()->GetDisplayName().ToString().c_str());
    info.issuer = @(certificate->GetIssuer()->GetDisplayName().ToString().c_str());
    info.validFrom = DateFromBaseTime(certificate->GetValidStart());
    info.validUntil = DateFromBaseTime(certificate->GetValidExpiry());
    return info;
}

- (CefString)pageURL {
    return _browser ? _browser->GetMainFrame()->GetURL() : CefString();
}

- (EMBPermissionValue)permission:(EMBSitePermission)permission {
    if (!_browser) return EMBPermissionValueDefault;
    CefString url = [self pageURL];
    return PermissionValue(_browser->GetHost()->GetRequestContext()->GetContentSetting(url, url, ContentType(permission)));
}

- (EMBPermissionValue)defaultPermission:(EMBSitePermission)permission {
    if (!_browser) return EMBPermissionValueDefault;
    return PermissionValue(_browser->GetHost()->GetRequestContext()->GetContentSetting(CefString(), CefString(), ContentType(permission)));
}

- (void)setPermission:(EMBSitePermission)permission value:(EMBPermissionValue)value {
    if (!_browser) return;
    CefString url = [self pageURL];
    _browser->GetHost()->GetRequestContext()->SetContentSetting(url, url, ContentType(permission), ContentValue(value));
    if (permission == EMBSitePermissionSound) [self setAudioMuted:value == EMBPermissionValueBlock];
}

- (void)setAudioMuted:(BOOL)muted {
    if (_browser) _browser->GetHost()->SetAudioMuted(muted || _tabAudioMuted);
}

- (void)setTabAudioMuted:(BOOL)muted {
    _tabAudioMuted = muted;
    if (_browser) _browser->GetHost()->SetAudioMuted(muted || [self permission:EMBSitePermissionSound] == EMBPermissionValueBlock);
}

- (void)countCookies:(void (^)(NSInteger))completion {
    auto manager = _browser ? _browser->GetHost()->GetRequestContext()->GetCookieManager(nullptr) : nullptr;
    if (!manager || !manager->VisitUrlCookies([self pageURL], true, new CookieCounter(completion))) completion(0);
}

- (void)clearSiteData:(void (^)(void))completion {
    if (!_browser) { completion(); return; }
    NSURL *url = [NSURL URLWithString:@([self pageURL].ToString().c_str())];
    if (!url.host) { completion(); return; }
    // Local storage, IndexedDB, cache and the like for this origin.
    auto params = CefDictionaryValue::Create();
    params->SetString("origin", [NSString stringWithFormat:@"%@://%@", url.scheme, url.host].UTF8String);
    params->SetString("storageTypes", "all");
    _browser->GetHost()->ExecuteDevToolsMethod(0, "Storage.clearDataForOrigin", params);
    // Cookies for the whole site, so subdomain logins go too.
    auto manager = _browser->GetHost()->GetRequestContext()->GetCookieManager(nullptr);
    if (!manager || !manager->VisitAllCookies(new CookieDeleter(std::string(RegistrableDomainView(url.host.UTF8String)), completion))) completion();
}

- (NSInteger)blockedRequestCount { return _client ? _client->BlockedCount() : 0; }

- (void)handlePermissionRequest:(NSArray<NSNumber *> *)permissions origin:(NSString *)origin
                      requestID:(uint64_t)requestID respond:(void (^)(BOOL))respond {
    [self.delegate cefBrowser:self requestsPermissions:permissions origin:origin requestID:requestID respond:respond];
}

- (void)handlePermissionDismissed:(uint64_t)requestID {
    [self.delegate cefBrowser:self dismissedPermissionRequest:requestID];
}

- (void)handleTitle:(NSString *)title { [self.delegate cefBrowser:self didChangeTitle:title]; }
- (void)handleURL:(NSString *)url {
    // Sites whose sound is turned off in page info stay muted.
    [self setAudioMuted:[self permission:EMBSitePermissionSound] == EMBPermissionValueBlock];
    [self.delegate cefBrowser:self didChangeURL:[NSURL URLWithString:url]];
}

- (void)handlePopup:(NSString *)url {
    NSURL *target = [NSURL URLWithString:url];
    if (!target) return;
    dispatch_async(dispatch_get_main_queue(), ^{ [self.delegate cefBrowser:self requestsNewTab:target]; });
}

- (void)handleLoading:(BOOL)isLoading progress:(double)progress {
    [self.delegate cefBrowser:self didChangeLoading:isLoading progress:progress];
}

- (void)handleFavicon:(NSData *)png {
    dispatch_async(dispatch_get_main_queue(), ^{ [self.delegate cefBrowser:self didChangeFavicon:png]; });
}

- (void)handleCredentialsForHost:(NSString *)host realm:(NSString *)realm isProxy:(BOOL)isProxy
                         respond:(void (^)(NSString *, NSString *))respond {
    [self.delegate cefBrowser:self requestsCredentialsForHost:host realm:realm isProxy:isProxy respond:respond];
}

- (void)handleCertificateErrorForURL:(NSURL *)url description:(NSString *)description respond:(void (^)(BOOL))respond {
    [self.delegate cefBrowser:self certificateErrorForURL:url description:description respond:respond];
}

- (void)handleFindCount:(int)count active:(int)active {
    [self.delegate cefBrowser:self didFindMatches:count active:active];
}

- (void)handleFullscreen:(BOOL)fullscreen { [self.delegate cefBrowser:self didChangeFullscreen:fullscreen]; }

+ (NSString *)passkeyScript { return gPasskeyScript; }
+ (void)setPasskeyScript:(NSString *)script { gPasskeyScript = [script copy]; }

- (void)handlePasskeyMessage:(NSString *)message frameURL:(NSString *)frameURL topURL:(NSString *)topURL
                       reply:(void (^)(NSString *reply))reply {
    id<EMBCEFBrowserDelegate> delegate = self.delegate;
    if (!delegate) { reply(@"{\"fallback\":true}"); return; }
    [delegate cefBrowser:self passkeyMessage:message frameURL:frameURL topURL:topURL reply:reply];
}

- (void)handleLoginMessage:(NSString *)message {
    [self.delegate cefBrowser:self didPostLoginMessage:message];
}

- (void)handleMediaMessage:(NSString *)message {
    [self.delegate cefBrowser:self didPostMediaMessage:message];
}

- (void)handleScriptResult:(NSString *)result {
    [self.delegate cefBrowser:self didReturnScriptResult:result];
}

- (void)runScript:(NSString *)script {
    if (!_browser) return;
    auto frame = _browser->GetMainFrame();
    if (frame) frame->ExecuteJavaScript(script.UTF8String, frame->GetURL(), 0);
}

- (void)handleRenderProcessTerminatedOutOfMemory:(BOOL)outOfMemory {
    [self.delegate cefBrowser:self renderProcessTerminatedOutOfMemory:outOfMemory];
}

- (void)handleNavigationStateBack:(BOOL)back forward:(BOOL)forward {
    _canGoBack = back;
    _canGoForward = forward;
    [self.delegate cefBrowserDidChangeNavigationState:self];
}

@end
