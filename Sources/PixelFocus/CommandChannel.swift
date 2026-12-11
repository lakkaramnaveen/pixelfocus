import Foundation
import PixelFocusCore
import Security

/// How the `pixelfocus` command (and a second launch of the app) talks to the running app:
/// distributed notifications, which any process in the login session can post and observe.
///
/// So that only PixelFocus's own command can drive it, a random token is kept in a file only
/// this user can read (`~/Library/Application Support/PixelFocus/command-token`, 0600 in
/// a 0700 folder), and a command counts only with that token attached. Sandboxed apps can't read
/// the file, and can't attach anything to a distributed notification anyway; a program running
/// unsandboxed as the same user could read it, but could as well do anything the user can.
///
/// Replies (status, stats, doctor) go to a name the command picks at random for each request,
/// so other apps can't listen in (observing every distributed notification needs root since
/// macOS 10.15).
enum CommandChannel {
    static let tokenKey = "token"
    static let replyKey = "reply"
    static let replyPrefix = Notify.reply.rawValue + "."

    static var folder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("PixelFocus", isDirectory: true)
    }
    static var tokenURL: URL { folder.appendingPathComponent("command-token") }

    /// The running app's token (set by `makeToken` at launch).
    private(set) static var token: String?

    /// App side, at launch: the token, made once and kept. Not a new one per launch: a command
    /// sent while the app is starting (right after `open`, or a crash restart) would carry the
    /// previous one and be ignored. Remade if the file is missing, malformed, or readable by
    /// anyone else (wrong owner or permissions).
    @discardableResult
    static func makeToken() -> String? {
        if let t = readToken(), let a = try? FileManager.default.attributesOfItem(atPath: tokenURL.path),
           (a[.ownerAccountID] as? NSNumber)?.uint32Value == getuid(),
           ((a[.posixPermissions] as? NSNumber)?.intValue ?? 0o777) & 0o077 == 0 {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
            token = t
            return t
        }
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { return nil }
        let t = bytes.map { String(format: "%02x", $0) }.joined()
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
            // Created 0600 from the start (no moment where it's readable by others), then swapped in.
            let tmp = folder.appendingPathComponent(".command-token-\(UUID().uuidString)")
            guard fm.createFile(atPath: tmp.path, contents: Data(t.utf8), attributes: [.posixPermissions: 0o600]) else { return nil }
            if fm.fileExists(atPath: tokenURL.path) {
                _ = try fm.replaceItemAt(tokenURL, withItemAt: tmp)
            } else {
                try fm.moveItem(at: tmp, to: tokenURL)
            }
        } catch {
            return nil
        }
        token = t
        return t
    }

    /// Command side: the running app's token, if this user can read it.
    static func readToken() -> String? {
        guard let d = FileManager.default.contents(atPath: tokenURL.path),
              let t = String(data: d, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              t.count == 64 else { return nil }
        return t
    }

    /// Sends `command` to the running app; `reply` is where it should answer, for queries.
    static func send(_ command: Command, reply: Notification.Name? = nil) {
        var info: [String: String] = [:]
        if let t = readToken() { info[tokenKey] = t }
        if let reply { info[replyKey] = reply.rawValue }
        DistributedNotificationCenter.default().postNotificationName(
            Notify.name, object: command.wireValue, userInfo: info, deliverImmediately: true)
    }

    /// A fresh reply name for one request.
    static func newReplyName() -> Notification.Name {
        Notification.Name(replyPrefix + UUID().uuidString)
    }

    /// App side: whether a received command carries this launch's token (compared in constant time).
    static func isAuthorized(_ n: Notification) -> Bool {
        guard let expected = token, let got = n.userInfo?[tokenKey] as? String else { return false }
        return constantTimeEqual(expected, got)
    }

    /// App side: where to answer a query (only names of the form this channel hands out).
    static func replyName(_ n: Notification) -> Notification.Name? {
        guard let r = n.userInfo?[replyKey] as? String, r.hasPrefix(replyPrefix), r.count <= 128 else { return nil }
        return Notification.Name(r)
    }

    static func constantTimeEqual(_ a: String, _ b: String) -> Bool {
        let x = Array(a.utf8), y = Array(b.utf8)
        guard x.count == y.count else { return false }
        var diff: UInt8 = 0
        for i in x.indices { diff |= x[i] ^ y[i] }
        return diff == 0
    }
}
