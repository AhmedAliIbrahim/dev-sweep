import Foundation
import Darwin

// Measurements are separate from cleanup items. They can never enter a removal selection.
struct Measurement: Identifiable {
    let title: String
    let path: String
    let reason: String
    let bytes: Int64
    var id: String { path }
}

enum DeveloperKind: Equatable {
    case packageCache, android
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
    static let live = DeveloperLocations(userHome: home, environment: ProcessInfo.processInfo.environment)
    let userHome: String
    var environment: [String:String] = [:]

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
    var measurements: [(String,String,String)] {
        [
            ("Docker Desktop", "/Library/Containers/com.docker.docker/Data/vms/0/data/Docker.raw", "Virtual disk including Docker cache, images and volumes"),
            ("Claude virtual machines", "/Library/Application Support/Claude/vm_bundles", "Managed by Claude"),
            ("Ollama models", "/.ollama/models", "Installed models"),
            ("Gradle distributions", "/.gradle/wrapper/dists", "Build tool versions"),
            ("Ruby installations", "/.rbenv/versions", "Ruby versions and installed gems")
        ].map { ($0.0, userHome + $0.1, $0.2) }
    }

    // Avoid treating embedded package manifests or a custom project search root
    // inside these locations as an independent node_modules cleanup opportunity.
    func reserved(_ path: String) -> Bool {
        let roots = cachePaths.map { $0.1 } + measurements.map { $0.1 } + [images, userHome + "/.android"]
        return roots.contains { path == $0 || path.hasPrefix($0 + "/") }
    }

    private func directory(_ path: String) throws -> [String] {
        let fd = try openFolder(path)
        defer { close(fd) }
        return try names(fd)
    }

    // Read only bounded, user-owned regular metadata files. Never follow a link
    // supplied by an AVD registration or SDK package.
    private func contents(_ path: String) throws -> String {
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
    func referencedImages() throws -> Set<String> {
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
        var result = Set<String>()
        for profile in profiles {
            let fields = try settings(profile + "/config.ini")
            let references = fields.filter { $0.key.hasPrefix("image.sysdir.") }
            guard !references.isEmpty else { throw changed }
            for reference in references.values {
                let parts = reference.lowercased().split(separator:"/").map(String.init)
                guard parts.count >= 4, parts[parts.count-4] == "system-images",
                      !parts.contains(".."), !parts.contains("."), parts[parts.count-3].hasPrefix("android-")
                else { throw changed }
                result.insert(parts.suffix(3).joined(separator:"/"))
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

    private func checkParents(_ path: String) throws {
        guard path.hasPrefix(userHome + "/") else { throw changed }
        var parent = (path as NSString).deletingLastPathComponent
        while parent != userHome {
            guard parent.count > userHome.count, folder(parent), metadata(parent)?.st_uid == myID,
                  metadata(parent + "/.devsweep-keep") == nil else { throw changed }
            parent = (parent as NSString).deletingLastPathComponent
        }
    }

    func candidate(_ path: String, busy: Busy, now: TimeInterval, materialize: Bool = false) throws -> Item {
        guard folder(path), !busy.paths.contains(path) else { throw changed }
        try checkParents(path)
        let kind: DeveloperKind
        let title: String
        if let cache = cachePaths.first(where:{ $0.1 == path }) {
            kind = .packageCache
            title = cache.0
        } else {
            let key = try package(path)
            guard try !referencedImages().contains(key.lowercased()) else { throw changed }
            title = key.components(separatedBy:"/").joined(separator:" · ")
            kind = .android
        }
        let parent = (path as NSString).deletingLastPathComponent
        let fd = try openFolder(parent)
        defer { close(fd) }
        var st = stat()
        guard fstat(fd,&st) == 0 else { throw inaccessible }
        let walk = DeveloperWalk(kind,materialize:materialize)
        let tree = try Tree.read(fd,(path as NSString).lastPathComponent,st.st_dev,now,
                                 modules:false,developer:walk)
        guard tree.bytes > 0 else { throw changed }
        return Item(group:.developer,key:path,title:title,detail:shortPath(path),size:tree.bytes,
                    age:Int((now-tree.latest)/day),file:tree,developer:kind,proof:walk.digest)
    }

    func erase(_ item: Item, busy: () throws -> Busy) throws {
        guard item.group == .developer, item.developer != nil else { throw changed }
        let fresh = try candidate(item.key,busy:try busy(),now:Date().timeIntervalSince1970,materialize:true)
        guard let tree = fresh.file, fresh.developer == item.developer, fresh.proof == item.proof,
              fresh.size == item.size, !((try busy()).paths.contains(item.key)) else { throw changed }
        if item.developer == .android {
            let key = try package(item.key)
            guard try !referencedImages().contains(key.lowercased()) else { throw changed }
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
            if let busy = busy, !busy.paths.contains(path),
               let item = try? candidate(path,busy:busy,now:now) {
                report.items.append(item)
            } else {
                let reason = busy?.paths.contains(path) == true ? "In use" : "Protected or could not verify"
                readOnly(title,path,reason)
            }
        }
        progress("Checking Android virtual devices…")
        if folder(images) {
            let used = try? referencedImages()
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
                            if let used = used, !used.contains(key.lowercased()) { add(title,path) }
                            else { readOnly(title,path,used == nil ? "Unverified profiles" : "Used by an Android emulator") }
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
        for (title,path,reason) in measurements where metadata(path) != nil {
            update(report)
            progress("Measuring " + title + "…")
            readOnly(title,path,reason)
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
