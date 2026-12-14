import Foundation

typealias Progress = (String) -> Void
func scan(_ opts: Options, progress: Progress = { _ in }) -> Report {
    var report = Report()
    let now = Date().timeIntervalSince1970
    let docker = Docker()
    progress("Checking Docker Desktop…")
    do {
        if let item = try docker.cache(opts.dockerDays,now) { report.items.append(item) }
    } catch { report.notes.append("Build cache · " + error.localizedDescription) }
    do {
        report.items += try docker.containers(opts.dockerDays,now)
    } catch { report.notes.append("Containers · " + error.localizedDescription) }
    progress("Checking open files…")
    do {
        let busy = try Busy.read()
        progress("Measuring temporary files…")
        for root in temporaryRoots() {
            guard let entries = try? fm.contentsOfDirectory(atPath: root) else {
                report.notes.append("Could not read " + shortPath(root))
                continue
            }
            for name in entries {
                let path = root + "/" + name
                if let item = try? localItem(.temp,path,opts,busy,now) { report.items.append(item) }
            }
        }
        var seen = Set<String>(), skipped = 0
        for root in opts.roots {
            progress("Looking for projects in " + shortPath(root) + "…")
            findProjects(root, { project in
                if seen.insert(project).inserted,
                   let item = try? localItem(.modules,project + "/node_modules",opts,busy,now) {
                    report.items.append(item)
                }
            }, &skipped)
        }
        if skipped > 0 { report.notes.append("Could not read \(skipped) project folders.") }
    } catch {
        report.notes.append("Local files skipped because open files could not be checked.")
    }
    report.items.sort { $0.size == $1.size ? $0.key < $1.key : $0.size > $1.size }
    report.free = freeBytes()
    return report
}
struct Outcome {
    var count = 0
    var local: Int64 = 0
    var docker: Int64 = 0
    var issues = [String]()
    var summary: String {
        var parts = ["\(count) removed"]
        if local > 0 { parts.append(human(local) + " in files (estimated)") }
        if docker > 0 { parts.append(human(docker) + " in Docker") }
        if !issues.isEmpty { parts.append("\(issues.count) incomplete") }
        return parts.joined(separator: " · ")
    }
}
func clean(_ selected: [Item], options: Options, progress: Progress) -> Outcome {
    var result = Outcome()
    let engine = Docker()
    // Check files first so an extended cache prune cannot stale the open-file list.
    let files = selected.filter { $0.group == .modules || $0.group == .temp }
    let containers = selected.filter { $0.group == .containers }
    let cache = selected.filter { $0.group == .cache }
    var lastCheck = Date.distantPast
    var busy = Busy()
    for item in files + cache + containers {
        progress("Rechecking " + item.title + "…")
        do {
            switch item.group {
            case .cache, .containers:
                result.docker += try engine.remove(item, days: options.dockerDays)
            case .temp, .modules:
                if Date().timeIntervalSince(lastCheck) > 5 {
                    busy = try Busy.read()
                    lastCheck = Date()
                }
                try eraseLocal(item, options, busy, temporaryRoots())
                result.local += item.size
            }
            result.count += 1
        } catch {
            result.issues.append(item.title + " — " + error.localizedDescription)
        }
    }
    return result
}
func printReport(_ report: Report) {
    print("Dev Sweep   ·   Read-only scan   ·   " + human(report.free) + " available")
    for group in Group.allCases {
        let rows = report.group(group)
        print("\n\(group.rawValue)   \(rows.count) items   \(human(rows.bytes)) estimated")
        for row in rows {
            let label = group == .containers ? row.title + "  " + row.detail : row.detail
            print("  \(human(row.size))  \(row.age)d  \(label.debugDescription)")
        }
    }
    for note in report.notes { print("\n" + note) }
    print("\nEstimated total   " + human(report.items.bytes) + "   ·   Nothing removed")
}
