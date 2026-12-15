import Foundation
import Darwin

func systemFixtures() throws {
    let root = fm.currentDirectoryPath + "/system-fixture-" + UUID().uuidString
    let locations = SystemLocations(userHome: root + "/user", varTemp: root + "/var/tmp", temp: [root + "/tmp"])
    try mkdir(root)
    defer { try? fm.removeItem(atPath: root) }

    let options = Options()
    let busy = Busy()
    func put(_ path: String) throws {
        try mkdir((path as NSString).deletingLastPathComponent)
        try file(path)
    }
    func populated(_ folder: String, _ name: String = "data") throws {
        try put(folder + "/" + name)
        try age(folder)
    }
    func preview(_ settings: Options = options, _ open: Busy = Busy()) -> [Item] {
        var report = Report()
        locations.scan(into:&report, options:settings, busy:open, now:now, progress:{ _ in })
        return report.items
    }
    func erase(_ item: Item, _ open: Busy = Busy()) throws {
        try eraseLocal(item,options,open,locations.temp,locations:locations)
    }

    let tmp = locations.temp[0]
    let persistentTemp = locations.varTemp + "/older.tmp"
    let cache = locations.caches + "/test.app.cache"
    let archived = locations.logs + "/My App/logs/host.log.2.gz"
    let project = locations.derived + "/My-App-" + String(repeating:"a", count:28)
    let build = project + "/Build"
    let shared = locations.derived + "/ModuleCache.noindex"
    let chat = tmp + "/.com.openai.chat.123"
    let codex = tmp + "/com.openai.codex.abc"
    let claude = tmp + "/claude-501"
    let support = locations.userHome + "/Library/Application Support"
    let cli = locations.userHome + "/.codex/tmp/staging"
    let appCache = support + "/Claude/Code Cache"
    let protected = root + "/keep-original"
    try put(protected)
    try put(persistentTemp)
    try put(tmp + "/unrelated.tmp")
    try populated(cache)
    try put(archived)
    try put(locations.logs + "/plain.log")
    try populated(build)
    try fm.createSymbolicLink(atPath:build + "/artifact-link",withDestinationPath:protected)
    try age(build + "/artifact-link")
    try age(build)
    try populated(shared)
    try populated(chat)
    try populated(codex)
    try populated(claude)
    try populated(cli)
    try populated(appCache)
    try populated(locations.caches + "/com.openai.chat")
    try populated(support + "/ChatGPT/tmp/job")
    try populated(locations.userHome + "/.claude/tmp/session-temp")
    try populated(locations.varTemp + "/codex-work")
    try populated(locations.caches + "/com.apple.Protected")
    try populated(locations.caches + "/project","package.json")
    try populated(locations.caches + "/with-lock","test.lock")
    try populated(locations.caches + "/do-not-sweep",".devsweep-keep")
    try populated(locations.caches + "/active")
    try Data([1]).write(to:URL(fileURLWithPath:locations.caches + "/active/recent"))
    try age(locations.caches + "/active")
    try populated(locations.caches + "/with-link")
    try fm.createSymbolicLink(atPath:locations.caches + "/with-link/link",withDestinationPath:protected)
    try age(locations.caches + "/with-link/link")
    try age(locations.caches + "/with-link")
    try populated(locations.caches + "/linked-file")
    try fm.linkItem(atPath:protected,toPath:locations.caches + "/linked-file/hard-link")
    try age(locations.caches + "/linked-file")
    try put(locations.logs + "/My App/notes.txt")
    try put(locations.logs + "/skip/.devsweep-keep")
    try put(locations.logs + "/skip/deeper/ignored.log")
    try put(locations.logs + "/data.log.plist")
    try put(project + "/SourcePackages/checkouts/project/data")
    try put(project + "/info.plist")
    try populated(locations.derived + "/CustomFolder")
    try populated(support + "/Claude/Local Storage")
    try populated(locations.userHome + "/.codex/.tmp/plugins")
    try populated(locations.userHome + "/.claude/projects")
    try populated(tmp + "/codex-sensitive","session.jsonl")
    try populated(tmp + "/claude-state","settings.json")
    try populated(tmp + "/codex-settings","config.toml")
    try populated(tmp + "/chatgpt-history","chats")
    try populated(locations.varTemp + "/claude-auth","auth.json")
    try put(locations.varTemp + "/ssh-token")
    try fm.createSymbolicLink(atPath:locations.logs + "/link",withDestinationPath:root)

    let items = preview()
    let byPath = Dictionary(uniqueKeysWithValues:items.map { ($0.key,$0) })
    check(Set(items.compactMap { $0.system?.area }) == Set(SystemArea.allCases), "All seven system sections represented")
    check(byPath[persistentTemp]?.system == .temporary(.variableTemp), "Only eligible /var/tmp contents")
    check(byPath[cache]?.system == .cache(.caches), "Old application cache")
    check(byPath[archived]?.system == .log && byPath[locations.logs + "/plain.log"]?.system == .log, "Nested, rotated and plain logs")
    check(byPath[build]?.system == .derived && byPath[shared]?.system == .derived, "Generated Xcode artifacts and shared modules")
    check(byPath[chat]?.system == .temporary(.chatGPT) && byPath[codex]?.system == .temporary(.codex)
          && byPath[claude]?.system == .temporary(.claude), "Assistant temporary file routing")
    check(byPath[cli]?.system == .temporary(.codex) && byPath[appCache]?.system == .cache(.claude)
          && byPath[locations.caches + "/com.openai.chat"]?.system == .cache(.chatGPT), "Known assistant caches and CLI temp paths")
    check(byPath[support + "/ChatGPT/tmp/job"]?.system == .temporary(.chatGPT)
          && byPath[locations.userHome + "/.claude/tmp/session-temp"]?.system == .temporary(.claude)
          && byPath[locations.varTemp + "/codex-work"]?.system == .temporary(.codex), "App temp roots and assistant /var/tmp entries")
    check(items.filter { $0.group == .temp }.map(\.key) == [tmp + "/unrelated.tmp"], "No overlap with ordinary temp items")
    check(items.count == 16, "Protected, active, mixed-age, linked and unrelated data excluded")
    check(regular(protected) && regular(persistentTemp) && regular(archived), "Preview never deletes files")

    var strict = options
    strict.systemDays = 180
    check(preview(strict).allSatisfy { $0.group == .temp || $0.system?.days(options) == options.tempDays }, "System age is independent of temp age")
    strict = options
    strict.tempDays = 180
    check(preview(strict).allSatisfy { $0.group == .system && $0.system?.days(options) == options.systemDays }, "Temp age covers assistant and /var/tmp files")
    var open = busy
    open.mark(cache + "/data")
    open.mark(project + "/info.plist")
    check(!preview(options,open).contains(where:{ $0.key == cache || $0.key == build }), "Skip an open cache and busy Xcode project")
    mustSkip("Do not remove a newly opened cache") { try erase(byPath[cache]!,open) }
    mustSkip("Do not accept an arbitrary system path") { _ = try localItem(.system,protected,options,busy,now,locations:locations) }
    mustSkip("Reject log path traversal") {
        _ = try localItem(.system,locations.logs + "/../Logs/plain.log",options,busy,now,locations:locations)
    }
    try put(locations.logs + "/My App/.devsweep-keep")
    mustSkip("Honor keep markers added to log ancestors after preview") { try erase(byPath[archived]!) }
    try file(codex + "/data")
    mustSkip("Recheck a changed assistant temp tree") { try erase(byPath[codex]!) }
    try fm.moveItem(atPath:cache,toPath:root + "/replaced")
    try fm.createSymbolicLink(atPath:cache,withDestinationPath:root + "/replaced")
    mustSkip("Reject a swapped cache symlink") { try erase(byPath[cache]!) }
    try erase(byPath[build]!)
    try erase(byPath[appCache]!)
    try erase(byPath[persistentTemp]!)
    try erase(byPath[locations.logs + "/plain.log"]!)
    check(!folder(build) && !folder(appCache) && !regular(persistentTemp) && !regular(locations.logs + "/plain.log"),
          "Remove reviewed items across all four storage types")
    check(regular(protected) && regular(project + "/SourcePackages/checkouts/project/data") && regular(project + "/info.plist")
          && regular(support + "/Claude/Local Storage/data") && regular(archived) && regular(locations.logs + "/My App/notes.txt"),
          "Preserve unselected files, package checkouts, app state and symlink targets")
    var alias = Busy()
    alias.mark("/var/tmp/test/scratch")
    alias.mark("/System/Volumes/Data/var/tmp/other/scratch")
    check(alias.paths.contains("/private/var/tmp/other"), "Normalize data-volume aliases before checking temp paths")
    check(alias.paths.contains("/private/var/tmp/test"), "Normalize /var/tmp for open file checks")
}
