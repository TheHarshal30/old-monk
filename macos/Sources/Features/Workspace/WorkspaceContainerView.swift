#if os(macOS)
import AppKit

/// The window content view for a workspace: a resizable sidebar on the left, a
/// draggable divider, and the main pane filling the rest.
///
/// The sidebar can be collapsed entirely (width 0) for a distraction-free view
/// and resized by dragging the divider. Its width is persisted across launches.
/// When collapsed, a small floating button (top-left of the main pane) brings it
/// back; ⌘⌥B and the sidebar's own button also toggle it.
final class WorkspaceContainerView: NSView {
    static let defaultWidth: CGFloat = 220
    static let minWidth: CGFloat = 160
    static let maxWidth: CGFloat = 460
    private static let widthKey = "WorkspaceSidebarWidth"

    private let sidebarView: NSView
    private let dividerView: DividerHandleView
    private let mainView: NSView
    private var expandButton: NSButton!

    private var sidebarWidthConstraint: NSLayoutConstraint!
    private var dividerWidthConstraint: NSLayoutConstraint!

    private(set) var isSidebarVisible: Bool = true
    /// The current (expanded) sidebar width; restored when re-showing.
    private var currentWidth: CGFloat

    init(sidebar: NSView, main: NSView) {
        self.sidebarView = sidebar
        self.dividerView = DividerHandleView()
        self.mainView = main
        let saved = UserDefaults.standard.double(forKey: Self.widthKey)
        self.currentWidth = saved > 0
            ? min(max(CGFloat(saved), Self.minWidth), Self.maxWidth)
            : Self.defaultWidth
        super.init(frame: .zero)
        setup()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setup() {
        for v in [sidebarView, dividerView, mainView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }

        // Resize by dragging the divider; clamp and persist the width.
        dividerView.onDrag = { [weak self] dx in
            guard let self, self.isSidebarVisible else { return }
            let w = min(max(self.currentWidth + dx, Self.minWidth), Self.maxWidth)
            self.currentWidth = w
            self.sidebarWidthConstraint.constant = w
        }
        dividerView.onDragEnd = { [weak self] in
            guard let self else { return }
            UserDefaults.standard.set(Double(self.currentWidth), forKey: Self.widthKey)
        }

        sidebarWidthConstraint = sidebarView.widthAnchor.constraint(equalToConstant: currentWidth)
        dividerWidthConstraint = dividerView.widthAnchor.constraint(equalToConstant: 6)

        // Floating "show sidebar" button, only visible when collapsed.
        let button = NSButton(
            image: NSImage(systemSymbolName: "sidebar.left", accessibilityDescription: "Show sidebar")!,
            target: self,
            action: #selector(showSidebar))
        button.isBordered = false
        button.bezelStyle = .accessoryBar
        button.contentTintColor = .secondaryLabelColor
        button.translatesAutoresizingMaskIntoConstraints = false
        button.toolTip = "Show sidebar (⌘⌥B)"
        button.isHidden = true
        addSubview(button)
        expandButton = button

        NSLayoutConstraint.activate([
            // Sidebar pinned left, resizable width.
            sidebarView.topAnchor.constraint(equalTo: topAnchor),
            sidebarView.bottomAnchor.constraint(equalTo: bottomAnchor),
            sidebarView.leadingAnchor.constraint(equalTo: leadingAnchor),
            sidebarWidthConstraint,

            // Divider (draggable handle).
            dividerView.topAnchor.constraint(equalTo: topAnchor),
            dividerView.bottomAnchor.constraint(equalTo: bottomAnchor),
            dividerView.leadingAnchor.constraint(equalTo: sidebarView.trailingAnchor),
            dividerWidthConstraint,

            // Main pane fills the rest.
            mainView.topAnchor.constraint(equalTo: topAnchor),
            mainView.bottomAnchor.constraint(equalTo: bottomAnchor),
            mainView.leadingAnchor.constraint(equalTo: dividerView.trailingAnchor),
            mainView.trailingAnchor.constraint(equalTo: trailingAnchor),

            // Floating expand button.
            expandButton.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            expandButton.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            expandButton.widthAnchor.constraint(equalToConstant: 24),
            expandButton.heightAnchor.constraint(equalToConstant: 24),
        ])
    }

    @objc private func showSidebar() { setSidebarVisible(true) }

    /// Show or hide the sidebar. When hidden, the main pane expands to fill the
    /// full window width and the floating expand button appears.
    func setSidebarVisible(_ visible: Bool, animated: Bool = true) {
        guard visible != isSidebarVisible else { return }
        isSidebarVisible = visible

        let sidebarTarget: CGFloat = visible ? currentWidth : 0
        let dividerTarget: CGFloat = visible ? 6 : 0

        let apply = {
            self.sidebarWidthConstraint.constant = sidebarTarget
            self.dividerWidthConstraint.constant = dividerTarget
            self.layoutSubtreeIfNeeded()
        }

        sidebarView.isHidden = !visible
        dividerView.isHidden = !visible
        expandButton.isHidden = visible
        if animated {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.18
                ctx.allowsImplicitAnimation = true
                apply()
            }
        } else {
            apply()
        }
    }

    func toggleSidebar() {
        setSidebarVisible(!isSidebarVisible)
    }
}

/// A thin separator that draws a 1pt line centered in a wider, draggable hit
/// area and shows a horizontal-resize cursor.
final class DividerHandleView: NSView {
    var onDrag: ((CGFloat) -> Void)?
    var onDragEnd: (() -> Void)?

    private let line = CALayer()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        line.backgroundColor = NSColor.separatorColor.cgColor
        layer?.addSublayer(line)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        line.frame = NSRect(x: (bounds.width - 1) / 2, y: 0, width: 1, height: bounds.height)
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .resizeLeftRight)
    }

    // Capture the mouse-down so the drag sequence routes to this view.
    override func mouseDown(with event: NSEvent) {}

    override func mouseDragged(with event: NSEvent) {
        onDrag?(event.deltaX)
    }

    override func mouseUp(with event: NSEvent) {
        onDragEnd?()
    }
}
#endif
