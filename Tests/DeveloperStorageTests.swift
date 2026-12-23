import Foundation
import Darwin

func developerFixtures() throws {
    let root = fm.currentDirectoryPath + "/developer-fixture-" + UUID().uuidString
    try mkdir(root)
    defer { try? fm.removeItem(atPath:root) }
    var locations = DeveloperLocations(userHome:root)
    let busy = Busy()
    func write(_ text: String, _ path: String) throws {
        try mkdir((path as NSString).deletingLastPathComponent)
        try Data(text.utf8).write(to:URL(fileURLWithPath:path))
    }
    func image(_ api: String, _ tag: String, _ abi: String) throws -> String {
        let base = locations.images + "/android-" + api + "/" + tag + "/" + abi
        let identifier = "system-images;android-" + api + ";" + tag + ";" + abi
        try write("<repository><localPackage path=\"" + identifier + "\"/></repository>",base + "/package.xml")
        try write("AndroidVersion.ApiLevel=" + api + "\nSystemImage.TagId=" + tag + "\nSystemImage.Abi=" + abi,
                  base + "/source.properties")
        try file(base + "/system.img")
        return base
    }
    func inspect(_ path: String, open: Busy = Busy()) throws -> Item {
        try locations.candidate(path,busy:open,now:Date().timeIntervalSince1970)
    }
    let primary = try image("25","default","arm64-v8a")
    let second = try image("25","google_apis","x86")
    let spare = try image("26","default","x86_64")
    let unknown = try image("30","default","x86_64")
    try write("<localPackage path=\"incorrect\"/>",unknown + "/package.xml")
    let profile = root + "/.android/avd/first.avd"
    let first = "image.sysdir.1 = system-images/android-25/default/arm64-v8a/\n"
    try write(first,profile + "/config.ini")
    try write("path=" + profile,root + "/.android/avd/first.ini")
    try file(profile + "/userdata-qemu.img")
    mustSkip("Standard image cleanup rejects the configured ARM64 image") { _ = try inspect(primary) }
    mustSkip("Unrecognized package metadata is protected") { _ = try inspect(unknown) }
    let initial = try inspect(second)
    check(initial.developer == .android && initial.size > 0,"Different ABI of same Android API is independent")
    let custom = root + "/External Emulator"
    locations.environment["ANDROID_AVD_HOME"] = root + "/Other"
    try write("path=" + custom,root + "/Other/second.ini")
    try write("image.sysdir.1=" + second + "/",custom + "/config.ini")
    mustSkip("Check alternate AVD roots and absolute image paths") { _ = try inspect(second) }
    mustSkip("Invalidate image review if a profile starts referencing it") { try locations.erase(initial,busy:{busy}) }
    try write("missing=fields",custom + "/config.ini")
    mustSkip("A malformed AVD blocks every image removal") { _ = try inspect(spare) }
    let blocked = locations.scan(busy:busy,progress:{_ in})
    check(blocked.items.isEmpty && !blocked.notes.isEmpty,"Unverified profiles reported without candidates")
    try write("image.sysdir.1=" + second,custom + "/config.ini")
    try write(first + "image.sysdir.2 = " + spare + "/",profile + "/config.ini")
    mustSkip("Protect additional image.sysdir references") { _ = try inspect(spare) }
    try write(first,profile + "/config.ini")
    var open = Busy()
    open.mark(spare + "/system.img")
    mustSkip("Skip open emulator images") { _ = try inspect(spare,open:open) }
    let spareItem = try inspect(spare)
    try locations.erase(spareItem,busy:{busy})
    check(!folder(spare) && regular(primary + "/system.img") && regular(second + "/system.img")
          && regular(profile + "/userdata-qemu.img"),"Remove only the chosen unused SDK image")

    for (_,path) in locations.cachePaths {
        try mkdir(path + "/node_modules/dependency")
        try file(path + "/node_modules/dependency/package.json")
    }
    let yarn = root + "/Library/Caches/Yarn/v6"
    let npm = root + "/.npm/_cacache"
    let gradle = root + "/.gradle/caches"
    let excluded = root + "/.npm/_npx"
    try file(excluded + "/.devsweep-keep")
    try write("private",root + "/.npmrc")
    try write("private",root + "/.gradle/gradle.properties")
    try write("distribution",root + "/.gradle/wrapper/dists/version/tool")
    try write("protected",root + "/.ollama/models/demo")
    try write("protected",root + "/.rbenv/versions/test/bin/ruby")
    try write("protected",root + "/Library/Application Support/Claude/vm_bundles/vm.raw")
    try write("protected",root + "/Library/Containers/com.docker.docker/Data/vms/0/data/Docker.raw")
    try fm.createSymbolicLink(atPath:yarn + "/external",withDestinationPath:profile)
    open.mark(gradle + "/busy")
    let report = locations.scan(busy:open,progress:{_ in})
    let offered = Set(report.items.map(\.key))
    check(offered == [yarn,npm,root + "/.yarn/berry/cache",primary,second], "Exclude busy Gradle and pinned npx while reviewing linked images")
    let linked = report.items.filter { $0.developer == .android }
    check(linked.count == 2 && linked.allSatisfy { $0.requiresAcknowledgement && !$0.profiles.isEmpty },
          "Each linked image names its profiles and requires additional confirmation")
    check(report.usage.count == 8 && offered.isDisjoint(with:report.usage.map(\.path)), "Protected storage sizes excluded from cleanup totals")
    check(locations.scan(busy:nil,progress:{_ in}).items.isEmpty,"Missing open-file check disables developer removal")
    check(locations.reserved(yarn + "/package/node_modules") && !locations.reserved(yarn + "-elsewhere"), "Exclude overlapping Node project scans")
    let system = SystemLocations(userHome:root,varTemp:root + "/var/tmp",temp:[])
    check(system.target(root + "/Library/Caches/Yarn") == nil,"Yarn does not appear twice")
    mustSkip("Cache path outside allowlist") { _ = try inspect(root + "/.gradle/wrapper/dists") }
    let before = try inspect(npm)
    check(before.file?.children.isEmpty == true, "Preview memory stays bounded for package trees")
    try file(npm + "/node_modules/dependency/package.json")
    mustSkip("Recheck deep file metadata even when root date is unchanged") { try locations.erase(before,busy:{busy}) }
    let idle = try inspect(gradle)
    var count = 0
    mustSkip("Recheck for active builds after walking the tree") {
        try locations.erase(idle,busy:{ count += 1; return count == 1 ? busy : open })
    }
    try locations.erase(idle,busy:{busy})
    try locations.erase(try inspect(yarn),busy:{busy})
    check(!folder(gradle) && !folder(yarn) && regular(root + "/.gradle/gradle.properties")
          && regular(root + "/.gradle/wrapper/dists/version/tool") && regular(root + "/.npmrc")
          && regular(profile + "/config.ini") && folder(excluded),"Cache cleanup preserves settings, distributions and symlink targets")
    let configured = linked.first { $0.key == primary }!
    mustSkip("A linked image needs additional acknowledgement") { try locations.erase(configured,busy:{busy}) }
    open.mark(profile + "/userdata-qemu.img")
    mustSkip("Running device blocks linked image removal") { try locations.erase(configured,busy:{open},confirmedImpact:true) }
    try write(first,custom + "/config.ini")
    mustSkip("A second profile added since review blocks the removal") {
        try locations.erase(configured,busy:{busy},confirmedImpact:true)
    }
    try write("image.sysdir.1=" + second,custom + "/config.ini")
    try locations.erase(configured,busy:{busy},confirmedImpact:true)
    check(!folder(primary) && regular(second + "/system.img") && regular(profile + "/config.ini")
          && regular(profile + "/userdata-qemu.img"),"Acknowledged removal preserves the AVD and other images")
    try fm.moveItem(atPath:npm,toPath:root + "/redirected-cache")
    try fm.createSymbolicLink(atPath:npm,withDestinationPath:root + "/redirected-cache")
    mustSkip("Never traverse a redirected cache root") { _ = try inspect(npm) }
}
