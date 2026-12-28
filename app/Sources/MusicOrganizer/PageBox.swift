import AppKit

/// The search box of the page that's showing, for ⌘F (`PageSearch.own`). Each is a SwiftUI text field, drawn
/// by AppKit; pages out of sight are in a window of their own (`PageHost`), so the boxes in this one are the
/// page's.
@MainActor
enum PageBox {
    /// Puts the typing cursor in it, what's there already picked, as clicking in it and pressing ⌘A
    /// would; false when the page has none.
    static func focus(in window: NSWindow) -> Bool {
        guard let box = top(in: window) else { return false }
        guard window.makeFirstResponder(box) else { return false }
        box.currentEditor()?.selectAll(nil)
        return true
    }

    /// What the box being typed in asks for ("Search for a video"), if one is (`Bench`).
    static func typing(in window: NSWindow) -> String? {
        ((window.firstResponder as? NSTextView)?.delegate as? NSTextField).map { $0.placeholderString ?? "a box" }
    }

    /// The highest one on the page: a page's search is above whatever else can be typed in there.
    private static func top(in window: NSWindow) -> NSTextField? {
        var found: (box: NSTextField, top: CGFloat)?
        func look(in view: NSView) {
            if let box = view as? NSTextField, box.isEditable, box.isEnabled, !box.isHiddenOrHasHiddenAncestor {
                let top = box.convert(box.bounds, to: nil).maxY
                if top > found?.top ?? -.infinity { found = (box, top) }
            }
            view.subviews.forEach(look(in:))
        }
        if let content = window.contentView { look(in: content) }
        return found?.box
    }
}
