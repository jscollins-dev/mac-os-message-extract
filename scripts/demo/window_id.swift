// Prints "ID X Y WIDTH HEIGHT" (points) for an on-screen window owned by the
// given process id: the largest one, or with `smallest` the smallest one (a
// sheet is its own window). ID is for `screencapture -l`. Exits 1 if none.
//
// With `--check-permission` it exits 0 only if this terminal may record the
// screen; without that permission screencapture saves blank windows silently.
import CoreGraphics
import Foundation

let args = CommandLine.arguments
if args.count == 2 && args[1] == "--check-permission" {
    exit(CGPreflightScreenCaptureAccess() ? 0 : 1)
}
guard (2...3).contains(args.count), let pid = Int(args[1]) else {
    FileHandle.standardError.write("usage: window_id PID [smallest]\n".data(using: .utf8)!)
    exit(2)
}
let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
let owned = windows.filter {
    ($0[kCGWindowOwnerPID as String] as? Int) == pid && ($0[kCGWindowLayer as String] as? Int) == 0
}
func area(_ w: [String: Any]) -> Double {
    let b = w[kCGWindowBounds as String] as? [String: Double] ?? [:]
    return (b["Width"] ?? 0) * (b["Height"] ?? 0)
}
let pickSmallest = args.count == 3 && args[2] == "smallest"
let best = pickSmallest ? owned.min(by: { area($0) < area($1) }) : owned.max(by: { area($0) < area($1) })
guard let best, let id = best[kCGWindowNumber as String] as? Int,
      let b = best[kCGWindowBounds as String] as? [String: Double] else {
    exit(1)
}
print(id, Int(b["X"]!), Int(b["Y"]!), Int(b["Width"]!), Int(b["Height"]!))
