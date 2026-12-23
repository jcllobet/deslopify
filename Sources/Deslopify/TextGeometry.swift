import ApplicationServices
import Foundation

/// Finds screen bounds for UTF-16 ranges of a focused text element's value.
///
/// Native text views answer `AXBoundsForRange` directly. Web editors such as Chrome `contenteditable`
/// fields (Slack, Gmail, Notion) do not, but their `AXStaticText` descendants do. For those, the value is
/// mapped onto the descendants in reading order and each range is measured inside the matching child.
struct TextGeometry {
    private struct Segment {
        let element: AXUIElement
        let start: Int
        let length: Int
    }

    private let element: AXUIElement
    private let segments: [Segment]?

    private static let maxDescendants = 4000

    init(element: AXUIElement, text: String, probe: NSRange?) {
        self.element = element
        if let probe, element.bounds(for: probe) == nil {
            segments = TextGeometry.segments(of: element, text: text as NSString)
        } else {
            segments = nil
        }
    }

    func bounds(for range: NSRange) -> CGRect? {
        guard let segments else { return element.bounds(for: range) }
        var result: CGRect?
        for segment in segments {
            let overlap = NSIntersectionRange(range, NSRange(location: segment.start, length: segment.length))
            guard overlap.length > 0,
                  let rect = segment.element.bounds(for: NSRange(location: overlap.location - segment.start, length: overlap.length))
            else { continue }
            result = result?.union(rect) ?? rect
        }
        return result
    }

    private static func segments(of root: AXUIElement, text: NSString) -> [Segment] {
        var segments: [Segment] = []
        var cursor = 0
        var visited = 0
        func walk(_ element: AXUIElement) {
            visited += 1
            guard visited < maxDescendants else { return }
            if element.string(kAXRoleAttribute) == kAXStaticTextRole, let value = element.string(kAXValueAttribute), !value.isEmpty {
                let found = text.range(of: value, options: .literal, range: NSRange(location: cursor, length: text.length - cursor))
                if found.location != NSNotFound {
                    segments.append(Segment(element: element, start: found.location, length: found.length))
                    cursor = NSMaxRange(found)
                }
                return
            }
            for child in element.value(kAXChildrenAttribute) as? [AXUIElement] ?? [] { walk(child) }
        }
        for child in root.value(kAXChildrenAttribute) as? [AXUIElement] ?? [] { walk(child) }
        return segments
    }
}
