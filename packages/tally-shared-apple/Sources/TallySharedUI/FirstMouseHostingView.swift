import AppKit
import SwiftUI

/// `NSHostingView` configured for borderless non-activating `NSPanel`s:
/// - Responds reliably on the first mouse click without activating the app.
/// - Defaults `sizingOptions = []` so SwiftUI subviews never propagate `.minSize`/`.maxSize` constraints up to the enclosing `NSWindow`.
@MainActor
public final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    public var isHitTestInteractive: Bool = true

    public required init(rootView: Content) {
        super.init(rootView: rootView)
        self.sizingOptions = []
    }

    public convenience init(rootView: Content, sizingOptions: NSHostingSizingOptions) {
        self.init(rootView: rootView)
        self.sizingOptions = sizingOptions
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    public override func hitTest(_ point: NSPoint) -> NSView? {
        isHitTestInteractive ? super.hitTest(point) : nil
    }
}

/// An explicit drag region keeps SwiftUI controls and native panel dragging independent.
public struct StudioWindowDragArea: NSViewRepresentable {
    public var onChanged: (CGSize) -> Void
    public var onEnded: () -> Void
    public var onClick: (() -> Void)?
    public var onBuildContextMenu: (@MainActor @Sendable () -> NSMenu)?

    public init(
        onChanged: @escaping (CGSize) -> Void,
        onEnded: @escaping () -> Void,
        onClick: (() -> Void)? = nil,
        onBuildContextMenu: (@MainActor @Sendable () -> NSMenu)? = nil
    ) {
        self.onChanged = onChanged
        self.onEnded = onEnded
        self.onClick = onClick
        self.onBuildContextMenu = onBuildContextMenu
    }

    public func makeNSView(context: Context) -> StudioWindowDragNSView {
        let view = StudioWindowDragNSView()
        updateNSView(view, context: context)
        return view
    }

    public func updateNSView(_ view: StudioWindowDragNSView, context: Context) {
        view.onChanged = onChanged
        view.onEnded = onEnded
        view.onClick = onClick
        view.onBuildContextMenu = onBuildContextMenu
    }
}

public final class StudioWindowDragNSView: NSView {
    var onChanged: ((CGSize) -> Void)?
    var onEnded: (() -> Void)?
    var onClick: (() -> Void)?
    var onBuildContextMenu: (@MainActor @Sendable () -> NSMenu)?
    private var mouseDownLocation: CGPoint?
    private var isDragging = false

    public override var mouseDownCanMoveWindow: Bool { false }
    public override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    public override func resetCursorRects() {
        addCursorRect(bounds, cursor: .arrow)
    }

    public override func menu(for event: NSEvent) -> NSMenu? {
        onBuildContextMenu?() ?? super.menu(for: event)
    }

    public override func mouseDown(with event: NSEvent) {
        let start = NSEvent.mouseLocation
        mouseDownLocation = start
        isDragging = false
        guard let window else { return }

        window.trackEvents(
            matching: [.leftMouseDragged, .leftMouseUp],
            timeout: NSEvent.foreverDuration,
            mode: .eventTracking
        ) { [weak self] tracked, stop in
            guard let self, let tracked else { return }
            switch tracked.type {
            case .leftMouseDragged:
                let point = NSEvent.mouseLocation
                let translation = CGSize(width: point.x - start.x, height: point.y - start.y)
                guard self.isDragging || hypot(translation.width, translation.height) >= 3 else { return }
                self.isDragging = true
                NSCursor.closedHand.set()
                self.onChanged?(translation)
            case .leftMouseUp:
                self.mouseDownLocation = nil
                if self.isDragging {
                    self.onEnded?()
                    NSCursor.arrow.set()
                } else {
                    self.onClick?()
                }
                self.isDragging = false
                stop.pointee = true
            default:
                break
            }
        }
    }

    public override func mouseDragged(with event: NSEvent) {
        guard let start = mouseDownLocation else { return }
        let point = NSEvent.mouseLocation
        let translation = CGSize(width: point.x - start.x, height: point.y - start.y)
        guard isDragging || hypot(translation.width, translation.height) >= 4 else { return }
        isDragging = true
        NSCursor.closedHand.set()
        onChanged?(translation)
    }

    public override func mouseUp(with event: NSEvent) {
        guard mouseDownLocation != nil else { return }
        mouseDownLocation = nil
        if isDragging {
            onEnded?()
            NSCursor.arrow.set()
        } else {
            onClick?()
        }
        isDragging = false
    }
}

/// A click-through panel also needs pointer moves delivered to the application below it.
/// Observe both routes while visible and leave the event with its original recipient.
@MainActor
public final class DesktopPointerMonitor {
    nonisolated(unsafe) private var global: Any?
    nonisolated(unsafe) private var local: Any?

    public init() {}

    public func start(_ moved: @escaping @MainActor () -> Void) {
        guard local == nil else { return }
        let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .leftMouseUp]
        global = NSEvent.addGlobalMonitorForEvents(matching: mask) { _ in
            MainActor.assumeIsolated { moved() }
        }
        local = NSEvent.addLocalMonitorForEvents(matching: mask) { event in
            MainActor.assumeIsolated { moved() }
            return event
        }
    }

    public func stop() {
        if let local { NSEvent.removeMonitor(local) }
        if let global { NSEvent.removeMonitor(global) }
        local = nil
        global = nil
    }

    deinit {
        if let local { NSEvent.removeMonitor(local) }
        if let global { NSEvent.removeMonitor(global) }
    }
}
