import os

/// Unified logging (Console.app, or `log stream --predicate 'subsystem == "com.pixelfocus.app"'`).
/// What happened and what went wrong, for diagnosing a problem afterwards: launch and quit,
/// commands, display changes, updates, other processes not answering. Never per frame, and
/// nothing about what's on screen (no window titles, no app contents): values are public only
/// when they're PixelFocus's own (versions, command names, counts).
nonisolated enum Log {
    static let subsystem = "com.pixelfocus.app"
    static let app = Logger(subsystem: subsystem, category: "app")
    static let commands = Logger(subsystem: subsystem, category: "commands")
    static let displays = Logger(subsystem: subsystem, category: "displays")
    static let updates = Logger(subsystem: subsystem, category: "updates")
    static let focus = Logger(subsystem: subsystem, category: "focus")
}
