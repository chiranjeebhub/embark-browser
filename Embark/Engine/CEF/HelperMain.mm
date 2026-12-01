// Entry point for the "Embark Helper" apps (GPU, Renderer, Plugin, Alerts) that Chromium
// launches as separate processes. Each helper bundle lives in Embark.app/Contents/Frameworks.
#include "include/cef_app.h"
#include "include/cef_sandbox_mac.h"
#include "include/cef_v8.h"
#include "include/wrapper/cef_library_loader.h"

#include <map>
#include <string>

namespace {

// Passkeys. The browser process hands each tab's renderers the passkey script
// (Resources/Passkeys/Passkeys.js) when it creates the tab. Every frame runs it before the
// page's own scripts, with a native `send` that passes its messages to the browser process,
// which knows for certain which frame, and so which site, is asking. Names match CEFBridge.mm.
const char kPasskeyScriptKey[] = "embark.passkeys.script";
const char kPasskeyRequestMessage[] = "embark.passkeys.request";
const char kPasskeyReplyMessage[] = "embark.passkeys.reply";

class RendererApp : public CefApp, public CefRenderProcessHandler {
public:
    CefRefPtr<CefRenderProcessHandler> GetRenderProcessHandler() override { return this; }

    void OnBrowserCreated(CefRefPtr<CefBrowser> browser, CefRefPtr<CefDictionaryValue> extraInfo) override {
        if (extraInfo && extraInfo->HasKey(kPasskeyScriptKey)) {
            scripts_[browser->GetIdentifier()] = extraInfo->GetString(kPasskeyScriptKey).ToString();
        }
    }

    void OnBrowserDestroyed(CefRefPtr<CefBrowser> browser) override { scripts_.erase(browser->GetIdentifier()); }

    void OnContextCreated(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame, CefRefPtr<CefV8Context> context) override {
        auto script = scripts_.find(browser->GetIdentifier());
        if (script == scripts_.end()) return;
        std::string url = frame->GetURL().ToString();
        if (url.rfind("https://", 0) != 0 && url.rfind("http://", 0) != 0) return;
        CefRefPtr<CefV8Value> install;
        CefRefPtr<CefV8Exception> exception;
        if (!context->Eval(script->second, CefString(), 0, install, exception) || !install || !install->IsFunction()) return;
        CefV8ValueList arguments;
        arguments.push_back(CefV8Value::CreateFunction("send", new SendHandler(this)));
        install->ExecuteFunction(nullptr, arguments);
    }

    void OnContextReleased(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame>, CefRefPtr<CefV8Context> context) override {
        for (auto entry = pending_.begin(); entry != pending_.end();) {
            if (entry->second.context->IsSame(context)) entry = pending_.erase(entry);
            else ++entry;
        }
    }

    bool OnProcessMessageReceived(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame>, CefProcessId,
                                  CefRefPtr<CefProcessMessage> message) override {
        if (message->GetName().ToString() != kPasskeyReplyMessage) return false;
        auto args = message->GetArgumentList();
        auto entry = pending_.find(args->GetInt(0));
        if (entry == pending_.end()) return true;
        Pending pending = entry->second;
        pending_.erase(entry);
        if (!pending.context->IsValid()) return true;
        CefV8ValueList arguments;
        arguments.push_back(CefV8Value::CreateString(args->GetString(1)));
        pending.callback->ExecuteFunctionWithContext(pending.context, nullptr, arguments);
        return true;
    }

private:
    struct Pending {
        CefRefPtr<CefV8Context> context;
        CefRefPtr<CefV8Value> callback;
    };

    // send(json, reply): passes json to the browser process and calls reply(json) with its answer.
    class SendHandler : public CefV8Handler {
    public:
        explicit SendHandler(RendererApp *app) : app_(app) {}

        bool Execute(const CefString &, CefRefPtr<CefV8Value>, const CefV8ValueList &arguments,
                     CefRefPtr<CefV8Value> &, CefString &exception) override {
            if (arguments.size() != 2 || !arguments[0]->IsString() || !arguments[1]->IsFunction()) {
                exception = "send(json, reply)";
                return true;
            }
            auto context = CefV8Context::GetCurrentContext();
            auto frame = context ? context->GetFrame() : nullptr;
            if (!frame) return true;
            int requestID = ++app_->nextRequestID_;
            app_->pending_[requestID] = Pending{context, arguments[1]};
            auto message = CefProcessMessage::Create(kPasskeyRequestMessage);
            message->GetArgumentList()->SetInt(0, requestID);
            message->GetArgumentList()->SetString(1, arguments[0]->GetStringValue());
            frame->SendProcessMessage(PID_BROWSER, message);
            return true;
        }

    private:
        RendererApp *app_;
        IMPLEMENT_REFCOUNTING(SendHandler);
    };

    std::map<int, std::string> scripts_;
    std::map<int, Pending> pending_;
    int nextRequestID_ = 0;
    IMPLEMENT_REFCOUNTING(RendererApp);
};

}  // namespace

int main(int argc, char *argv[]) {
    // Locks the process into Chromium's macOS sandbox before any web content is touched, so a
    // compromised page can't read files or start programs. Loads libcef_sandbox.dylib from
    // the Chromium framework; it must come before the framework itself is loaded.
    CefScopedSandboxContext sandboxContext;
    if (!sandboxContext.Initialize(argc, argv)) return 1;

    CefScopedLibraryLoader libraryLoader;
    if (!libraryLoader.LoadInHelper()) return 1;
    CefMainArgs mainArgs(argc, argv);
    CefRefPtr<RendererApp> app = new RendererApp();
    return CefExecuteProcess(mainArgs, app, nullptr);
}
