import Foundation

// macOS starts an extension like any program; from here the system loads the class named in Info.plist
@_silgen_name("NSExtensionMain")
private func extensionMain(_ count: Int32, _ arguments: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>) -> Int32

exit(extensionMain(CommandLine.argc, CommandLine.unsafeArgv))
