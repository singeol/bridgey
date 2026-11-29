import Darwin
import Foundation

@_silgen_name("NSExtensionMain")
private func bridgeyExtensionMain(
    _ argc: Int32,
    _ argv: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>
) -> Int32

exit(bridgeyExtensionMain(CommandLine.argc, CommandLine.unsafeArgv))
