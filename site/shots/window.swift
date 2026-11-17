// Helper for retake.py: sizes a Lean window, lists its window ids, types keys into it and
// presses a button, without bringing anything to the front. Needs the Accessibility permission
// for the terminal; taking the pictures needs Screen Recording.
import ApplicationServices
import CoreGraphics
import Foundation

let args = CommandLine.arguments
func fail(_ text: String) -> Never { FileHandle.standardError.write((text + "\n").data(using: .utf8)!); exit(2) }
guard args.count >= 2 else { fail("usage: window perm | request | size <pid> <w> <h> [which] | ids <pid> | keys <pid> <key>... | press <pid> <title>") }

func windows(_ pid: pid_t) -> [AXUIElement] {
    var value: CFTypeRef?
    AXUIElementCopyAttributeValue(AXUIElementCreateApplication(pid), kAXWindowsAttribute as CFString, &value)
    return value as? [AXUIElement] ?? []
}

func title(_ e: AXUIElement) -> String {
    var value: CFTypeRef?
    AXUIElementCopyAttributeValue(e, kAXTitleAttribute as CFString, &value)
    return value as? String ?? ""
}

func find(_ e: AXUIElement, _ wanted: String, depth: Int = 0) -> AXUIElement? {
    if title(e) == wanted { return e }
    guard depth < 12 else { return nil }
    var value: CFTypeRef?
    AXUIElementCopyAttributeValue(e, kAXChildrenAttribute as CFString, &value)
    for child in value as? [AXUIElement] ?? [] {
        if let hit = find(child, wanted, depth: depth + 1) { return hit }
    }
    return nil
}

switch args[1] {
case "perm":
    print("accessibility=\(AXIsProcessTrusted()) screen=\(CGPreflightScreenCaptureAccess())")
case "request":
    print("screen=\(CGRequestScreenCaptureAccess())")
case "size":
    // which: part of the window's title; empty for the first window.
    let pid = pid_t(args[2])!, which = args.count > 5 ? args[5] : ""
    guard let w = windows(pid).first(where: { which.isEmpty ? !title($0).hasPrefix("Lean Settings") : title($0).contains(which) }) else { fail("no such window") }
    var origin = CGPoint(x: 60, y: 60), size = CGSize(width: Double(args[3])!, height: Double(args[4])!)
    AXUIElementSetAttributeValue(w, kAXPositionAttribute as CFString, AXValueCreate(.cgPoint, &origin)!)
    AXUIElementSetAttributeValue(w, kAXSizeAttribute as CFString, AXValueCreate(.cgSize, &size)!)
case "ids":
    // One line per window of the app that is on screen: id, width, height.
    let pid = Int(args[2])!
    let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
    for w in list where w[kCGWindowOwnerPID as String] as? Int == pid && w[kCGWindowLayer as String] as? Int == 0 {
        let b = w[kCGWindowBounds as String] as? [String: Double] ?? [:]
        print(w[kCGWindowNumber as String] as? Int ?? 0, Int(b["Width"] ?? 0), Int(b["Height"] ?? 0))
    }
case "keys":
    // A key is a character, "esc", "return", or "ctrl+<letter>".
    let pid = pid_t(args[2])!
    let codes: [Character: CGKeyCode] = ["w": 13, "o": 31, "v": 9, "s": 1, "6": 22]
    for name in args.dropFirst(3) {
        var code: CGKeyCode = 0, flags: CGEventFlags = [], text: String? = name
        if name == "esc" { code = 53; text = nil }
        else if name == "return" { code = 36; text = nil }
        else if name.hasPrefix("ctrl+") { code = codes[name.last!] ?? 0; flags = .maskControl; text = nil }
        for down in [true, false] {
            guard let e = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down) else { fail("no event") }
            e.flags = flags
            if let text { let u = Array(text.utf16); e.keyboardSetUnicodeString(stringLength: u.count, unicodeString: u) }
            e.postToPid(pid)
        }
        usleep(150_000)
    }
case "press":
    let pid = pid_t(args[2])!
    for w in windows(pid) {
        if let button = find(w, args[3]) { AXUIElementPerformAction(button, kAXPressAction as CFString); exit(0) }
    }
    fail("no button titled \(args[3])")
default:
    fail("unknown command \(args[1])")
}
