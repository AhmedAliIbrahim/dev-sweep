import Foundation
import CryptoKit

func managedFixtures() throws {
    let root = fm.currentDirectoryPath + "/managed-" + UUID().uuidString
    try mkdir(root)
    defer { try? fm.removeItem(atPath:root) }
    var locations = DeveloperLocations(userHome:root)
    func write(_ path: String, _ text: String = "fixture") throws {
        try mkdir((path as NSString).deletingLastPathComponent)
        try Data(text.utf8).write(to:URL(fileURLWithPath:path))
    }
    func preview(_ path: String) throws -> Item {
        try locations.candidate(path,busy:Busy(),now:Date().timeIntervalSince1970,includeLinked:true)
    }
    let bundle = locations.bundle
    let disk = bundle + "/rootfs.img"
    let compressed = disk + ".zst"
    let session = bundle + "/sessiondata.img"
    try write(session)
    try write(bundle + "/vmlinuz")
    try write(bundle + "/initrd")
    for name in ["rootfs.img","rootfs.img.zst"] {
        try write(bundle + "/" + name)
        try write(bundle + "/." + name + ".origin",String(repeating:"a",count:40))
    }
    let image = try preview(disk)
    check(image.developer == .claude && image.requiresAcknowledgement,"Review individual Claude disks")
    mustSkip("Do not offer the whole Claude bundle") { _ = try preview(bundle) }
    mustSkip("Keep Claude's data disk out of cleanup") { _ = try preview(session) }
    mustSkip("Require explicit confirmation for VM changes") { try locations.erase(image,busy:{Busy()}) }
    var busy = Busy()
    busy.mark(session)
    mustSkip("Open sibling disk blocks Claude cleanup") { try locations.erase(image,busy:{busy},confirmedImpact:true) }
    locations.claudeRunning = { true }
    mustSkip("Claude started after the scan") { try locations.erase(image,busy:{Busy()},confirmedImpact:true) }
    check(locations.scan(busy:Busy(),progress:{_ in}).items.isEmpty,"A running Claude keeps its images read-only")
    locations.claudeRunning = { false }
    try locations.erase(image,busy:{Busy()},confirmedImpact:true)
    check(!regular(disk) && regular(session) && regular(compressed),"Only the selected Claude disk is removed")
    let selected = try preview(compressed)
    try fm.removeItem(atPath:compressed)
    try fm.createSymbolicLink(atPath:compressed,withDestinationPath:session)
    mustSkip("Reject a symlink replacing a disk") { try locations.erase(selected,busy:{Busy()},confirmedImpact:true) }
    check(regular(session),"Session data survives a symlink swap")

    let gradle = locations.gradle + "/gradle-8.1-bin"
    let base = gradle + "/4cret0dgl5o3b21weaoncl7ys"
    try write(base + "/gradle-8.1/bin/gradle")
    try write(base + "/gradle-8.1-bin.zip.ok")
    try write(base + "/gradle-8.1-bin.zip.lck")
    try write(gradle + "-copy/work")
    mustSkip("Reject unrelated wrapper folders") { _ = try preview(gradle + "-copy") }
    let distribution = try preview(gradle)
    try write(gradle + "/personal.txt")
    mustSkip("Unknown Gradle payload blocks removal") { try locations.erase(distribution,busy:{Busy()}) }
    try fm.removeItem(atPath:gradle + "/personal.txt")
    try locations.erase(try preview(gradle),busy:{Busy()})
    check(!folder(gradle) && regular(gradle + "-copy/work"),"Remove exactly one Gradle distribution")

    let ruby = locations.ruby + "/3.4.7"
    let global = root + "/.rbenv/version"
    try write(ruby + "/bin/ruby")
    try write(ruby + "/bin/gem")
    try write(ruby + "/lib/ruby/gems/data")
    try write(global,"4.0.1\n")
    let runtime = try preview(ruby)
    mustSkip("Require confirmation for Ruby and gems") { try locations.erase(runtime,busy:{Busy()}) }
    locations.environment["RBENV_VERSION"] = "3.4.7"
    mustSkip("Respect the rbenv shell override") { _ = try preview(ruby) }
    locations.environment["RBENV_VERSION"] = nil
    try write(global,"3.4.7\n")
    mustSkip("Recheck the current global Ruby") { try locations.erase(runtime,busy:{Busy()},confirmedImpact:true) }
    try write(global,"4.0.1\n")
    try locations.erase(runtime,busy:{Busy()},confirmedImpact:true)
    check(!folder(ruby) && regular(global),"Remove selected Ruby while keeping rbenv configuration")
}

func ollamaFixtures() throws {
    check(Ollama.isLocalListener(Data("p23\ncollama\nf4\nn127.0.0.1:11434\n".utf8)),
          "Recognize Ollama on the local loopback port")
    check(!Ollama.isLocalListener(Data("p23\ncssh\nf4\nn127.0.0.1:11434\n".utf8)),
          "Reject a forwarded port owned by another process")
    let root = fm.currentDirectoryPath + "/models-" + UUID().uuidString
    try mkdir(root)
    defer { try? fm.removeItem(atPath:root) }
    var locations = DeveloperLocations(userHome:root)
    let models = locations.models
    let blobs = models + "/blobs"
    try mkdir(blobs)
    let prefix = models + "/manifests/registry.ollama.ai/library/"
    var tags = [[String:String]](), running = [[String:String]](), deletes = [String]()
    let shared = String(repeating:"a",count:64)
    try file(blobs + "/sha256-" + shared)
    for (name,letter) in [("demo","1"),("second","2")] {
        let unique = String(repeating:letter,count:64)
        try file(blobs + "/sha256-" + unique)
        try mkdir(prefix + name)
        let manifest = Data("""
        {"schemaVersion":2,"config":{"digest":"sha256:\(unique)","size":8192},"layers":[{"digest":"sha256:\(shared)","size":8192}]}
        """.utf8)
        try manifest.write(to:URL(fileURLWithPath:prefix + name + "/latest"))
        let digest = SHA256.hash(data:manifest).map { String(format:"%02x",$0) }.joined()
        tags.append(["name":name + ":latest","digest":digest])
    }
    locations.ollama = Ollama { endpoint, tag in
        if let tag = tag {
            guard endpoint == "delete", tag == "demo:latest" else { throw changed }
            deletes.append(tag)
            tags.removeAll { $0["name"] == tag }
            try fm.removeItem(atPath:prefix + "demo/latest")
            return Data()
        }
        guard ["tags","ps"].contains(endpoint) else { throw changed }
        return try JSONSerialization.data(withJSONObject:["models":endpoint == "tags" ? tags : running])
    }
    let report = locations.scan(busy:Busy(),progress:{ _ in })
    guard let item = report.items.first(where:{ $0.title == "demo:latest" }) else { throw changed }
    let allocated = Int64(metadata(blobs + "/sha256-" + String(repeating:"1",count:64))!.st_blocks)*512
    check(report.items.count == 2 && report.items.bytes == allocated*2 && item.detail.contains("shared"),
          "Ollama lists exact tags and excludes shared layers from estimates")
    mustSkip("Confirm custom model loss before deletion") { try locations.erase(item,busy:{Busy()}) }
    running = [tags[0]]
    let limited = try locations.ollamaInventory(Busy())
    check(limited.items.map(\.title) == ["second:latest"] && limited.usage.count == 1,"Keep loaded models read-only")
    mustSkip("Newly loaded model blocked") { try locations.erase(item,busy:{Busy()},confirmedImpact:true) }
    running = []
    let original = tags[0]
    tags[0]["digest"] = tags[1]["digest"]
    mustSkip("Reject a retagged manifest") { try locations.erase(item,busy:{Busy()},confirmedImpact:true) }
    tags[0] = original
    tags[0]["name"] = "../demo:latest"
    mustSkip("Reject model path traversal") { _ = try locations.ollamaInventory(Busy()) }
    tags[0] = original
    try file(models + "/.devsweep-keep")
    mustSkip("Respect a pinned Ollama store") { try locations.erase(item,busy:{Busy()},confirmedImpact:true) }
    try fm.removeItem(atPath:models + "/.devsweep-keep")
    let api = locations.ollama
    locations.ollama = Ollama { _,_ in throw inaccessible }
    check(locations.scan(busy:Busy(),progress:{ _ in }).items.isEmpty,"Offline Ollama keeps the store read-only")
    locations.ollama = api
    check(deletes.isEmpty,"No writes during model scan or failed rechecks")
    try locations.erase(item,busy:{Busy()},confirmedImpact:true)
    check(deletes == ["demo:latest"] && regular(blobs + "/sha256-" + shared) && regular(prefix + "second/latest"),
          "Only the chosen tag is sent to Ollama, without touching any blob")
}
