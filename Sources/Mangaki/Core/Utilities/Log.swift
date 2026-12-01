import OSLog

extension Logger {
    /// App-wide subsystem, so Console filters catch every category.
    static func mangaki(_ category: String) -> Logger {
        Logger(subsystem: "app.mangaki.ios", category: category)
    }
}
