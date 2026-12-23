import Foundation
import Darwin

let fm = FileManager.default
let home = fm.homeDirectoryForCurrentUser.path
let day: TimeInterval = 86400
let myID = getuid()
func shortPath(_ path: String) -> String {
    path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
}
func human(_ bytes: Int64) -> String {
    bytes == 0 ? "0 B" : ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
}
func freeBytes() -> Int64 {
    (try? fm.attributesOfFileSystem(forPath: home)[.systemFreeSize] as? NSNumber)?.int64Value ?? 0
}
struct Problem: LocalizedError, Equatable {
    let message: String
    init(_ text: String) { message = text }
    var errorDescription: String? { message }
}
let changed = Problem("Item changed or is no longer eligible. Scan again.")
let inaccessible = Problem("Access denied or item disappeared.")
enum Group: String, CaseIterable, Identifiable {
    case cache = "Build cache", modules = "Node modules", containers = "Containers", temp = "Temporary files"
    case system = "System Cleanup"
    case developer = "Developer storage"
    case images = "Docker images", volumes = "Docker volumes"
    var isDockerStorage: Bool { self == .images || self == .volumes }
    var id: String { rawValue }
}
struct Options {
    var nodeDays = 30
    var tempDays = 7
    var systemDays = 30
    var dockerDays = 7
    var roots = defaultRoots()
    static func defaultRoots() -> [String] {
        let common = ["work","Dev","Developer","Projects","Code","Sites","repos","src"]
        let other = ((try? fm.contentsOfDirectory(atPath: home)) ?? []).filter {
            !$0.hasPrefix(".") && !["Library", "Applications", "Documents", "Desktop", "Downloads",
            "Pictures", "Movies", "Music", "Public"].contains($0) && folder(home + "/" + $0) &&
            (regular(home + "/" + $0 + "/package.json") || folder(home + "/" + $0 + "/.git"))
        }
        return Array(Set((common + other).map { home + "/" + $0 }.filter(folder))).sorted()
    }
}
struct Item: Identifiable {
    let group: Group
    let key: String
    let title: String
    let detail: String
    let size: Int64
    let age: Int
    var file: Tree? = nil
    var system: SystemTarget? = nil
    var developer: DeveloperKind? = nil
    var profiles = [String]()
    var requiresAcknowledgement: Bool { !profiles.isEmpty || developer == .claude || developer == .ruby || developer == .ollama }
    var proof: String = ""
    var id: String { group.id + "|" + key }
}
struct Report {
    var items = [Item]()
    var notes = [String]()
    var usage = [Measurement]()
    var dockerTotals = [Group:Int]()
    var capacity = (try? fm.attributesOfFileSystem(forPath:home)[.systemSize] as? NSNumber)?.int64Value ?? 0
    var free = freeBytes()
    func group(_ kind: Group) -> [Item] { items.filter { $0.group == kind } }
}
extension Array where Element == Item {
    var bytes: Int64 { reduce(0) { $0 + $1.size } }
}
func run(_ executable: String, _ arguments: [String]) throws -> Data {
    let proc = Process(), pipe = Pipe()
    proc.executableURL = URL(fileURLWithPath: executable)
    proc.arguments = arguments
    proc.standardOutput = pipe
    proc.standardError = FileHandle.nullDevice
    proc.standardInput = FileHandle.nullDevice
    try proc.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    proc.waitUntilExit()
    guard proc.terminationStatus == 0 else { throw Problem("Could not run " + (executable as NSString).lastPathComponent + ".") }
    return data
}

func metadata(_ path: String) -> stat? {
    var st = stat()
    guard lstat(path, &st) == 0 else { return nil }
    return st
}
func regular(_ path: String) -> Bool { metadata(path).map { ($0.st_mode & S_IFMT) == S_IFREG } ?? false }
func folder(_ path: String) -> Bool { metadata(path).map { ($0.st_mode & S_IFMT) == S_IFDIR } ?? false }
func mtime(_ s: stat) -> TimeInterval {
    Double(s.st_mtimespec.tv_sec) + Double(s.st_mtimespec.tv_nsec) / 1e9
}

// Mark every parent of an open file or working directory. Never follow links in the cleanup walk.
struct Busy {
    var paths = Set<String>()
    mutating func mark(_ path: String) {
        var p = path
        if p.hasPrefix("/System/Volumes/Data/") { p = String(p.dropFirst("/System/Volumes/Data".count)) }
        if p.hasPrefix("/var/") || p.hasPrefix("/tmp/") { p = "/private" + p }
        while !p.isEmpty && p != "/" && paths.insert(p).inserted {
            guard let slash = p.lastIndex(of: "/") else { break }
            p = String(p[..<slash])
        }
    }
    static func read() throws -> Busy {
        let output = try run("/usr/sbin/lsof", ["-nP","-b","-w","-u",String(myID),"-F0n"])
        var result = Busy()
        for part in output.split(separator: 0) {
            let field = part.drop(while: { $0 == 10 })
            if field.starts(with: [110,47]) { result.mark(String(decoding: field.dropFirst(), as: UTF8.self)) }
        }
        guard !result.paths.isEmpty else { throw Problem("No open-file information available.") }
        return result
    }
}

// Walk from / using directory descriptors. Substituting a symlink anywhere in a path fails closed.
let directoryFlags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
func openFolder(_ path: String) throws -> Int32 {
    guard path.hasPrefix("/") else { throw inaccessible }
    var fd = open("/", directoryFlags)
    guard fd >= 0 else { throw inaccessible }
    for part in path.split(separator: "/") {
        guard part != "..", part != "." else { close(fd); throw inaccessible }
        let next = openat(fd, String(part), directoryFlags)
        close(fd)
        guard next >= 0 else { throw inaccessible }
        fd = next
    }
    return fd
}
func names(_ fd: Int32) throws -> [String] {
    let copy = dup(fd)
    guard copy >= 0 else { throw inaccessible }
    guard let dir = fdopendir(copy) else { close(copy); throw inaccessible }
    defer { closedir(dir) }
    var result = [String]()
    while true {
        errno = 0
        guard let entry = readdir(dir) else {
            if errno != 0 { throw inaccessible }
            break
        }
        let name = withUnsafePointer(to: &entry.pointee.d_name) {
            $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) { String(validatingUTF8: $0) }
        }
        guard let value = name else { throw inaccessible }
        if value != "." && value != ".." { result.append(value) }
    }
    return result.sorted()
}
struct Stamp: Hashable {
    let device: dev_t
    let inode: ino_t
    let mode: mode_t
    let modified, updated: Int64
    let blocks: Int64
    init(_ st: stat) {
        device = st.st_dev
        inode = st.st_ino
        mode = st.st_mode
        modified = Int64(st.st_mtimespec.tv_sec) * 1000000000 + Int64(st.st_mtimespec.tv_nsec)
        updated = Int64(st.st_ctimespec.tv_sec) * 1000000000 + Int64(st.st_ctimespec.tv_nsec)
        blocks = Int64(st.st_blocks)
    }
}
struct Tree: Equatable {
    let name: String
    let stamp: Stamp
    var children: [Tree] = []
    var bytes: Int64 = 0
    var latest: TimeInterval = 0
    static func read(_ parent: Int32, _ name: String, _ device: dev_t, _ cutoff: TimeInterval,
                     modules: Bool, system: SystemTarget? = nil, developer: DeveloperWalk? = nil, depth: Int = 0) throws -> Tree {
        var st = stat()
        guard depth < 160, fstatat(parent, name, &st, AT_SYMLINK_NOFOLLOW) == 0,
              st.st_dev == device, st.st_uid == myID, mtime(st) <= cutoff,
              name != ".git", name != ".hg", name != ".svn", name != ".devsweep-keep"
        else { throw changed }
        if let target = system, !target.permits(name,st) { throw changed }
        var result = Tree(name: name, stamp: Stamp(st), latest: mtime(st))
        developer?.include(name,result.stamp,depth)
        switch st.st_mode & S_IFMT {
        case S_IFDIR:
            let child = openat(parent, name, directoryFlags)
            guard child >= 0 else { throw inaccessible }
            defer { close(child) }
            var check = stat()
            guard fstat(child, &check) == 0, Stamp(check) == result.stamp else { throw changed }
            let entries = try names(child)
            if !modules && developer?.kind.containsPackages != true && (entries.contains("package.json") || entries.contains("node_modules")
                            || entries.contains("Cargo.toml") || entries.contains("Gemfile")
                            || entries.contains(where: { $0.hasSuffix(".lock") })) { throw changed }
            for entry in entries {
                let subtree = try read(child, entry, device, cutoff, modules: modules, system: system, developer: developer, depth: depth+1)
                if developer?.materialize != false { result.children.append(subtree) }
                result.bytes += subtree.bytes
                result.latest = max(result.latest, subtree.latest)
            }
        case S_IFREG:
            if developer != nil && st.st_nlink != 1 { throw changed }
            if st.st_nlink == 1 { result.bytes = Int64(st.st_blocks) * 512 }
        case S_IFLNK where (modules || system == .derived || developer?.kind.containsPackages == true) && depth > 0:
            break // Unlink the symlink itself only. This includes node_modules/.bin links.
        default: throw changed
        }
        return result
    }

    // Only remove entries in the validated snapshot. A new name can never be swept up.
    func erase(_ parent: Int32) throws {
        var st = stat()
        guard fstatat(parent, name, &st, AT_SYMLINK_NOFOLLOW) == 0, Stamp(st) == stamp else { throw changed }
        let dir = (st.st_mode & S_IFMT) == S_IFDIR
        if dir {
            let fd = openat(parent, name, directoryFlags)
            guard fd >= 0 else { throw inaccessible }
            defer { close(fd) }
            guard fstat(fd, &st) == 0, Stamp(st) == stamp else { throw changed }
            for child in children { try child.erase(fd) }
            guard fstatat(parent, name, &st, AT_SYMLINK_NOFOLLOW) == 0,
                  st.st_dev == stamp.device, st.st_ino == stamp.inode else { throw changed }
        }
        guard unlinkat(parent, name, dir ? AT_REMOVEDIR : 0) == 0 else { throw inaccessible }
    }
}

func nodeProject(_ path: String, cutoff: TimeInterval, busy: Busy) -> Bool {
    guard !busy.paths.contains(path), folder(path + "/node_modules"), regular(path + "/package.json"),
          metadata(path + "/.devsweep-keep") == nil else { return false }
    for marker in ["","/package.json","/node_modules","/package-lock.json","/yarn.lock","/pnpm-lock.yaml",
                   "/bun.lock","/bun.lockb","/.git/index","/src","/app","/lib"] {
        if let st = metadata(path + marker), mtime(st) > cutoff { return false }
    }
    return true
}
func temporaryRoots() -> [String] {
    var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
    var roots = ["/private/tmp"]
    if confstr(_CS_DARWIN_USER_TEMP_DIR, &buffer, buffer.count) > 0 {
        let raw = URL(fileURLWithPath: String(cString: buffer)).standardizedFileURL.path
        let p = raw.hasPrefix("/var/") ? "/private" + raw : raw
        if p.hasPrefix("/private/var/folders/"), p.hasSuffix("/T"), metadata(p)?.st_uid == myID { roots.append(p) }
    }
    return roots
}
func tempNameAllowed(_ name: String) -> Bool {
    let lower = name.lowercased()
    let protected = ["com.apple.", "com.docker.", "org.chromium.", "launchd", "ssh-", "gpg-", "tmux-", ".x11", "system.", "vscode-ipc-"]
    return !protected.contains(where: lower.hasPrefix) && ![".lock",".pid",".sock",".app",".keychain",".photoslibrary"].contains(where: lower.hasSuffix)
}
func localItem(_ group: Group, _ path: String, _ options: Options, _ busy: Busy, _ now: TimeInterval,
               locations: SystemLocations = .live) throws -> Item {
    let parent = (path as NSString).deletingLastPathComponent
    let name = (path as NSString).lastPathComponent
    guard !busy.paths.contains(path), let st = metadata(parent) else { throw changed }
    let fd = try openFolder(parent)
    defer { close(fd) }
    let system: SystemTarget?
    let days: Int
    switch group {
    case .modules:
        days = options.nodeDays
        system = nil
        guard name == "node_modules", !DeveloperLocations.live.reserved(path), nodeProject(parent, cutoff: now - day * Double(days), busy: busy) else { throw changed }
    case .temp:
        days = options.tempDays
        system = nil
        guard tempNameAllowed(name), SystemArea.assistant(name) == nil else { throw changed }
    case .system:
        guard let target = locations.target(path) else { throw changed }
        if target == .derived && parent != locations.derived && busy.paths.contains(parent) { throw changed }
        days = target.days(options)
        system = target
    default: throw changed
    }
    guard days > 0 else { throw changed }
    let tree = try Tree.read(fd, name, st.st_dev, now - day * Double(days), modules: group == .modules, system: system)
    guard tree.bytes > 0 else { throw changed }
    var title = group == .modules ? (parent as NSString).lastPathComponent : name
    if let target = system {
        switch target {
        case .derived where parent != locations.derived:
            let project = (parent as NSString).lastPathComponent
            title = String(project.dropLast(29)) + " · " + name
        case .cache, .temporary:
            if target.label != target.area.rawValue { title = target.label + " · " + name }
        default: break
        }
    }
    return Item(group: group, key: path, title: title, detail: shortPath(path), size: tree.bytes,
                age: Int((now-tree.latest)/day), file: tree, system: system)
}
func eraseLocal(_ item: Item, _ options: Options, _ busy: Busy, _ tempRoots: [String],
                locations: SystemLocations = .live) throws {
    let parent = (item.key as NSString).deletingLastPathComponent
    guard let saved = item.file else { throw changed }
    switch item.group {
    case .temp: guard tempRoots.contains(parent) else { throw changed }
    case .modules:
        guard options.roots.contains(where: { parent == $0 || parent.hasPrefix($0 + "/") }) else { throw changed }
    case .system: guard item.system != nil else { throw changed }
    default: throw changed
    }
    let fresh = try localItem(item.group, item.key, options, busy, Date().timeIntervalSince1970, locations:locations)
    guard saved == fresh.file, fresh.system == item.system else { throw changed }
    let fd = try openFolder(parent)
    defer { close(fd) }
    try saved.erase(fd)
}

let skipDirs: Set<String> = ["vendor","Pods","__pycache__","venv","target","coverage","build","dist","DerivedData",
                             "Library","Applications","Carthage","Caches","System","Trash","node_modules","bower_components"]
func findProjects(_ root: String, _ visit: (String) -> Void, _ skipped: inout Int) {
    guard let base = metadata(root), folder(root), root != "/" else { skipped += 1; return }
    func walk(_ path: String, _ depth: Int) {
        guard depth < 50, let st = metadata(path), st.st_dev == base.st_dev, (st.st_mode & S_IFMT) == S_IFDIR else { return }
        if metadata(path + "/.devsweep-keep") != nil { return }
        if folder(path + "/node_modules") { visit(path) }
        guard let d = opendir(path) else { skipped += 1; return }
        defer { closedir(d) }
        while let entry = readdir(d) {
            let type = Int32(entry.pointee.d_type)
            if type != DT_DIR && type != DT_UNKNOWN { continue }
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) { String(validatingUTF8: $0) }
            }
            guard let part = name, !part.hasPrefix("."), !skipDirs.contains(part),
                  ![".app",".bundle",".framework",".photoslibrary",".xcodeproj",".xcassets"].contains(where: part.hasSuffix)
            else { continue }
            walk(path + "/" + part, depth + 1)
        }
    }
    walk(root,0)
}
