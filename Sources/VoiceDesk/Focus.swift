import AppKit
import Carbon
import CryptoKit

enum Focus<T: Equatable> {
  case secure, unknown
  case field(T)
}
enum WriteOutcome { case secure, changed, uncertain, inserted }
struct Delivery<T: Equatable> {
  enum Result: Equatable { case discard, ready, uncertain, inserted, empty, ignored }
  var original: T?
  var pending: String?
  var consumed = false
  mutating func observe(_ focus: Focus<T>) -> Bool {
    switch focus {
    case .secure:
      pending = nil
      original = nil
      consumed = true
      return false
    case .unknown: original = nil
    case .field(let t): if original != t { original = nil }
    }
    return true
  }
  mutating func finish(_ text: String, focus: Focus<T>, write: (T, String) -> WriteOutcome) -> Result {
    guard !consumed else { return .ignored }
    guard observe(focus) else { return .discard }
    consumed = true
    guard !text.isEmpty else { return .empty }
    if let t = original {
      original = nil
      switch write(t, text) {
      case .secure: return .discard
      case .inserted: return .inserted
      case .uncertain:
        pending = text
        return .uncertain
      case .changed: break
      }
    }
    pending = text
    return .ready
  }
  mutating func copy(focus: Focus<T>, to clipboard: (String) -> Bool) -> Bool {
    guard observe(focus), let text = pending, clipboard(text) else { return false }
    pending = nil
    return true
  }
}

struct Target: Equatable {
  let pid: pid_t
  let window, element: AXUIElement
  let selection: NSRange
  let digest: SHA256.Digest
  static func == (a: Self, b: Self) -> Bool {
    a.pid == b.pid && CFEqual(a.window, b.window) && CFEqual(a.element, b.element)
      && a.selection == b.selection && a.digest == b.digest
  }
  static func value(_ el: AXUIElement, _ name: String) -> CFTypeRef? {
    var result: CFTypeRef?
    guard AXUIElementCopyAttributeValue(el, name as CFString, &result) == .success else {
      return nil
    }
    return result
  }
  static func child(_ el: AXUIElement, _ name: String) -> AXUIElement? {
    guard let item = value(el, name), CFGetTypeID(item) == AXUIElementGetTypeID() else {
      return nil
    }
    return (item as! AXUIElement)
  }
  @MainActor static func screen(_ window: AXUIElement) -> NSScreen? {
    guard let raw = value(window, kAXPositionAttribute), let dim = value(window, kAXSizeAttribute),
      CFGetTypeID(raw) == AXValueGetTypeID(), CFGetTypeID(dim) == AXValueGetTypeID()
    else { return nil }
    var p = CGPoint.zero
    var s = CGSize.zero
    guard AXValueGetValue(raw as! AXValue, .cgPoint, &p),
      AXValueGetValue(dim as! AXValue, .cgSize, &s), let primary = NSScreen.screens.first
    else { return nil }
    let center = CGPoint(x: p.x + s.width / 2, y: primary.frame.maxY - p.y - s.height / 2)
    return NSScreen.screens.first { $0.frame.contains(center) }
  }
  @MainActor static func current(full: Bool = true) -> Focus<Self> {
    if IsSecureEventInputEnabled() { return .secure }
    if NSApp?.isActive == true, let editor = NSApp.keyWindow?.firstResponder as? NSTextView,
      editor.isFieldEditor, editor.delegate is NSSecureTextField
    { return .secure }
    guard AXIsProcessTrusted(),
      let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier,
      pid != getpid()
    else { return .unknown }
    let app = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(app, 0.08)
    guard let e = child(app, kAXFocusedUIElementAttribute) else { return .unknown }
    AXUIElementSetMessagingTimeout(e, 0.08)
    let sub = value(e, kAXSubroleAttribute) as? String
    if sub == kAXSecureTextFieldSubrole || value(e, "AXProtectedContent") as? Bool == true {
      return .secure
    }
    guard full, let role = value(e, kAXRoleAttribute) as? String,
      role == kAXTextAreaRole || (role == kAXTextFieldRole && sub == "AXStandardTextField"),
      value(e, kAXEnabledAttribute) as? Bool == true,
      value(e, kAXFocusedAttribute) as? Bool == true,
      let w = child(app, kAXFocusedWindowAttribute), let owner = child(e, kAXWindowAttribute),
      CFEqual(w, owner),
      let raw = value(e, kAXSelectedTextRangeAttribute), CFGetTypeID(raw) == AXValueGetTypeID()
    else { return .unknown }
    var range = CFRange()
    var settable: DarwinBoolean = false
    var actual: pid_t = 0
    guard AXUIElementGetPid(e, &actual) == .success, actual == pid,
      AXValueGetValue(raw as! AXValue, .cfRange, &range), range.location >= 0, range.length >= 0,
      AXUIElementIsAttributeSettable(e, kAXSelectedTextAttribute as CFString, &settable)
        == .success, settable.boolValue,
      let string = value(e, kAXValueAttribute) as? String, string.utf16.count <= 100000,
      range.location <= string.utf16.count, range.length <= string.utf16.count - range.location
    else { return .unknown }
    return .field(
      Self(
        pid: pid, window: w, element: e,
        selection: NSRange(location: range.location, length: range.length),
        digest: SHA256.hash(data: Data(string.utf8))))
  }
  @MainActor func insert(_ text: String) -> WriteOutcome {
    if IsSecureEventInputEnabled() { return .secure }
    guard let before = Self.value(element, kAXValueAttribute) as? String,
      SHA256.hash(data: Data(before.utf8)) == digest, let range = Range(selection, in: before)
    else { return .changed }
    switch Self.current() {
    case .secure: return .secure
    case .unknown: return .changed
    case .field(let now): guard now == self else { return .changed }
    }
    guard AXIsProcessTrusted(), NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
    else { return .changed }
    if IsSecureEventInputEnabled() { return .secure }
    guard
      AXUIElementSetAttributeValue(element, kAXSelectedTextAttribute as CFString, text as CFString)
        == .success
    else { return .uncertain }
    return Self.value(element, kAXValueAttribute) as? String
      == before.replacingCharacters(in: range, with: text) ? .inserted : .uncertain
  }
}
