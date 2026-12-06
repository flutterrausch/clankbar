// Keychain access through /usr/bin/security, like Claude and Claude Code themselves. Items they
// created already trust that tool, so reading them doesn't ask again after every ClankBar rebuild.

import Foundation

enum Keychain {
    /// The password of a generic item, without the trailing newline; nil if it's missing or refused.
    static func read(service: String, account: String? = nil) -> Data? {
        var args = ["find-generic-password", "-s", service, "-w"]
        if let account { args += ["-a", account] }
        guard let (status, out) = run(args), status == 0 else { return nil }
        return out.last == 0x0A ? out.dropLast() : out
    }

    @discardableResult
    static func run(_ args: [String], stdin: Data? = nil) -> (Int32, Data)? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        p.arguments = args
        let out = Pipe(), input = Pipe()
        p.standardOutput = out
        p.standardError = Pipe()
        p.standardInput = input
        guard (try? p.run()) != nil else { return nil }
        if let stdin { input.fileHandleForWriting.write(stdin) }
        try? input.fileHandleForWriting.close()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, data)
    }
}
