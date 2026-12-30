import SwiftUI

#if canImport(UIKit)
import UIKit

// Every screen hides the system navigation bar and draws its own header.
// With the bar hidden UIKit refuses both of its back swipes: the one from
// the screen edge and (iOS 26 and later) the one that starts anywhere in
// the content. `swipeBackEnabled()` turns both back on, so going back
// follows the finger and shows the previous screen underneath, the way it
// does in Apple's apps.

private struct SwipeBackEnabler: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> UIViewController {
        Controller()
    }

    func updateUIViewController(_ controller: UIViewController, context: Context) {
        controller.enableSwipeBackWhenPossible()
    }

    private final class Controller: UIViewController {
        override func didMove(toParent parent: UIViewController?) {
            super.didMove(toParent: parent)
            enableSwipeBackWhenPossible()
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            enableSwipeBackWhenPossible()
        }
    }
}

private extension UIViewController {
    func enableSwipeBackWhenPossible() {
        guard let navigationController else { return }
        SwipeBackGate.install(on: navigationController)
    }
}

/// Decides when a navigation controller's back swipes may start. It takes
/// the place of UIKit's own gatekeeper, which says no while the bar is
/// hidden.
private final class SwipeBackGate: NSObject, UIGestureRecognizerDelegate {
    private static var key: UInt8 = 0

    private weak var navigationController: UINavigationController?
    /// Where the finger went down for a swipe that starts in the content,
    /// in window coordinates. Nil when that touch was turned away.
    private var contentStart: CGPoint?

    static func install(on navigationController: UINavigationController) {
        let gate: SwipeBackGate
        if let existing = objc_getAssociatedObject(navigationController, &key) as? SwipeBackGate {
            gate = existing
        } else {
            gate = SwipeBackGate()
            gate.navigationController = navigationController
            objc_setAssociatedObject(navigationController, &key, gate, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        }

        // Only while there is something to go back to. At the root an
        // enabled recognizer can freeze the stack.
        let canPop = navigationController.viewControllers.count > 1
        for recognizer in gate.backSwipes(of: navigationController) {
            recognizer.isEnabled = canPop
            if recognizer.delegate !== gate { recognizer.delegate = gate }
        }
    }

    /// The swipe from the screen edge and, on iOS 26 and later, the swipe
    /// that starts anywhere in the content.
    private func backSwipes(of navigationController: UINavigationController) -> [UIGestureRecognizer] {
        var out: [UIGestureRecognizer] = []
        if let edge = navigationController.interactivePopGestureRecognizer { out.append(edge) }
        if #available(iOS 26.0, *), let content = navigationController.interactiveContentPopGestureRecognizer {
            out.append(content)
        }
        return out
    }

    private func isContentSwipe(_ recognizer: UIGestureRecognizer) -> Bool {
        if #available(iOS 26.0, *) {
            return recognizer === navigationController?.interactiveContentPopGestureRecognizer
        }
        return false
    }

    func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard isContentSwipe(recognizer) else { return true }
        // Things that use a sideways drag themselves keep it. The swipe
        // from the screen edge still works on top of them.
        let allowed = !SwipeBackShieldView.covers(touch, within: recognizer.view)
            && !startsOnSidewaysControl(touch, within: recognizer.view)
        contentStart = allowed ? touch.location(in: nil) : nil
        return allowed
    }

    func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
        guard let navigationController,
              navigationController.viewControllers.count > 1,
              navigationController.transitionCoordinator == nil else { return false }
        guard isContentSwipe(recognizer) else { return true }
        // Anywhere in the content, only a sideways drag toward the
        // trailing edge goes back. Everything else is a scroll. Measured
        // from where the finger went down: the recognizer's own
        // translation is not yet meaningful at this point.
        guard let start = contentStart else { return false }
        let now = recognizer.location(in: nil)
        let rightToLeft = recognizer.view?.effectiveUserInterfaceLayoutDirection == .rightToLeft
        let forward = rightToLeft ? start.x - now.x : now.x - start.x
        return forward > 0 && forward > abs(now.y - start.y)
    }

    func gestureRecognizer(_ recognizer: UIGestureRecognizer,
                           shouldRequireFailureOf other: UIGestureRecognizer) -> Bool {
        // A drag that starts at the screen edge belongs to the edge swipe.
        isContentSwipe(recognizer) && other === navigationController?.interactivePopGestureRecognizer
    }

    /// A slider, switch or text field, or a strip that scrolls sideways.
    private func startsOnSidewaysControl(_ touch: UITouch, within container: UIView?) -> Bool {
        var view = touch.view
        while let current = view, current !== container {
            if current is UIControl { return true }
            if let scroll = current as? UIScrollView, scroll.isScrollEnabled,
               scroll.contentSize.width > scroll.bounds.width + 1 {
                return true
            }
            view = current.superview
        }
        return false
    }
}

/// Marks an area that uses sideways drags itself (a chart you scrub, a
/// map, an opened swipe-to-delete row). Never takes a touch.
private final class SwipeBackShieldView: UIView {
    private static let all = NSHashTable<SwipeBackShieldView>.weakObjects()

    var isActive = true

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil {
            Self.all.remove(self)
        } else {
            Self.all.add(self)
        }
    }

    static func covers(_ touch: UITouch, within container: UIView?) -> Bool {
        guard let window = touch.window else { return false }
        let point = touch.location(in: window)
        return all.allObjects.contains { shield in
            shield.isActive
                && shield.window === window
                && (container.map { shield.isDescendant(of: $0) } ?? true)
                && shield.convert(shield.bounds, to: window).contains(point)
        }
    }
}

private struct SwipeBackShield: UIViewRepresentable {
    let isActive: Bool

    func makeUIView(context: Context) -> SwipeBackShieldView {
        let view = SwipeBackShieldView()
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        view.isActive = isActive
        return view
    }

    func updateUIView(_ view: SwipeBackShieldView, context: Context) {
        view.isActive = isActive
    }
}
#endif

extension View {
    /// Lets this screen be swiped back to the previous one, from the
    /// screen edge or from anywhere in its content.
    func swipeBackEnabled() -> some View {
        #if canImport(UIKit)
        background(SwipeBackEnabler().frame(width: 0, height: 0))
        #else
        self
        #endif
    }

    /// Keeps sideways drags that start on this view for the view itself,
    /// instead of treating them as a swipe back.
    func blocksSwipeBack(_ active: Bool = true) -> some View {
        #if canImport(UIKit)
        background(SwipeBackShield(isActive: active))
        #else
        self
        #endif
    }
}
