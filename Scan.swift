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
    progress("Measuring Docker images and volumes…")
    do {
        let usage = try docker.storage(now:now)
        report.items += usage.items
        report.dockerTotals = usage.totals
    } catch { report.notes.append("Docker images and volumes · " + error.localizedDescription) }
    progress("Checking open files…")
    do {
        let busy = try Busy.read()
        SystemLocations.live.scan(into:&report, options:opts, busy:busy, now:now, progress:progress)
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
        if docker > 0 { parts.append(human(docker) + " in Docker (estimated)") }
        if !issues.isEmpty { parts.append("\(issues.count) incomplete") }
        return parts.joined(separator: " · ")
    }
}
func clean(_ selected: [Item], options: Options, confirmedImpact: Bool = false, confirmedVolumes: Bool = false,
           engine: Docker = Docker(), progress: Progress) -> Outcome {
    var result = Outcome()
    // Check files first so an extended cache prune cannot stale the open-file list.
    let files = selected.filter { $0.group == .modules || $0.group == .temp || $0.group == .system }
    let developer = selected.filter { $0.group == .developer }
    let storage = selected.filter { $0.group.isDockerStorage }
    var inventory: Result<DockerStorage,Error>?
    let containers = selected.filter { $0.group == .containers }
    let cache = selected.filter { $0.group == .cache }
    var lastCheck = Date.distantPast
    var busy = Busy()
    for item in files + developer + storage + cache + containers {
        progress("Rechecking " + item.title + "…")
        do {
            switch item.group {
            case .developer:
                try DeveloperLocations.live.erase(item, busy:Busy.read, confirmedImpact:confirmedImpact)
                result.local += item.size
            case .images, .volumes:
                // Take one new size and reference snapshot for the batch, before
                // removing any containers that might make more resources eligible.
                if inventory == nil { inventory = Result { try engine.storage() } }
                guard let snapshot = try inventory?.get() else { throw changed }
                try engine.removeStorage(item,inventory:snapshot,confirmedVolumes:confirmedVolumes)
                result.docker += item.size
            case .cache, .containers:
                result.docker += try engine.remove(item, days: options.dockerDays)
            case .temp, .modules, .system:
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
        if group == .developer && rows.isEmpty && report.usage.isEmpty { continue }
        print("\n\(group.rawValue)   \(rows.count) items   \(human(rows.bytes)) estimated")
        for row in rows {
            let prefix = row.system.map { $0.label + "  " } ?? ""
            let label = group == .containers || group == .developer || group.isDockerStorage ? row.title + "  " + row.detail : prefix + row.detail
            let age = row.developer == .ollama ? "" : group.isDockerStorage ? "created \(row.age)d ago  " : "\(row.age)d  "
            print("  \(human(row.size))  \(age)\(label.debugDescription)")
        }
    }
    if !report.usage.isEmpty {
        print("\nStorage in use · read-only · excluded from cleanup total")
        for row in report.usage {
            print("  \(human(row.bytes))  \(row.title.debugDescription)  \(row.reason)")
        }
    }
    for note in report.notes { print("\n" + note) }
    print("\nEstimated total   " + human(report.items.bytes) + "   ·   Nothing removed")
}

func developerReport(progress: Progress = { _ in }, update: (Report) -> Void = { _ in }) -> Report {
    let busy = try? Busy.read()
    var result = DeveloperLocations.live.scan(busy:busy,progress:progress,update:update)
    if busy == nil { result.notes.append("Developer cleanup disabled because open files could not be checked.") }
    return result
}
