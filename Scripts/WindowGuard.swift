import CoreGraphics
import Foundation

// Watches a macOS test run for Scripts/test-macos.sh. It ends the run when a test process holds too many
// windows, when the run takes too long, or when the script itself is gone.
//
// Usage: WindowGuard <checkout>

let maximumWindowCount = 600
let maximumDuration = Duration.seconds(600)

/// Ends every test process that runs a bundle built in this checkout.
func endTests(in checkout: String) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/pkill")
    process.arguments = ["-KILL", "-f", "/(xctest|swiftpm-testing-helper) .*\(NSRegularExpression.escapedPattern(for: checkout))/\\.build/"]
    try? process.run()
    process.waitUntilExit()
}

/// The largest number of windows that one test process holds.
func windowCount() -> Int {
    let windows = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[CFString: Any]] ?? []
    let owners = windows.filter { $0[kCGWindowOwnerName] as? String == "xctest" }.compactMap { $0[kCGWindowOwnerPID] as? Int }
    return Dictionary(grouping: owners) { $0 }.values.map(\.count).max() ?? 0
}

guard CommandLine.arguments.count == 2 else {
    fatalError("Usage: WindowGuard <checkout>")
}

let checkout = CommandLine.arguments[1]
let start = ContinuousClock.now
while getppid() != 1 {
    let count = windowCount()
    if count > maximumWindowCount {
        endTests(in: checkout)
        print("error: Stopped the tests, because they held \(count) windows. See \"macOS tests and windows\" in AGENTS.md.")
        exit(1)
    }
    if ContinuousClock.now - start > maximumDuration {
        endTests(in: checkout)
        print("error: Stopped the tests after 10 minutes.")
        exit(1)
    }
    usleep(500_000)
}

endTests(in: checkout)
