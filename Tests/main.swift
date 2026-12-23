import Foundation
import Darwin
var checks = 0
func check(_ yes: Bool, _ name: String) {
    guard yes else { print("FAIL  " + name); exit(1) }
    checks += 1
    print("PASS  " + name)
}
func mustSkip(_ name: String, _ action: () throws -> Void) {
    do { try action(); check(false,name) } catch { check(true,name) }
}
let now = Date().timeIntervalSince1970
let old = now - 100*day
func age(_ path: String) throws {
    var ts = [timespec(tv_sec:Int(old),tv_nsec:0),timespec(tv_sec:Int(old),tv_nsec:0)]
    guard utimensat(AT_FDCWD,path,&ts,AT_SYMLINK_NOFOLLOW) == 0 else { throw inaccessible }
}
func file(_ path: String) throws {
    try Data(repeating:13,count:8192).write(to: URL(fileURLWithPath:path))
    try age(path)
}
func mkdir(_ path: String) throws {
    try fm.createDirectory(atPath:path,withIntermediateDirectories:true)
}

func fixtures() throws {
    let root = fm.currentDirectoryPath + "/sweep-fixture-" + UUID().uuidString
    try mkdir(root)
    defer { try? fm.removeItem(atPath:root) }
    let project = root + "/My Project"
    let modules = project + "/node_modules"
    var opts = Options()
    opts.roots = [root]
    let busy = Busy()
    let sentinel = root + "/keep-me"
    try file(sentinel)
    try mkdir(modules + "/.bin")
    try file(modules + "/dep")
    try fm.createSymbolicLink(atPath:modules + "/.bin/link",withDestinationPath:sentinel)
    for p in ["/.bin/link","/.bin",""] { try age(modules+p) }
    try age(project)
    func candidate() throws -> Item { try localItem(.modules,modules,opts,busy,now) }
    mustSkip("No package manifest") { _ = try candidate() }
    try file(project + "/package.json")
    mustSkip("Recently changed project") { _ = try candidate() }
    try age(project)
    var openFiles = Busy()
    openFiles.mark(project + "/src/index.js")
    mustSkip("Open file elsewhere in project") { _ = try localItem(.modules,modules,opts,openFiles,now) }
    let selected = try candidate()
    check(selected.size > 0 && selected.age >= 99,"Stale project with spaces and a .bin symlink")
    check(regular(modules + "/dep"),"Read-only scan preserves files")
    try file(project + "/.devsweep-keep")
    try age(project)
    mustSkip("Project exclusion marker") { _ = try candidate() }
    try fm.removeItem(atPath:project + "/.devsweep-keep")
    try age(project)
    try file(modules + "/dep")
    mustSkip("Replaced file with backdated mtime") { try eraseLocal(selected,opts,busy,[root]) }
    check(regular(modules + "/dep"),"No deletion after changed contents")
    let ready = try candidate()
    try eraseLocal(ready,opts,busy,[root])
    check(metadata(modules) == nil && regular(project+"/package.json") && regular(sentinel),
          "Removed only dependencies, kept project and link target")
    let tmp = root + "/tmp - fixture"
    try mkdir(tmp)
    try file(tmp+"/old")
    try age(tmp)
    func tempCandidate() throws -> Item { try localItem(.temp,tmp,opts,busy,now) }
    let before = try tempCandidate()
    try Data([2]).write(to: URL(fileURLWithPath:tmp + "/new"))
    try age(tmp)
    mustSkip("Fresh child inside old directory") { _ = try tempCandidate() }
    mustSkip("Fresh child after preview") { try eraseLocal(before,opts,busy,[root]) }
    try age(tmp+"/new")
    let safe = try tempCandidate()
    mustSkip("Outside temporary roots") { try eraseLocal(safe,opts,busy,[]) }
    try fm.moveItem(atPath:tmp,toPath:tmp+"-moved")
    try fm.createSymbolicLink(atPath:tmp,withDestinationPath:tmp+"-moved")
    mustSkip("Swapped top-level symlink") { try eraseLocal(safe,opts,busy,[root]) }
    check(regular(tmp+"-moved/old"),"Symlink target intact")
    try fm.removeItem(atPath:tmp)
    try fm.moveItem(atPath:tmp+"-moved",toPath:tmp)
    try fm.createSymbolicLink(atPath:tmp+"/link",withDestinationPath:sentinel)
    try age(tmp+"/link")
    try age(tmp)
    mustSkip("Symlink in a temporary tree") { _ = try tempCandidate() }
    try fm.removeItem(atPath:tmp+"/link")
    try age(tmp)
    let whole = try tempCandidate()
    try eraseLocal(whole,opts,busy,[root])
    check(!folder(tmp) && regular(sentinel),"Removed a stale temporary directory")
    let standalone = try localItem(.temp,sentinel,opts,busy,now)
    try eraseLocal(standalone,opts,busy,[root])
    check(!regular(sentinel),"Removed a stale regular temp file")
    check(!tempNameAllowed("com.apple.launchd.123") && !tempNameAllowed("ssh-abc"),"System temp exclusions")
    check(temporaryRoots().contains("/private/tmp") && temporaryRoots().count == 2,"Both macOS temporary roots detected")
}

func dockerFixtures() throws {
    let id = String(repeating:"c",count:64)
    var state = "exited", policy = "no", keep = "false"
    var finished = "2020-01-01T02:00:00.001Z"
    var writes = [String]()
    func json(_ object: Any) throws -> Data { try JSONSerialization.data(withJSONObject:object) }
    let engine = Docker(send:{ method,path in
        if method != "GET" { writes.append(method+" "+path) }
        if path.hasPrefix("/system/df") {
            let oldRow: [String:Any] = ["Type":"regular","ID":"abc","Size":4096,"LastUsedAt":"2020-01-01T01:00:00Z",
                "InUse":false,"Shared":false," Parents":["parent"]]
            func row(_ id:String,_ patch:[String:Any]) -> [String:Any] {
                var item = oldRow
                item["ID"] = id
                return item.merging(patch,uniquingKeysWith:{_,v in v})
            }
            return try json(["BuildCache":[oldRow,row("parent",[:]),row("busy",["InUse":true]),
                row("new",["LastUsedAt":"2099-01-01T00:00:00Z"]),row("shared",["Shared":true]),
                row("front",["Type":"frontend"])]])
        }
        if path.hasPrefix("/build/prune") { return try json(["SpaceReclaimed":2048]) }
        if path.hasPrefix("/containers/json?") {
            return try json([["Id":id,"State":"exited","SizeRw":100],["Id":"bad","State":"running"]])
        }
        if method == "DELETE" { return Data() }
        return try json(["Id":id,"Name":"/test","State":["Status":state,"Running":state=="running",
            "Restarting":false,"Paused":false,"FinishedAt":finished],"HostConfig":["RestartPolicy":["Name":policy]],
            "Config":["Image":"demo","Labels":["cleanup.keep":keep]]])
    })
    let items = try engine.containers(7,now)
    check(items.count == 1 && items[0].size == 100 && writes.isEmpty,"Read-only container preview")
    state = "running"
    mustSkip("Restarted container rechecked") { _ = try engine.remove(items[0],days:7) }
    state = "exited"
    let original = finished
    finished = "2022-05-06T00:00:00Z"
    mustSkip("New exit time invalidates selection") { _ = try engine.remove(items[0],days:7) }
    finished = ISO8601DateFormatter().string(from:Date())
    check(try engine.containers(7,now).isEmpty,"Recent exit skipped")
    finished = original
    policy = "always"
    check(try engine.containers(7,now).isEmpty,"Restart policy skipped")
    policy = "no"
    keep = "true"
    check(try engine.containers(7,now).isEmpty && writes.isEmpty,"Keep label respected")
    keep = "false"
    _ = try engine.remove(items[0],days:7)
    check(writes == ["DELETE /containers/" + id + "?force=false&v=false"],"By full ID, no force or volume removal")
    let cache = try engine.cache(7,now)!
    check(cache.size == 4096 && writes.count == 1,"Cache excludes parents, recent, shared, internal and active records")
    check(try engine.remove(cache,days:7) == 2048,"Use Docker's actual reclaimed total")
    check(writes.last?.removingPercentEncoding == "POST /build/prune?all=false&filters={\"until\":[\"168h\"]}",
          "Only age-filtered cache prune requested")
}
do {
    try fixtures()
    try systemFixtures()
    try developerFixtures()
    try managedFixtures()
    try ollamaFixtures()
    try dockerFixtures()
    try dockerStorageFixtures()
    print("\(checks) checks passed")
} catch { print("Error: \(error)"); exit(1) }
