import AppKit
import ApplicationServices

enum ReplaceOutcome {
    case replaced
    case staleText
    case copiedFallback
}

extension AXUIElement {
    static let systemWide = AXUIElementCreateSystemWide()

    func value(_ attribute: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(self, attribute as CFString, &value) == .success else { return nil }
        return value
    }

    /// Fetches multiple AX attributes in a single Mach IPC round-trip.
    func batchValues(_ attributes: CFArray) -> [AnyObject]? {
        var values: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(self, attributes, [], &values) == .success,
              let array = values as? [AnyObject] else { return nil }
        return array
    }

    static func unpackRect(position: AnyObject?, size: AnyObject?) -> CGRect? {
        guard let origin = unpack(position, CGPoint.self, .cgPoint),
              let dims = unpack(size, CGSize.self, .cgSize) else { return nil }
        return CGRect(origin: origin, size: dims)
    }

    func string(_ attribute: String) -> String? { value(attribute) as? String }

    func element(_ attribute: String) -> AXUIElement? {
        guard let value = value(attribute), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    func isSettable(_ attribute: String) -> Bool {
        var settable: DarwinBoolean = false
        return AXUIElementIsAttributeSettable(self, attribute as CFString, &settable) == .success && settable.boolValue
    }

    @discardableResult
    func set(_ attribute: String, _ value: CFTypeRef) -> Bool {
        AXUIElementSetAttributeValue(self, attribute as CFString, value) == .success
    }

    var isEditable: Bool {
        guard string(kAXSubroleAttribute) != kAXSecureTextFieldSubrole else { return false }
        if isSettable(kAXValueAttribute) || isSettable(kAXSelectedTextAttribute) { return true }
        if let ancestor = element("AXEditableAncestor") {
            return ancestor.isSettable(kAXValueAttribute) || ancestor.isSettable(kAXSelectedTextAttribute)
        }
        return false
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

    /// Replaces `expectedOriginal` at `range` using selection-replace first (preserving rich text),
    /// then whole-value replace, and finally copying to clipboard if the app blocks AX writes.
    func replace(range: NSRange, expectedOriginal: String, with replacement: String) -> ReplaceOutcome {
        guard let current = string(kAXValueAttribute) else { return copyFallback(replacement, select: nil) }
        let ns = current as NSString
        let target: NSRange
        if NSMaxRange(range) <= ns.length, ns.substring(with: range) == expectedOriginal {
            target = range
        } else {
            let found = ns.range(of: expectedOriginal, options: .literal)
            guard found.location != NSNotFound else { return .staleText }
            target = found
        }
        let expectedFull = ns.replacingCharacters(in: target, with: replacement)

        var cfRange = CFRange(location: target.location, length: target.length)
        if let rangeValue = AXValueCreate(.cfRange, &cfRange),
           set(kAXSelectedTextRangeAttribute, rangeValue),
           set(kAXSelectedTextAttribute, replacement as CFString),
           string(kAXValueAttribute) == expectedFull {
            return .replaced
        }

        if set(kAXValueAttribute, expectedFull as CFString),
           string(kAXValueAttribute) == expectedFull {
            return .replaced
        }

        return copyFallback(replacement, select: target)
    }

    private func copyFallback(_ replacement: String, select range: NSRange?) -> ReplaceOutcome {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(replacement, forType: .string)
        if let range {
            var cfRange = CFRange(location: range.location, length: range.length)
            if let rangeValue = AXValueCreate(.cfRange, &cfRange) {
                set(kAXSelectedTextRangeAttribute, rangeValue)
            }
        }
        return .copiedFallback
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
