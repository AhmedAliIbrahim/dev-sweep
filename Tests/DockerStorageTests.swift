import Foundation

func dockerStorageFixtures() throws {
    typealias Row = [String:Any]
    let id = "sha256:" + String(repeating:"a",count:64)
    let other = "sha256:" + String(repeating:"e",count:64)
    let image: Row = ["Id":id,"Created":1600000000,"RepoTags":["demo:latest"],"RepoDigests":NSNull(),
                      "Size":9000,"SharedSize":7000,"Containers":0,"Labels":NSNull()]
    let volume: Row = ["Name":"shop_db","Driver":"local","Scope":"local","CreatedAt":"2020-01-01T01:00:00Z",
                       "Labels":["com.docker.compose.project":"shop"],"Options":NSNull(),"Mountpoint":"/docker/shop_db",
                       "UsageData":["RefCount":0,"Size":5000]]
    let anonymous = String(repeating:"e",count:64)
    func replacing(_ row: Row, _ changes: Row) -> Row {
        row.merging(changes,uniquingKeysWith:{ _,new in new })
    }
    let empty = replacing(volume,["Name":anonymous,"Labels":["com.docker.volume.anonymous":""],"UsageData":["Size":0,"RefCount":0]])
    let container: Row = ["ImageID":id,"State":"exited","Mounts":[["Type":"volume","Name":"shop_db"]]]
    var images = [image], volumes = [volume,empty], containers = [Row]()
    var inspected = volume
    var changes = [String]()
    var snapshots = 0
    var retag = false, untagOnly = false, failRefs = false
    let api = Docker { method,path in
        func json(_ value: Any) throws -> Data { try JSONSerialization.data(withJSONObject:value) }
        if method == "GET" {
            switch path {
            case "/system/df?type=image&type=volume":
                snapshots += 1
                return try json(["Images":images,"Volumes":volumes])
            case "/containers/json?all=1":
                if failRefs { throw inaccessible }
                return try json(containers)
            case "/system/df?type=image":
                return try json(["Images":retag ? [replacing(image,["RepoTags":["other"]])] : images])
            case "/volumes/shop_db": return try json(inspected)
            default: throw changed
            }
        }
        changes.append(method + " " + path)
        if path.hasPrefix("/images/") {
            return try json(untagOnly ? [["Untagged":"demo:latest"]] : [["Deleted":id]])
        }
        return Data()
    }
    let initial = try api.storage()
    guard let im = initial.items.first(where:{$0.group == .images}),
          let vol = initial.items.first(where:{$0.key == "shop_db"}) else { throw changed }
    check(im.size == 2000 && im.title == "demo:latest" && im.detail.contains("shared"),"Estimate only unshared image layers")
    check(vol.detail.contains("shop") && vol.size == 5000 && initial.items.bytes == 7000,"Add unreferenced volume bytes only once")
    check(initial.items.contains(where:{$0.key == anonymous && $0.size == 0 && $0.detail.contains("Anonymous")}),
          "Identify empty anonymous volumes")
    check(initial.totals == [.images:1,.volumes:2] && changes.isEmpty,"Disk inventory is read-only")
    images = [replacing(image,["RepoTags":NSNull()])]
    check(try api.storage().items.contains(where:{$0.title == "Untagged image"}),"Dangling images keep the full ID")
    for patch: Row in [["Containers":1],["Containers":-1],["Containers":NSNull()],["SharedSize":-1],
                       ["SharedSize":10000],["Size":NSNull()],["Id":"../escape"],["RepoTags":["a","b"]],
                       ["Labels":["cleanup.keep":"true"]],["Labels":["io.kubernetes.pod.name":"pod"]]] {
        images = [replacing(image,patch)]
        check(try !api.storage().items.contains(where:{$0.group == .images}),"Block unsafe image metadata \(patch.keys.first!)")
    }
    images = [image,replacing(image,["Id":other,"ParentId":id])]
    check(try !api.storage().items.contains(where:{$0.key == id}),"Protect parent image IDs")
    images = [image,image]
    volumes = [volume,volume]
    check(try api.storage().items.isEmpty,"Duplicate image and volume identities fail closed")
    images = [image]
    for patch: Row in [["Driver":"plugin"],["Scope":"global"],["Options":["type":"nfs"]],["CreatedAt":"invalid"],
                       ["Name":"../escape"],["Name":"vol?force=true"],["UsageData":["Size":1,"RefCount":1]],
                       ["UsageData":["Size":1,"RefCount":-1]],["UsageData":["Size":-1,"RefCount":0]],
                       ["UsageData":NSNull()],["Labels":["cleanup.keep":"YES"]]] {
        volumes = [replacing(volume,patch)]
        check(try !api.storage().items.contains(where:{$0.group == .volumes}),"Block unsafe volume metadata \(patch.keys.first!)")
    }
    volumes = [volume]
    containers = [container]
    check(try api.storage().items.isEmpty,"Stopped containers protect both images and mounted volumes")
    mustSkip("A new container blocks an image after preview") { try api.removeStorage(im,inventory:initial,confirmedVolumes:true) }
    mustSkip("A new mount blocks a volume after preview") { try api.removeStorage(vol,inventory:initial,confirmedVolumes:true) }
    containers = []
    failRefs = true
    mustSkip("Do not proceed without container reference information") { _ = try api.storage() }
    failRefs = false
    retag = true
    mustSkip("Recheck the image tag immediately before deletion") { try api.removeStorage(im,inventory:initial,confirmedVolumes:true) }
    retag = false
    mustSkip("A volume requires explicit data loss acknowledgement") { try api.removeStorage(vol,inventory:initial,confirmedVolumes:false) }
    for patch: Row in [["CreatedAt":"2021-01-01T01:00:00Z"],["Driver":"plugin"],["Labels":["cleanup.keep":"true"]],["Name":"other"]] {
        inspected = replacing(volume,patch)
        mustSkip("Skip a replaced or protected volume") { try api.removeStorage(vol,inventory:initial,confirmedVolumes:true) }
    }
    inspected = volume
    volumes = [replacing(volume,["UsageData":["Size":5001,"RefCount":0]])]
    let stale = clean([vol],options:Options(),confirmedVolumes:true,engine:api,progress:{_ in})
    check(stale.count == 0 && stale.issues.count == 1 && changes.isEmpty,"Changed size invalidates review before any writes")
    volumes = [volume,empty]
    snapshots = 0
    let result = clean([vol,im],options:Options(),confirmedVolumes:true,engine:api,progress:{_ in})
    check(snapshots == 1 && result.count == 2 && result.docker == 7000 && result.issues.isEmpty,
          "Recheck one snapshot for a selection and report estimated savings")
    check(changes == ["DELETE /volumes/shop_db?force=false","DELETE /images/" + id + "?force=false&noprune=true"],
          "Delete only the reviewed name and ID without force, blanket prune or parent deletion")
    untagOnly = true
    mustSkip("Do not claim image savings when Docker only untags it") { try api.removeStorage(im,inventory:initial,confirmedVolumes:false) }
}
