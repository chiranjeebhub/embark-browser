// Entry point for the "Embark Helper" apps (GPU, Renderer, Plugin, Alerts) that Chromium
// launches as separate processes. Each helper bundle lives in Embark.app/Contents/Frameworks.
#include "include/cef_app.h"
#include "include/cef_sandbox_mac.h"
#include "include/wrapper/cef_library_loader.h"

int main(int argc, char *argv[]) {
    // Locks the process into Chromium's macOS sandbox before any web content is touched, so a
    // compromised page can't read files or start programs. Loads libcef_sandbox.dylib from
    // the Chromium framework; it must come before the framework itself is loaded.
    CefScopedSandboxContext sandboxContext;
    if (!sandboxContext.Initialize(argc, argv)) return 1;

    CefScopedLibraryLoader libraryLoader;
    if (!libraryLoader.LoadInHelper()) return 1;
    CefMainArgs mainArgs(argc, argv);
    return CefExecuteProcess(mainArgs, nullptr, nullptr);
}
