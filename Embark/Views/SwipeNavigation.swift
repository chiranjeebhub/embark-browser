import AppKit
import SwiftUI

/// Two-finger swipe left and right on a page for Back and Forward, as in Safari and Chrome.
///
/// WebKit pages do this themselves. Chromium pages embedded through CEF don't, so this watches
/// the trackpad's scroll events over the page. Once a swipe is clearly sideways it asks the
/// page whether the element under the pointer could scroll that way (a carousel, a wide table,
/// a map that handles the wheel itself); if it could, the page keeps the gesture. Otherwise an
/// arrow follows the fingers, and letting go past the threshold goes back or forward.
@MainActor
final class PageSwipeTracker {
    struct Swipe: Equatable {
        var back: Bool
        /// 0 to 1; at 1 letting go navigates.
        var progress: Double
    }

    /// How far the fingers travel, in points, for a swipe to navigate.
    static let distance: CGFloat = 150

    /// The page under the pointer, and the view it's in.
    var page: () -> BrowserPage? = { nil }
    weak var container: NSView?
    /// The arrow to show, or nil.
    var onChange: (Swipe?) -> Void = { _ in }

    private enum State {
        case idle
        /// Too early to tell which way the fingers go.
        case undecided
        /// Scrolling the page; ignored until the fingers lift.
        case declined
        /// Waiting for the page to say whether it scrolls sideways there.
        case asking(back: Bool)
        case tracking(back: Bool)
    }

    private var state = State.idle
    private var dx: CGFloat = 0
    private var dy: CGFloat = 0
    /// Bumped per gesture, so a late answer from the page about an old one is ignored.
    private var gesture = 0
    private var passedThreshold = false
    private var monitor: Any?

    init() {
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event) }
            return event
        }
    }

    func stop() {
        monitor.map(NSEvent.removeMonitor)
        monitor = nil
    }

    private func handle(_ event: NSEvent) {
        guard let container, event.window === container.window, event.hasPreciseScrollingDeltas else { return }
        switch event.phase {
        case .began:
            gesture += 1
            dx = 0
            dy = 0
            passedThreshold = false
            let inside = container.bounds.contains(container.convert(event.locationInWindow, from: nil))
            let wanted = inside && NSEvent.isSwipeTrackingFromScrollEventsEnabled && page()?.hasNativeSwipeNavigation == false
            state = wanted ? .undecided : .declined
            onChange(nil)
        case .changed:
            // Which way the fingers moved, whatever the natural scrolling setting.
            dx += event.isDirectionInvertedFromDevice ? event.scrollingDeltaX : -event.scrollingDeltaX
            dy += abs(event.scrollingDeltaY)
            switch state {
            case .undecided:
                if dy > 6, dy >= abs(dx) {
                    state = .declined
                } else if abs(dx) > 12, abs(dx) > dy * 2 {
                    begin(back: dx > 0, at: event)
                }
            case .tracking(let back):
                report(back: back)
            default:
                break
            }
        case .ended, .cancelled:
            if case .tracking(let back) = state, event.phase == .ended, travel(back: back) >= Self.distance {
                if back { page()?.goBack() } else { page()?.goForward() }
            }
            state = .idle
            onChange(nil)
        default:
            break
        }
    }

    /// Fingers to the right go back (the page slides in from the left).
    private func travel(back: Bool) -> CGFloat { max(0, back ? dx : -dx) }

    private func begin(back: Bool, at event: NSEvent) {
        guard let page = page(), let container, back ? page.canGoBack : page.canGoForward else {
            state = .declined
            return
        }
        state = .asking(back: back)
        let point = container.convert(event.locationInWindow, from: nil)
        let zoom = max(page.zoomFactor, 0.1)
        let x = point.x / zoom
        let y = (container.isFlipped ? point.y : container.bounds.height - point.y) / zoom
        let id = gesture
        page.evaluate(SwipeScript.canScroll(x: x, y: y)) { [weak self] json in
            guard let self, self.gesture == id, case .asking(let back) = self.state else { return }
            let answer = json.flatMap { try? JSONDecoder().decode(SwipeScript.Answer.self, from: Data($0.utf8)) }
            // Fingers going right scroll the page toward its left edge.
            let pageScrolls = answer.map { $0.handled || (back ? $0.left : $0.right) } ?? false
            if pageScrolls {
                self.state = .declined
            } else {
                self.state = .tracking(back: back)
                self.report(back: back)
            }
        }
    }

    private func report(back: Bool) {
        let progress = min(1, Double(travel(back: back) / Self.distance))
        if progress >= 1, !passedThreshold {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        }
        passedThreshold = progress >= 1
        onChange(Swipe(back: back, progress: progress))
    }
}

/// The page side of swipe navigation.
enum SwipeScript {
    /// Runs in every Chromium page: notes when the page's own wheel handler took a scroll
    /// (maps, carousels and editors that move with the wheel themselves).
    static let source = """
    (() => {
      if (window.__embarkSwipe) return;
      window.__embarkSwipe = { handled: -1e9 };
      addEventListener('wheel', (e) => {
        if (e.defaultPrevented && Math.abs(e.deltaX) > Math.abs(e.deltaY)) window.__embarkSwipe.handled = performance.now();
      }, { passive: true });
    })();
    """

    /// Whether anything under (x, y), in CSS pixels, can still scroll left or right.
    static func canScroll(x: Double, y: Double) -> String {
        """
        (() => {
          let left = false, right = false;
          const check = (el) => {
            if (el.scrollWidth <= el.clientWidth + 1) return;
            const start = Math.abs(el.scrollLeft);
            if (start > 1) left = true;
            if (start + el.clientWidth < el.scrollWidth - 1) right = true;
          };
          for (let el = document.elementFromPoint(\(x), \(y)); el; el = el.parentElement) {
            if (/(auto|scroll)/.test(getComputedStyle(el).overflowX)) check(el);
          }
          if (document.scrollingElement) check(document.scrollingElement);
          const handled = performance.now() - (window.__embarkSwipe?.handled ?? -1e9) < 400;
          return { left, right, handled };
        })()
        """
    }

    struct Answer: Decodable {
        var left: Bool
        var right: Bool
        var handled: Bool
    }
}

/// The arrow at the page's edge while swiping.
struct SwipeArrow: View {
    let swipe: PageSwipeTracker.Swipe

    var body: some View {
        let ready = swipe.progress >= 1
        Image(systemName: swipe.back ? "arrow.left" : "arrow.right")
            .font(.system(size: 17, weight: .semibold))
            .foregroundStyle(ready ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
            .frame(width: 44, height: 44)
            .background(ready ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.regularMaterial), in: Circle())
            .shadow(color: .black.opacity(0.15), radius: 6, y: 2)
            .scaleEffect(0.7 + 0.3 * swipe.progress)
            .opacity(min(1, swipe.progress * 2))
            // Slides in from the edge it's on: hidden at 0, 20pt in at 1.
            .offset(x: (swipe.back ? 1 : -1) * (-44 + 64 * swipe.progress))
            .animation(.snappy(duration: 0.15), value: ready)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: swipe.back ? .leading : .trailing)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}
