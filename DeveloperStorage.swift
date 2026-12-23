import Foundation
import Darwin
import AppKit

// Measurements are separate from cleanup items. They can never enter a removal selection.
struct Measurement: Identifiable {
    let title: String
    let path: String
    let reason: String
    let bytes: Int64
    var id: String { path }
}

enum DeveloperKind: String, CaseIterable {
    case ollama = "Ollama models"
    case android = "Android system images"
    case claude = "Claude Cowork VM"
    case gradle = "Gradle distributions"
    case ruby = "Ruby versions"
    case packageCache = "Package caches"

    var containsPackages: Bool { self == .packageCache || self == .gradle || self == .ruby }
}

// Package caches may contain millions of files. Only the digest and root metadata
// survive preview. Materialize the exact tree only for a confirmed removal.
final class DeveloperWalk {
    let kind: DeveloperKind
    let materialize: Bool
    private var hasher = Hasher()
    init(_ kind: DeveloperKind, materialize: Bool) {
        self.kind = kind
        self.materialize = materialize
    }
    func include(_ name: String, _ stamp: Stamp, _ depth: Int) {
        hasher.combine(depth)
        hasher.combine(name)
        hasher.combine(stamp)
    }
    var digest: String { String(hasher.finalize()) }
}

struct DeveloperLocations {
    static let live = DeveloperLocations(userHome: home, environment: ProcessInfo.processInfo.environment,
                                         ollama: Ollama(), claudeRunning: {
        !NSRunningApplication.runningApplications(withBundleIdentifier:"com.anthropic.claudefordesktop").isEmpty
    })
    let userHome: String
    var environment: [String:String] = [:]

    var ollama: Ollama?
    var claudeRunning: () -> Bool = { false }
    var models: String { userHome + "/.ollama/models" }
    var gradle: String { userHome + "/.gradle/wrapper/dists" }
    var ruby: String { userHome + "/.rbenv/versions" }
    var claude: String { userHome + "/Library/Application Support/Claude/vm_bundles" }
    var bundle: String { claude + "/claudevm.bundle" }
    var dockerDisk: String { userHome + "/Library/Containers/com.docker.docker/Data/vms/0/data/Docker.raw" }
    var sdk: String { userHome + "/Library/Android/sdk" }
    var images: String { sdk + "/system-images" }
    var cachePaths: [(String,String)] {
        [
            ("npm downloads",userHome + "/.npm/_cacache"),
            ("npx packages",userHome + "/.npm/_npx"),
            ("Yarn modern",userHome + "/.yarn/berry/cache"),
            ("Gradle caches",userHome + "/.gradle/caches"),
            ("Yarn Classic",userHome + "/Library/Caches/Yarn/v6")
        ]
    }
    // Avoid treating embedded package manifests or a custom project search root
    // inside these locations as an independent node_modules cleanup opportunity.
    func reserved(_ path: String) -> Bool {
        let roots = cachePaths.map { $0.1 } + [models, gradle, ruby, claude, dockerDisk, images, userHome + "/.android"]
        return roots.contains { path == $0 || path.hasPrefix($0 + "/") }
    }

    private func directory(_ path: String) throws -> [String] {
        let fd = try openFolder(path)
        defer { close(fd) }
        return try names(fd)
    }

    // Read only bounded, user-owned regular metadata files. Never follow a link
    // supplied by an AVD registration or SDK package.
    func contents(_ path: String) throws -> String {
        let parent = try openFolder((path as NSString).deletingLastPathComponent)
        defer { close(parent) }
        let fd = openat(parent,(path as NSString).lastPathComponent,O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { throw inaccessible }
        let file = FileHandle(fileDescriptor:fd, closeOnDealloc:true)
        defer { try? file.close() }
        var st = stat()
        guard fstat(fd,&st) == 0, st.st_uid == myID, (st.st_mode & S_IFMT) == S_IFREG,
              st.st_size > 0, st.st_size <= 1024*1024, let data = try file.read(upToCount:Int(st.st_size)+1),
              data.count == st.st_size, let text = String(data:data,encoding:.utf8) else { throw changed }
        return text
    }
    private func settings(_ path: String) throws -> [String:String] {
        var pairs = [String:String]()
        for line in try contents(path).components(separatedBy:.newlines) {
            let trimmed = line.trimmingCharacters(in:.whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") || trimmed.hasPrefix(";") { continue }
            let fields = trimmed.split(separator:"=",maxSplits:1,omittingEmptySubsequences:false)
            guard fields.count == 2 else { throw changed }
            let key = fields[0].trimmingCharacters(in:.whitespaces)
            guard pairs[key] == nil else { throw changed }
            pairs[key] = fields[1].trimmingCharacters(in:.whitespaces)
        }
        return pairs
    }

    private func avdHomes() throws -> Set<String> {
        var roots: Set<String> = [userHome + "/.android/avd"]
        for (key,suffix) in [("ANDROID_AVD_HOME",""),("ANDROID_USER_HOME","/avd"),
                             ("ANDROID_EMULATOR_HOME","/avd"),("ANDROID_SDK_HOME","/.android/avd")] {
            if let value = environment[key], !value.isEmpty {
                guard value.hasPrefix("/") else { throw changed }
                roots.insert((value as NSString).standardizingPath + suffix)
            }
        }
        return roots
    }

    // Return package IDs, independent of whether image.sysdir uses relative or
    // absolute paths. An unreadable or ambiguous profile blocks all image removals.
    func profilesByImage() throws -> [String:Set<String>] {
        var profiles = Set<String>()
        for root in try avdHomes() {
            if metadata(root) == nil {
                guard errno == ENOENT else { throw inaccessible }
                continue
            }
            for entry in try directory(root) {
                let path = root + "/" + entry
                if entry.lowercased().hasSuffix(".avd") {
                    profiles.insert(path)
                } else if entry.lowercased().hasSuffix(".ini") {
                    let ini = try settings(path)
                    if let target = ini["path"], target.hasPrefix("/") {
                        profiles.insert(target)
                    } else if let relative = ini["path.rel"], !relative.isEmpty, !relative.hasPrefix("/") {
                        profiles.insert((root as NSString).deletingLastPathComponent + "/" + relative)
                    } else { throw changed }
                }
            }
        }
        var result = [String:Set<String>]()
        for profile in profiles {
            let fields = try settings(profile + "/config.ini")
            let references = fields.filter { $0.key.hasPrefix("image.sysdir.") }
            guard !references.isEmpty else { throw changed }
            for reference in references.values {
                let parts = reference.lowercased().split(separator:"/").map(String.init)
                guard parts.count >= 4, parts[parts.count-4] == "system-images",
                      !parts.contains(".."), !parts.contains("."), parts[parts.count-3].hasPrefix("android-")
                else { throw changed }
                result[parts.suffix(3).joined(separator:"/"), default:[]].insert(profile)
            }
        }
        return result
    }

    // Only installed image packages in the default SDK are eligible. Verify both
    // independent metadata records against the exact API, tag and ABI directory.
    private func package(_ path: String) throws -> String {
        guard path.hasPrefix(images + "/"), folder(path), regular(path + "/system.img") else { throw changed }
        let key = String(path.dropFirst(images.count+1))
        guard key.range(of:#"^android-[0-9]+/[a-zA-Z0-9_-]+/[a-zA-Z0-9_-]+$"#,options:.regularExpression) != nil
        else { throw changed }
        let parts = key.split(separator:"/").map(String.init)
        let props = try settings(path + "/source.properties")
        guard props["AndroidVersion.ApiLevel"] == String(parts[0].dropFirst(8)),
              props["SystemImage.TagId"] == parts[1], props["SystemImage.Abi"] == parts[2] else { throw changed }
        let xml = try contents(path + "/package.xml")
        let packageID = "system-images;" + parts.joined(separator:";")
        guard xml.range(of:"<localPackage\\s+[^>]*\\bpath=\""+packageID+"\"",options:.regularExpression) != nil
        else { throw changed }
        return key
    }

    func checkParents(_ path: String) throws {
        guard path.hasPrefix(userHome + "/") else { throw changed }
        try checkDirectory((path as NSString).deletingLastPathComponent)
    }

    func checkDirectory(_ path: String) throws {
        guard path.hasPrefix(userHome + "/") else { throw changed }
        var parent = path
        while parent != userHome {
            guard parent.count > userHome.count, folder(parent), metadata(parent)?.st_uid == myID,
                  metadata(parent + "/.devsweep-keep") == nil, errno == ENOENT else { throw changed }
            parent = (parent as NSString).deletingLastPathComponent
        }
    }

    private func imageProfiles(_ path: String, busy: Busy) throws -> [String] {
        let key = try package(path)
        let profiles = try profilesByImage()[key.lowercased(),default:[]].sorted()
        guard !profiles.contains(where:busy.paths.contains) else {
            throw Problem("An emulator profile is busy. Stop the device and rescan.")
        }
        return profiles
    }

    private func gradleTitle(_ name: String) throws -> String {
        guard name.range(of:#"\Agradle-[0-9]+(?:\.[0-9]+){1,3}-(?:bin|all)\z"#,options:.regularExpression) != nil
        else { throw changed }
        let base = gradle + "/" + name
        let version = String(name.dropLast(4))
        let hashes = try directory(base)
        guard !hashes.isEmpty else { throw changed }
        for hash in hashes {
            let path = base + "/" + hash
            guard hash.range(of:#"\A[a-z0-9]{20,32}\z"#,options:.regularExpression) != nil,
                  folder(path), folder(path + "/" + version), regular(path + "/" + version + "/bin/gradle"),
                  regular(path + "/" + name + ".zip.ok"),
                  Set(try directory(path)).isSubset(of:[version,name + ".zip.ok",name + ".zip.lck",name + ".zip"])
            else { throw changed }
        }
        return "Gradle " + version.dropFirst(7) + " · " + (name.hasSuffix("-all") ? "Full" : "Binary")
    }

    private func checkRuby(_ version: String) throws {
        let root = userHome + "/.rbenv"
        let path = ruby + "/" + version
        guard version.range(of:#"\A[0-9]+\.[0-9]+\.[0-9]+(?:-(?:preview|rc)[0-9]+)?\z"#,options:.regularExpression) != nil,
              (environment["RBENV_ROOT"] ?? root) == root, regular(path + "/bin/ruby"),
              regular(path + "/bin/gem"), folder(path + "/lib/ruby"),
              Set(try directory(path)).isSubset(of:["bin","lib","include","share"]) else { throw changed }
        let global = root + "/version"
        var protected = [environment["RBENV_VERSION"] ?? ""]
        if metadata(global) != nil { protected.append(try contents(global)) }
        else if errno != ENOENT { throw inaccessible }
        guard !protected.contains(where:{ $0.split(whereSeparator:{ $0.isWhitespace || $0 == ":" }).contains(Substring(version)) })
        else { throw Problem("Active rbenv version") }
    }

    private func checkClaude(_ name: String, busy: Busy) throws {
        guard ["rootfs.img","rootfs.img.zst"].contains(name), regular(bundle + "/" + name),
              regular(bundle + "/initrd"), regular(bundle + "/vmlinuz"), regular(bundle + "/sessiondata.img"),
              try contents(bundle + "/." + name + ".origin").range(of:#"\A[0-9a-f]{40}\z"#,options:.regularExpression) != nil
        else { throw changed }
        guard !claudeRunning(), !busy.paths.contains(claude) else {
            throw Problem("Finish Cowork tasks, quit Claude and rescan.")
        }
    }

    func candidate(_ path: String, busy: Busy, now: TimeInterval, materialize: Bool = false,
                   includeLinked: Bool = false) throws -> Item {
        guard !busy.paths.contains(path) else { throw changed }
        try checkParents(path)
        let kind: DeveloperKind
        let title: String
        var detail = shortPath(path)
        var profiles = [String]()
        let parent = (path as NSString).deletingLastPathComponent
        let name = (path as NSString).lastPathComponent
        guard path == parent + "/" + name else { throw changed }
        if parent == bundle {
            try checkClaude(name,busy:busy)
            title = name == "rootfs.img" ? "Cowork system disk" : "Compressed system image"
            detail = name + " · May be rebuilt or downloaded"
            kind = .claude
        } else if !folder(path) {
            throw changed
        } else if let cache = cachePaths.first(where:{ $0.1 == path }) {
            kind = .packageCache
            title = cache.0
        } else if parent == gradle {
            kind = .gradle
            title = try gradleTitle(name)
        } else if parent == ruby {
            try checkRuby(name)
            kind = .ruby
            title = "Ruby " + name
            detail = "rbenv · Includes installed gems"
        } else {
            profiles = try imageProfiles(path,busy:busy)
            guard profiles.isEmpty || includeLinked else { throw changed }
            let parts = path.dropFirst(images.count+1).components(separatedBy:"/")
            title = "Android API " + parts[0].dropFirst(8) + " · " + parts[1] + " · " + parts[2]
            if !profiles.isEmpty {
                detail = "Required by " + profiles.map { (($0 as NSString).lastPathComponent as NSString).deletingPathExtension }
                    .joined(separator:", ")
            }
            kind = .android
        }
        let fd = try openFolder(parent)
        defer { close(fd) }
        var st = stat()
        guard fstat(fd,&st) == 0 else { throw inaccessible }
        let walk = DeveloperWalk(kind,materialize:materialize)
        let tree = try Tree.read(fd,(path as NSString).lastPathComponent,st.st_dev,now,
                                 modules:false,developer:walk)
        guard tree.bytes > 0 else { throw changed }
        return Item(group:.developer,key:path,title:title,detail:detail,size:tree.bytes,
                    age:Int((now-tree.latest)/day),file:tree,developer:kind,profiles:profiles,proof:walk.digest)
    }

    func erase(_ item: Item, busy: () throws -> Busy, confirmedImpact: Bool = false) throws {
        guard item.group == .developer, item.developer != nil, confirmedImpact || !item.requiresAcknowledgement
        else { throw changed }
        if item.developer == .ollama { return try eraseModel(item,busy:try busy()) }
        let fresh = try candidate(item.key,busy:try busy(),now:Date().timeIntervalSince1970,materialize:true,
                                  includeLinked:!item.profiles.isEmpty)
        let current = try busy()
        guard let tree = fresh.file, fresh.developer == item.developer, fresh.proof == item.proof,
              fresh.profiles == item.profiles, fresh.size == item.size, !current.paths.contains(item.key) else { throw changed }
        let name = (item.key as NSString).lastPathComponent
        switch item.developer {
        case .android: guard try imageProfiles(item.key,busy:current) == item.profiles else { throw changed }
        case .claude: try checkClaude(name,busy:current)
        case .ruby: try checkRuby(name)
        default: break
        }
        try checkParents(item.key)
        let fd = try openFolder((item.key as NSString).deletingLastPathComponent)
        defer { close(fd) }
        try tree.erase(fd)
    }

    private func measure(_ path: String) throws -> Int64 {
        let st = metadata(path)
        if let st = st, st.st_mode & S_IFMT == S_IFREG { return Int64(st.st_blocks)*512 }
        guard folder(path) else { throw inaccessible }
        let fd = try openFolder(path)
        close(fd)
        let data = try run("/usr/bin/du",["-skx",path])
        guard let first = String(decoding:data,as:UTF8.self).split(whereSeparator:{$0.isWhitespace}).first,
              let kb = Int64(first), kb >= 0 else { throw inaccessible }
        return kb*1024
    }

    func scan(busy: Busy?, progress: Progress, update: (Report) -> Void = { _ in }) -> Report {
        var report = Report()
        let now = Date().timeIntervalSince1970
        func readOnly(_ title: String, _ path: String, _ reason: String) {
            do {
                let bytes = try measure(path)
                report.usage.append(Measurement(title:title,path:path,reason:reason,bytes:bytes))
            } catch { report.notes.append("Could not measure " + shortPath(path)) }
        }
        func add(_ title: String, _ path: String) {
            guard let busy = busy, !busy.paths.contains(path) else {
                readOnly(title,path,busy == nil ? "Open files could not be checked" : "In use · close the app and rescan")
                return
            }
            do {
                report.items.append(try candidate(path,busy:busy,now:now,includeLinked:true))
            } catch {
                let problem = error as? Problem
                let reason = problem == nil || problem == changed ? "Protected or could not verify" : error.localizedDescription
                readOnly(title,path,reason)
            }
        }
        if folder(models) {
            progress("Checking installed Ollama models…")
            if let busy = busy, let result = try? ollamaInventory(busy) {
                report.items += result.items
                report.usage += result.usage
            } else {
                readOnly("Ollama models",models,"Start Ollama and rescan. Only verified models in the default local store can be removed.")
            }
            update(report)
        }
        progress("Checking Android virtual devices…")
        if folder(images) {
            let used = try? profilesByImage()
            if used == nil { report.notes.append("An Android profile could not be verified. Image cleanup is disabled.") }
            do {
                for api in try directory(images) where api.hasPrefix("android-") {
                    for tag in try directory(images + "/" + api) where !tag.hasPrefix(".") {
                        let parent = images + "/" + api + "/" + tag
                        for abi in try directory(parent) where !abi.hasPrefix(".") {
                            let key = api + "/" + tag + "/" + abi
                            let path = images + "/" + key
                            guard folder(path) else { continue }
                            let title = [api,tag,abi].joined(separator:" · ")
                            if used != nil { add(title,path) }
                            else { readOnly(title,path,"Unverified profiles") }
                        }
                    }
                }
            } catch { report.notes.append("Some Android SDK folders were inaccessible.") }
        }
        var swap = xsw_usage()
        var length = MemoryLayout<xsw_usage>.size
        if userHome == home && sysctlbyname("vm.swapusage",&swap,&length,nil,0) == 0 {
            report.usage.append(Measurement(title:"macOS swap",path:"/System/Volumes/VM",
                reason:"Current swap usage managed by macOS",bytes:Int64(swap.xsu_used)))
        }
        if regular(dockerDisk) {
            readOnly("Docker Desktop",dockerDisk,"Includes images, volumes, containers and build cache. Review individual items below.")
        }
        if folder(claude) {
            progress("Checking Claude Cowork images…")
            let disks = ["rootfs.img","rootfs.img.zst"].filter { regular(bundle + "/" + $0) }
            if disks.isEmpty || claudeRunning() || busy?.paths.contains(claude) == true {
                readOnly("Claude virtual machines",claude,disks.isEmpty ? "Unrecognized VM layout" : "Quit Claude after finishing Cowork tasks, then rescan.")
            } else {
                for name in disks { add("Claude · " + name,bundle + "/" + name) }
                if regular(bundle + "/sessiondata.img") {
                    readOnly("Claude session data",bundle + "/sessiondata.img","Kept separate from the Cowork system images")
                }
            }
        }
        for (root,label) in [(gradle,"Gradle"),(ruby,"Ruby")] where folder(root) {
            update(report)
            progress("Checking " + label + " versions…")
            do {
                for name in try directory(root) where !name.hasPrefix(".") && folder(root + "/" + name) {
                    add(label + " · " + name,root + "/" + name)
                }
            } catch { report.notes.append("Could not list " + shortPath(root)) }
        }
        for (title,path) in cachePaths where folder(path) {
            update(report)
            progress("Checking " + title + "…")
            add(title,path)
        }
        report.items.sort { $0.size > $1.size }
        report.usage.sort { $0.bytes > $1.bytes }
        report.free = freeBytes()
        return report
    }
}
