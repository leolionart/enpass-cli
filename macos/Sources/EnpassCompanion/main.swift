import AppKit

// lets build-app.sh see whether macOS accepts the signature before it replaces the installed app
if CommandLine.arguments.contains("--check") { exit(0) }

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
