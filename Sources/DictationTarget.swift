import AppKit
import ApplicationServices

/// Retains the original AX element. It never looks up a different app/field when
/// delivering results, activates a window, sends keys, or touches the clipboard.
@MainActor
final class DictationTarget {
    let application: NSRunningApplication
    let name: String
    private let element: AXUIElement
    private var insertion: DictationInsertion
    private let canSetSelectedText: Bool
    private let canSetValue: Bool

    static var hasPermission: Bool { AXIsProcessTrusted() }
    static func requestPermission() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    static func capture(application: NSRunningApplication) throws -> DictationTarget {
        guard hasPermission else { throw AppError.message("Enable NoteTakerAI in System Settings → Privacy & Security → Accessibility, then return to your text field and choose Dictate again.") }
        guard !application.isTerminated, application.processIdentifier != ProcessInfo.processInfo.processIdentifier else {
            throw AppError.message("Click a text field in another app, then choose Dictate from the menu bar or press Control–Shift–D.")
        }
        let app = AXUIElementCreateApplication(application.processIdentifier)
        AXUIElementSetMessagingTimeout(app, 0.5)
        guard let focused = value(app, kAXFocusedUIElementAttribute), CFGetTypeID(focused) == AXUIElementGetTypeID() else {
            throw AppError.message("No editable text field was found in \(application.localizedName ?? "the selected app"). Click where you want to type, then try Dictate again.")
        }
        var field = focused as! AXUIElement
        // A web editor may expose a focused child inside its editable text area.
        for _ in 0..<6 {
            let role = value(field, kAXRoleAttribute) as? String ?? ""
            let subrole = value(field, kAXSubroleAttribute) as? String ?? ""
            guard subrole != "AXSecureTextField" && role != "AXSecureTextField" else {
                throw AppError.message("Dictation does not write into password fields.")
            }
            if [kAXTextAreaRole, kAXTextFieldRole, kAXComboBoxRole].contains(role),
               let text = value(field, kAXValueAttribute) as? String,
               let range = selectedRange(field) {
                let selected = settable(field, kAXSelectedTextAttribute) && settable(field, kAXSelectedTextRangeAttribute)
                let whole = settable(field, kAXValueAttribute)
                guard selected || whole else {
                    throw AppError.message("This text field in \(application.localizedName ?? "the selected app") does not allow direct dictation through macOS Accessibility. No text was changed.")
                }
                return try DictationTarget(application: application, element: field, text: text, range: range,
                                           selected: selected, whole: whole)
            }
            guard let parent = value(field, kAXParentAttribute), CFGetTypeID(parent) == AXUIElementGetTypeID() else { break }
            field = parent as! AXUIElement
        }
        throw AppError.message("The selected control in \(application.localizedName ?? "that app") is not a supported editable text field. Click a text field and try again.")
    }

    private init(application: NSRunningApplication, element: AXUIElement, text: String, range: NSRange,
                 selected: Bool, whole: Bool) throws {
        self.application = application
        name = application.localizedName ?? "Selected app"
        self.element = element
        insertion = try DictationInsertion(text: text, selection: range)
        canSetSelectedText = selected
        canSetValue = whole
        AXUIElementSetMessagingTimeout(element, 0.5)
    }

    func update(_ text: String) throws {
        guard !application.isTerminated else { throw AppError.message("\(name) closed. Dictation stopped; your dictated text has been saved.") }
        guard let current = Self.value(element, kAXValueAttribute) as? String else {
            throw AppError.message("The original text field is no longer available. Dictation stopped; your text has been saved.")
        }
        guard current == insertion.expected else {
            throw AppError.message("The destination text changed outside dictation. Dictation stopped to preserve those edits; your dictated text has been saved.")
        }
        let expected = insertion.composed(for: text)
        if current == expected { return }
        var error: AXError = .attributeUnsupported
        if canSetSelectedText {
            var range = CFRange(location: insertion.replacementRange.location, length: insertion.replacementRange.length)
            if let axRange = AXValueCreate(.cfRange, &range) {
                error = AXUIElementSetAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, axRange)
                if error == .success {
                    error = AXUIElementSetAttributeValue(element, kAXSelectedTextAttribute as CFString, insertion.replacement(for: text) as CFString)
                }
            }
        }
        if error != .success && canSetValue,
           (Self.value(element, kAXValueAttribute) as? String) == current {
            error = AXUIElementSetAttributeValue(element, kAXValueAttribute as CFString, expected as CFString)
        }
        guard error == .success, (Self.value(element, kAXValueAttribute) as? String) == expected else {
            throw AppError.message("\(name) did not accept dictation in the original field. Dictation stopped; your text is saved in NoteTakerAI.")
        }
        insertion.accept(text)
        var caret = CFRange(location: insertion.selection.location + insertion.insertedLength, length: 0)
        if let range = AXValueCreate(.cfRange, &caret) {
            _ = AXUIElementSetAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, range)
        }
    }

    private static func value(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &result) == .success else { return nil }
        return result
    }
    private static func settable(_ element: AXUIElement, _ attribute: String) -> Bool {
        var result = DarwinBoolean(false)
        return AXUIElementIsAttributeSettable(element, attribute as CFString, &result) == .success && result.boolValue
    }
    private static func selectedRange(_ element: AXUIElement) -> NSRange? {
        guard let object = value(element, kAXSelectedTextRangeAttribute), CFGetTypeID(object) == AXValueGetTypeID() else { return nil }
        let axRange = object as! AXValue
        guard AXValueGetType(axRange) == .cfRange else { return nil }
        var range = CFRange()
        guard AXValueGetValue(axRange, .cfRange, &range) else { return nil }
        return NSRange(location: range.location, length: range.length)
    }
}
