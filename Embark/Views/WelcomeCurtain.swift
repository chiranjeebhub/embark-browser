import AppKit
import SwiftUI

/// The very first launch opens over the whole screen: Kite's colors sweep out from the middle,
/// the icon lands, and everything clears to show the browser window with its welcome. It plays
/// once, never takes a click, and is skipped for people who have asked for less motion.
@MainActor
enum WelcomeCurtain {
    private static var window: NSWindow?

    static func play() {
        guard window == nil, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
              let screen = NSApp.keyWindow?.screen ?? NSScreen.main else { return }
        let window = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.level = .statusBar
        window.ignoresMouseEvents = true
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        window.contentView = NSHostingView(rootView: CurtainView())
        window.setFrame(screen.frame, display: true)
        window.orderFrontRegardless()
        self.window = window
        DispatchQueue.main.asyncAfter(deadline: .now() + Welcome.Curtain.total + 0.1) {
            MainActor.assumeIsolated {
                self.window?.close()
                self.window = nil
            }
        }
    }
}

private struct CurtainView: View {
    @State private var phase = Welcome.Curtain.Phase.waiting

    var body: some View {
        GeometryReader { proxy in
            // Wide enough that the solid middle of the soft-edged circle reaches the corners.
            let reach = hypot(proxy.size.width, proxy.size.height) * 1.35
            ZStack {
                WelcomeBackdrop(isAnimated: true)
                    .mask {
                        Circle()
                            .fill(RadialGradient(colors: [.black, .black, .clear], center: .center, startRadius: 0, endRadius: reach / 2))
                            .frame(width: reach, height: reach)
                            .scaleEffect(phase == .waiting ? 0.001 : 1)
                            .animation(.easeInOut(duration: Welcome.Curtain.sweep), value: phase)
                    }
                VStack(spacing: 20) {
                    Image(nsImage: NSApp.applicationIconImage)
                        .resizable()
                        .frame(width: 148, height: 148)
                        .shadow(color: .black.opacity(0.3), radius: 30, y: 14)
                    Text("Kite")
                        .font(.system(size: 54, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                }
                .scaleEffect(phase == .waiting ? 0.6 : phase == .leaving ? 1.12 : 1)
                .opacity(phase == .waiting ? 0 : 1)
                .animation(phase == .leaving ? .easeIn(duration: Welcome.Curtain.fade) : .spring(response: 0.55, dampingFraction: 0.68).delay(0.35), value: phase)
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .opacity(phase == .leaving ? 0 : 1)
            .animation(.easeIn(duration: Welcome.Curtain.fade), value: phase)
        }
        .ignoresSafeArea()
        .task {
            // One turn of the run loop first, so the sweep starts from nothing.
            try? await Task.sleep(for: .milliseconds(30))
            phase = .covering
            try? await Task.sleep(for: .seconds(Welcome.Curtain.hold))
            phase = .leaving
        }
    }
}
