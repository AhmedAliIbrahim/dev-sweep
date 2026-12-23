import Foundation

// Docker reports disk usage in one potentially expensive walk. Keep the cheap
// per-target checks separate so reviewing 80 volumes doesn't trigger 80 walks.
struct DockerStorage {
    var items = [Item]()
    var totals = [Group:Int]()
}

extension Docker {
    private struct Usage: Decodable {
        var Images: [ImageRow]?
        var Volumes: [VolumeRow]?
    }
    private struct ImageRow: Decodable {
        let Id, ParentId: String?
        let RepoTags, RepoDigests: [String]?
        let Containers, Created, Size, SharedSize: Int64?
        let Labels: [String:String]?
    }
    private struct VolumeRow: Decodable {
        struct UsageInfo: Decodable { let RefCount, Size: Int64? }
        let Name, CreatedAt, Driver, Scope, Mountpoint: String?
        let Options, Labels: [String:String]?
        let UsageData: UsageInfo?
    }
    private struct ContainerRow: Decodable {
        struct Mount: Decodable { let `Type`: String; let Name: String? }
        let ImageID: String
        let Mounts: [Mount]
    }
    private struct References {
        var images = Set<String>()
        var volumes = Set<String>()
    }
    private func references() throws -> References {
        let data = try send("GET","/containers/json?all=1")
        let containers = try JSONDecoder().decode([ContainerRow].self,from:data)
        var refs = References()
        for container in containers {
            guard validImageID(container.ImageID) else { throw changed }
            refs.images.insert(container.ImageID)
            for mount in container.Mounts where mount.Type == "volume" {
                guard let name = mount.Name, !name.isEmpty else { throw changed }
                refs.volumes.insert(name)
            }
        }
        return refs
    }

    private func validImageID(_ id: String) -> Bool {
        id.hasPrefix("sha256:") && id.count == 71 && id.dropFirst(7).allSatisfy { $0.isASCII && $0.isHexDigit }
    }
    private func protected(_ labels: [String:String]) -> Bool {
        ["true","1","yes"].contains(labels["cleanup.keep"]?.lowercased() ?? "") ||
        labels.keys.contains { $0.hasPrefix("io.kubernetes.") || $0.hasPrefix("name.minikube.") }
    }
    private func imageItem(_ row: ImageRow, now: TimeInterval) -> Item? {
        guard let id = row.Id, validImageID(id), row.Containers == 0,
              let size = row.Size, let shared = row.SharedSize, shared >= 0, size >= shared,
              let seconds = row.Created, seconds > 0, Double(seconds) <= now,
              !protected(row.Labels ?? [:]) else { return nil }
        let tags = (row.RepoTags ?? []).filter { $0 != "<none>:<none>" }
        let digests = (row.RepoDigests ?? []).filter { $0 != "<none>@<none>" }
        // Deleting an ID with several tags would require forcing the removal.
        guard tags.count <= 1, digests.count <= 1,
              !(tags + digests).contains(where:{ $0.contains("registry.k8s.io/") || $0.contains("k8s-minikube/") })
        else { return nil }
        let shortID = String(id.dropFirst(7).prefix(12))
        let title = tags.first ?? digests.first.map { String($0.prefix(while:{ $0 != "@" })) } ?? "Untagged image"
        let detail = "\(shortID) · \(human(size)) total · \(human(shared)) shared"
        let proof = [String(seconds),String(size),tags.first ?? "",digests.first ?? ""].joined(separator:"\n")
        return Item(group:.images,key:id,title:title,detail:detail,size:size-shared,
                    age:Int((now-Double(seconds))/day),proof:proof)
    }

    // Volume names can be reused. Compare all identity metadata available from
    // both /system/df and /volumes/{name}, including all Compose labels.
    private func volumeProof(_ row: VolumeRow) -> String? {
        guard let name = row.Name,
              name.range(of:#"\A[A-Za-z0-9][A-Za-z0-9_.-]*\z"#,options:.regularExpression) != nil,
              row.Driver == "local", row.Scope == "local", (row.Options ?? [:]).isEmpty,
              let mount = row.Mountpoint, !mount.isEmpty, let date = row.CreatedAt,
              !protected(row.Labels ?? [:]),
              let identity = try? JSONSerialization.data(withJSONObject:[date,mount,row.Labels ?? [:]],options:.sortedKeys)
        else { return nil }
        return String(decoding:identity,as:UTF8.self)
    }
    private func volumeItem(_ row: VolumeRow, now: TimeInterval) -> Item? {
        guard let name = row.Name, row.UsageData?.RefCount == 0, let size = row.UsageData?.Size, size >= 0,
              let created = timestamp(row.CreatedAt), created > 0, created <= now,
              let proof = volumeProof(row) else { return nil }
        let kind: String
        if let project = row.Labels?["com.docker.compose.project"], !project.isEmpty {
            kind = "Compose · " + project
        } else if row.Labels?["com.docker.volume.anonymous"] != nil {
            kind = "Anonymous volume"
        } else {
            kind = "Named volume"
        }
        let date = Date(timeIntervalSince1970:created).formatted(date:.abbreviated,time:.omitted)
        return Item(group:.volumes,key:name,title:name,detail:kind + " · Created " + date,
                    size:size,age:Int((now-created)/day),proof:proof)
    }

    func storage(now: TimeInterval = Date().timeIntervalSince1970) throws -> DockerStorage {
        let data = try send("GET","/system/df?type=image&type=volume")
        let usage = try JSONDecoder().decode(Usage.self,from:data)
        let refs = try references()
        let images = usage.Images ?? [], volumes = usage.Volumes ?? []
        var result = DockerStorage(totals:[.images:images.count,.volumes:volumes.count])
        let parents = Set(images.compactMap(\.ParentId))
        // Ambiguous duplicate names or IDs must not appear twice or be actionable.
        let byID = Dictionary(grouping:images,by:\.Id)
        let byName = Dictionary(grouping:volumes,by:\.Name)
        for rows in byID.values where rows.count == 1 {
            if let item = imageItem(rows[0],now:now), !refs.images.contains(item.key), !parents.contains(item.key) {
                result.items.append(item)
            }
        }
        for rows in byName.values where rows.count == 1 {
            if let item = volumeItem(rows[0],now:now), !refs.volumes.contains(item.key) {
                result.items.append(item)
            }
        }
        return result
    }

    // Only IDs from this fresh inventory reach the request path. Docker also
    // enforces reference conflicts at DELETE time. Never force or prune parents.
    func removeStorage(_ item: Item, inventory: DockerStorage, confirmedVolumes: Bool) throws {
        guard let fresh = inventory.items.first(where:{ $0.id == item.id }),
              fresh.proof == item.proof, fresh.title == item.title, fresh.size == item.size else { throw changed }
        switch fresh.group {
        case .images:
            guard validImageID(fresh.key) else { throw changed }
            let data = try send("GET","/system/df?type=image")
            let rows = try JSONDecoder().decode(Usage.self,from:data).Images ?? []
            let matches = rows.filter { $0.Id == fresh.key }
            guard matches.count == 1, !rows.contains(where:{ $0.ParentId == fresh.key }),
                  let image = imageItem(matches[0],now:Date().timeIntervalSince1970), image.proof == fresh.proof,
                  try !references().images.contains(fresh.key) else { throw changed }
            let response = try send("DELETE","/images/" + fresh.key + "?force=false&noprune=true")
            let events = try JSONDecoder().decode([[String:String]].self,from:response)
            guard events.contains(where:{ $0["Deleted"] == fresh.key }) else {
                throw Problem("Docker did not confirm image deletion. Rescan to check the remaining tags.")
            }
        case .volumes:
            guard confirmedVolumes,
                  fresh.key.range(of:#"\A[A-Za-z0-9][A-Za-z0-9_.-]*\z"#,options:.regularExpression) != nil,
                  try !references().volumes.contains(fresh.key) else { throw changed }
            let path = "/volumes/" + fresh.key
            let info = try JSONDecoder().decode(VolumeRow.self,from:send("GET",path))
            guard info.Name == fresh.key, volumeProof(info) == fresh.proof else { throw changed }
            _ = try send("DELETE",path + "?force=false")
        default: throw changed
        }
    }
}
