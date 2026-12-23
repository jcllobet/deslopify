import AppKit
import ApplicationServices

extension AXUIElement {
    static let systemWide = AXUIElementCreateSystemWide()

    func value(_ attribute: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(self, attribute as CFString, &value) == .success else { return nil }
        return value
    }

    func string(_ attribute: String) -> String? { value(attribute) as? String }

    func element(_ attribute: String) -> AXUIElement? {
        guard let value = value(attribute), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    func set(_ attribute: String, _ value: CFTypeRef) {
        AXUIElementSetAttributeValue(self, attribute as CFString, value)
    }

    var pid: pid_t? {
        var pid: pid_t = 0
        return AXUIElementGetPid(self, &pid) == .success ? pid : nil
    }

    /// The element frame in Accessibility coordinates: top-left origin on the primary screen.
    var frame: CGRect? {
        guard let position = unpack(value(kAXPositionAttribute), CGPoint.self, .cgPoint),
              let size = unpack(value(kAXSizeAttribute), CGSize.self, .cgSize) else { return nil }
        return CGRect(origin: position, size: size)
    }

    var visibleRange: NSRange? {
        unpack(value(kAXVisibleCharacterRangeAttribute), CFRange.self, .cfRange).map { NSRange(location: $0.location, length: $0.length) }
    }

    /// Screen bounds of a UTF-16 range in Accessibility coordinates, or nil when the app does not report them.
    func bounds(for range: NSRange) -> CGRect? {
        var cfRange = CFRange(location: range.location, length: range.length)
        guard let parameter = AXValueCreate(.cfRange, &cfRange) else { return nil }
        var result: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(self, kAXBoundsForRangeParameterizedAttribute as CFString, parameter, &result) == .success,
              let rect = unpack(result, CGRect.self, .cgRect), rect.width > 0, rect.height > 0 else { return nil }
        return rect
    }
}

func unpack<T>(_ reference: CFTypeRef?, _ type: T.Type, _ kind: AXValueType) -> T? {
    guard let reference, CFGetTypeID(reference) == AXValueGetTypeID() else { return nil }
    let value = reference as! AXValue
    guard AXValueGetType(value) == kind else { return nil }
    let pointer = UnsafeMutablePointer<T>.allocate(capacity: 1)
    defer { pointer.deallocate() }
    return AXValueGetValue(value, kind, pointer) ? pointer.pointee : nil
}

enum ScreenSpace {
    /// Converts a top-left-origin Accessibility rect to a bottom-left-origin AppKit rect.
    static func appKit(_ rect: CGRect) -> CGRect {
        let height = NSScreen.screens.first?.frame.height ?? 0
        return CGRect(x: rect.minX, y: height - rect.maxY, width: rect.width, height: rect.height)
    }
}
