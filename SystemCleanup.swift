import Foundation
import Darwin

enum SystemArea: String, CaseIterable, Identifiable {
    case variableTemp = "/var/tmp"
    case caches = "App caches"
    case logs = "Old logs"
    case derived = "Xcode Derived Data"
    case chatGPT = "ChatGPT"
    case codex = "Codex"
    case claude = "Claude"

    var id: String { rawValue }

    // Match complete names and known bundle prefixes, not arbitrary substrings.
    static func assistant(_ name: String) -> SystemArea? {
        let base = name.lowercased().drop(while: { $0 == "." })
        func matches(_ prefix: String) -> Bool {
            base == prefix || base.hasPrefix(prefix + ".") || base.hasPrefix(prefix + "-")
                || base.hasPrefix(prefix + "_")
        }
        if ["chatgpt","chatgpthelper","com.openai.chat","com.openai.chatgpt"].contains(where: matches) { return .chatGPT }
        if ["codex","com.openai.codex"].contains(where: matches) { return .codex }
        if ["claude","com.anthropic.claude","com.anthropic.claudefordesktop"].contains(where: matches) { return .claude }
        return nil
    }
}

enum SystemTarget: Equatable {
    case temporary(SystemArea), cache(SystemArea), log, derived
    var area: SystemArea {
        switch self {
        case .temporary(let area), .cache(let area): return area
        case .log: return .logs
        case .derived: return .derived
        }
    }
    var label: String {
        switch self {
        case .temporary(let app) where app != .variableTemp: return app.rawValue + " temp"
        case .cache(let app) where app != .caches: return app.rawValue + " cache"
        default: return area.rawValue
        }
    }
    private static let reserved: Set<String> = [
        "auth.json", "credentials", "credentials.json", "session storage", "local storage",
        "cookies", "chats", "sessions", "history", "projects", "worktrees", "sourcepackages",
        ".env", ".ssh", ".aws", "singletonlock", "lock", "transcripts", "conversations", "auth",
        "settings.json", "config.toml", "secrets", "plugins", "marketplaces"
    ]
    private static let protectedSuffixes = [
        ".lock", ".pid", ".sock", ".keychain", ".pem", ".jsonl", ".sqlite", ".sqlite-shm", ".sqlite-wal"
    ]
    func permits(_ name: String, _ st: stat) -> Bool {
        let lower = name.lowercased()
        guard !Self.reserved.contains(lower), !Self.protectedSuffixes.contains(where:lower.hasSuffix),
              self == .derived || !lower.hasSuffix(".app") else { return false }
        return (st.st_mode & S_IFMT) != S_IFREG || st.st_nlink == 1
    }
    func days(_ options: Options) -> Int {
        if case .temporary = self { return options.tempDays }
        return options.systemDays
    }
}

// These roots are independent of the user-configurable Node project search paths.
// Tests substitute a private directory tree for the entire set.
struct SystemLocations {
    static let live = SystemLocations(userHome: home, varTemp: "/private/var/tmp", temp: temporaryRoots())
    let userHome: String
    let varTemp: String
    let temp: [String]
    var caches: String { userHome + "/Library/Caches" }
    var logs: String { userHome + "/Library/Logs" }
    var derived: String { userHome + "/Library/Developer/Xcode/DerivedData" }
    private var appFolders: [String: SystemArea] {
        let support = userHome + "/Library/Application Support/"
        return [support + "ChatGPT": .chatGPT, support + "com.openai.chat": .chatGPT,
                support + "Codex": .codex, support + "com.openai.codex": .codex,
                support + "Claude": .claude, support + "com.anthropic.claudefordesktop": .claude]
    }
    private var appTemp: [String: SystemArea] {
        var roots: [String: SystemArea] = [userHome + "/.codex/tmp": .codex, userHome + "/.claude/tmp": .claude]
        for (base,app) in appFolders {
            roots[base + "/tmp"] = app
            roots[base + "/Temp"] = app
        }
        return roots
    }
    private static let webCaches: Set<String> = ["Cache","Code Cache","GPUCache","DawnGraphiteCache",
                                                  "GraphiteDawnCache","DawnWebGPUCache","GPUPersistentCache"]
    private static let sharedXcode: Set<String> = ["ModuleCache.noindex","SDKStatCaches.noindex","SymbolCache.noindex",
                                                   "CompilationCache.noindex","SDKExplicitPrecompiledModules"]
    private static let projectXcode: Set<String> = ["Build","Index.noindex","Logs","SymbolCache","TextIndex"]
    private static func project(_ name: String) -> Bool {
        name.range(of: #"^.+-[a-z]{28}$"#, options: .regularExpression) != nil
    }
    private static func logFile(_ name: String) -> Bool {
        name.lowercased().range(of: #"\.log(\.[0-9]+)?(\.gz|\.bz2|\.xz)?$"#, options: .regularExpression) != nil
    }

    // Apply the same location, type, and keep-marker policy during preview and removal.
    func target(_ path: String) -> SystemTarget? {
        let parts = path.components(separatedBy: "/")
        guard parts.first == "", parts.dropFirst().allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }),
              let name = parts.last, tempNameAllowed(name) else { return nil }
        let parent = (path as NSString).deletingLastPathComponent
        guard metadata(parent + "/.devsweep-keep") == nil else { return nil }
        if temp.contains(parent) || parent == varTemp {
            if let ai = SystemArea.assistant(name) { return .temporary(ai) }
            return parent == varTemp ? .temporary(.variableTemp) : nil
        }
        guard !name.hasPrefix(".") else { return nil }
        if parent == caches, folder(path) {
            guard name.lowercased() != "yarn" else { return nil }
            return .cache(SystemArea.assistant(name) ?? .caches)
        }
        if parent == derived, Self.sharedXcode.contains(name), folder(path) { return .derived }
        if (parent as NSString).deletingLastPathComponent == derived,
           Self.project((parent as NSString).lastPathComponent), Self.projectXcode.contains(name),
           folder(path), metadata(derived + "/.devsweep-keep") == nil { return .derived }
        if parent == logs || parent.hasPrefix(logs + "/") {
            guard Self.logFile(name), regular(path) else { return nil }
            var current = parent
            while current != logs {
                guard !((current as NSString).lastPathComponent.hasPrefix(".")),
                      metadata(current)?.st_uid == myID, metadata(current + "/.devsweep-keep") == nil
                else { return nil }
                current = (current as NSString).deletingLastPathComponent
            }
            guard metadata(logs + "/.devsweep-keep") == nil else { return nil }
            return .log
        }
        if let app = appTemp[parent] { return .temporary(app) }
        if let app = appFolders[parent], Self.webCaches.contains(name), folder(path) { return .cache(app) }
        return nil
    }

    func scan(into report: inout Report, options: Options, busy: Busy, now: TimeInterval, progress: Progress) {
        var skipped = [String]()
        func entries(_ root: String) -> [String] {
            guard folder(root), metadata(root + "/.devsweep-keep") == nil else { return [] }
            do {
                let fd = try openFolder(root)
                defer { close(fd) }
                return try names(fd)
            } catch { skipped.append(shortPath(root)); return [] }
        }
        func consider(_ path: String, group: Group = .system) {
            do {
                let item = try localItem(group,path,options,busy,now,locations:self)
                report.items.append(item)
            } catch let error as Problem where error == changed {
                // Busy, fresh, protected or empty.
            } catch { skipped.append(shortPath(path)) }
        }

        progress("Checking temporary files…")
        for root in temp + [varTemp] {
            for name in entries(root) {
                let path = root + "/" + name
                guard let st = metadata(path), st.st_uid == myID,
                      mtime(st) <= now - day * Double(options.tempDays) else { continue }
                let isSystem = root == varTemp || SystemArea.assistant(name) != nil
                consider(path, group: isSystem ? .system : .temp)
            }
        }
        progress("Checking application caches…")
        for name in entries(caches) { consider(caches + "/" + name) }
        for root in appFolders.keys where folder(root) {
            for name in Self.webCaches where folder(root + "/" + name) { consider(root + "/" + name) }
        }
        for root in appTemp.keys {
            for name in entries(root) { consider(root + "/" + name) }
        }
        progress("Looking for old logs…")
        func visitLogs(_ path: String, depth: Int) {
            guard depth < 24, metadata(path)?.st_uid == myID else { return }
            for name in entries(path) where !name.hasPrefix(".") {
                let child = path + "/" + name
                if folder(child) { visitLogs(child,depth:depth+1) }
                else if Self.logFile(name) { consider(child) }
            }
        }
        visitLogs(logs,depth:0)
        progress("Measuring Xcode Derived Data…")
        for name in entries(derived) {
            let path = derived + "/" + name
            if Self.sharedXcode.contains(name) { consider(path) }
            else if Self.project(name), folder(path), !busy.paths.contains(path) {
                for part in entries(path) where Self.projectXcode.contains(part) { consider(path + "/" + part) }
            }
        }
        for path in skipped.prefix(3) { report.notes.append("Could not read " + path) }
        if skipped.count > 3 { report.notes.append("Skipped \(skipped.count - 3) other inaccessible locations.") }
    }
}
