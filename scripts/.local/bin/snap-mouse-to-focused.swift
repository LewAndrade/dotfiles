import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

func focusedWindowFrame(for pid: pid_t) -> CGRect? {
    // 1. Try Accessibility API first (exact active window even with multiple windows).
    if AXIsProcessTrusted() {
        let appElem = AXUIElementCreateApplication(pid)
        var winRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(appElem, kAXFocusedWindowAttribute as CFString, &winRef) == .success,
           let winRef = winRef {
            let winElem = winRef as! AXUIElement
            var posRef: CFTypeRef?
            var sizeRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(winElem, kAXPositionAttribute as CFString, &posRef) == .success,
               AXUIElementCopyAttributeValue(winElem, kAXSizeAttribute as CFString, &sizeRef) == .success,
               let posRef = posRef, let sizeRef = sizeRef {
                var pos = CGPoint.zero
                var size = CGSize.zero
                if AXValueGetValue(posRef as! AXValue, .cgPoint, &pos),
                   AXValueGetValue(sizeRef as! AXValue, .cgSize, &size),
                   size.width > 20, size.height > 20 {
                    return CGRect(origin: pos, size: size)
                }
            }
        }
    }

    // 2. Fallback to CoreGraphics window list (works without Accessibility permission).
    guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] else {
        return nil
    }
    for win in list {
        guard let ownerPid = win[kCGWindowOwnerPID as String] as? pid_t,
              ownerPid == pid,
              let layer = win[kCGWindowLayer as String] as? Int,
              layer == 0,
              let boundsDict = win[kCGWindowBounds as String] as? [String: Any],
              let rect = CGRect(dictionaryRepresentation: boundsDict as CFDictionary),
              rect.width > 50, rect.height > 50 else {
            continue
        }
        return rect
    }
    return nil
}

func targetApp() -> NSRunningApplication? {
    if let front = NSWorkspace.shared.frontmostApplication,
       front.bundleIdentifier != "com.raycast.macos" {
        return front
    }
    // If Raycast is momentarily frontmost, pick the topmost normal window behind it.
    guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] else {
        return nil
    }
    for win in list {
        guard let pid = win[kCGWindowOwnerPID as String] as? pid_t,
              let layer = win[kCGWindowLayer as String] as? Int,
              layer == 0,
              let app = NSRunningApplication(processIdentifier: pid),
              app.bundleIdentifier != "com.raycast.macos",
              app.activationPolicy == .regular else {
            continue
        }
        return app
    }
    return nil
}

guard let app = targetApp(),
      let frame = focusedWindowFrame(for: app.processIdentifier) else {
    fputs("No focused window found\n", stderr)
    exit(1)
}

let center = CGPoint(x: frame.midX, y: frame.midY)
CGWarpMouseCursorPosition(center)
CGAssociateMouseAndMouseCursorPosition(1)
if let moveEvent = CGEvent(
    mouseEventSource: nil,
    mouseType: .mouseMoved,
    mouseCursorPosition: center,
    mouseButton: .left
) {
    moveEvent.post(tap: .cghidEventTap)
}
