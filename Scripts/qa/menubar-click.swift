// Clicks one point for the live smoke's menu-bar step, then puts the pointer back.
// Usage: menubar-click X Y, in Quartz global points (origin at the main display's top left).
// The live smoke passes only the centre of Pacemark's own status item, as Enclosure Bar
// reported it. Posting events needs Accessibility for the app that runs the smoke.
import CoreGraphics
import Foundation

let arguments = CommandLine.arguments.dropFirst()
guard arguments.count == 2, let x = Double(arguments.first!), let y = Double(arguments.last!),
      x.isFinite, y.isFinite else {
    FileHandle.standardError.write(Data("Usage: menubar-click X Y\n".utf8))
    exit(64)
}
guard CGPreflightPostEventAccess() else {
    FileHandle.standardError.write(Data("""
        The app running the live smoke can't post clicks. Enable it under System Settings > \
        Privacy & Security > Accessibility, then run the smoke again.\n
        """.utf8))
    exit(77)
}

let target = CGPoint(x: x, y: y)
let original = CGEvent(source: nil)?.location
func post(_ type: CGEventType, at point: CGPoint) {
    CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left)?
        .post(tap: .cghidEventTap)
}
post(.mouseMoved, at: target)
usleep(150_000)
post(.leftMouseDown, at: target)
usleep(60_000)
post(.leftMouseUp, at: target)
usleep(100_000)
if let original { post(.mouseMoved, at: original) }
