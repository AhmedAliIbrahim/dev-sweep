import Foundation
import Darwin

// Talk only to the user's Docker Desktop socket. Never use the active CLI context,
// environment-selected remote hosts, proxies or curl startup configuration.
typealias Transfer = (String, String) throws -> Data
func desktop(_ method: String, _ path: String) throws -> Data {
    let socket = home + "/.docker/run/docker.sock"
    guard let st = metadata(socket), st.st_uid == myID, st.st_mode & S_IFMT == S_IFSOCK else {
        throw Problem("Start Docker Desktop to scan Docker storage.")
    }
    let output: Data
    do {
        output = try run("/usr/bin/curl", ["-q","--silent","--noproxy","*","--connect-timeout","3",
                     "--max-time",method == "GET" ? (path.contains("type=volume") ? "120" : "45") : "600","--unix-socket",socket,
                     "--request",method,"--write-out","%{http_code}","http://localhost/v1.47" + path])
    } catch {
        throw Problem(method == "GET" ? "Cannot reach Docker Desktop. Check that it is running." :
                      "Docker did not confirm the operation. Rescan to check its result.")
    }
    guard let code = Int(String(decoding: output.suffix(3), as: UTF8.self)), (200..<300).contains(code) else {
        throw Problem("Docker rejected the request. Scan again to check its status.")
    }
    return output.dropLast(3)
}

struct Docker {
    var send: Transfer = desktop
    typealias Dict = [String: Any]
    private let fractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private let basic = ISO8601DateFormatter()
    func timestamp(_ value: Any?) -> TimeInterval? {
        guard let s = value as? String else { return nil }
        return (fractional.date(from: s) ?? basic.date(from: s))?.timeIntervalSince1970
    }
    private func read(_ path: String) throws -> Dict {
        guard let data = try JSONSerialization.jsonObject(with: send("GET",path)) as? Dict else { throw changed }
        return data
    }
    private func filters(_ values: [String: [String]]) throws -> String {
        let json = try JSONSerialization.data(withJSONObject: values, options: [.sortedKeys])
        guard let text = String(data: json, encoding: .utf8)?.addingPercentEncoding(withAllowedCharacters: .alphanumerics)
        else { throw changed }
        return text
    }
    func cache(_ days: Int, _ now: TimeInterval) throws -> Item? {
        let data = try read("/system/df?type=build-cache")
        guard let rows = data["BuildCache"] as? [Dict] else { return nil }
        // Docker can update parent usage as it prunes children. Count only leaves
        // to avoid advertising old layers that a later build still depends on.
        // Some API versions serialize the field with a leading space.
        var parents = Set<String>()
        for row in rows {
            if let parent = row["Parent"] as? String { parents.insert(parent) }
            for key in ["Parents"," Parents"] {
                if let links = row[key] as? [String] { parents.formUnion(links) }
            }
        }
        var bytes: Int64 = 0, count = 0
        for row in rows {
            guard let id = row["ID"] as? String, !parents.contains(id),
                  row["InUse"] as? Bool == false, row["Shared"] as? Bool == false,
                  let kind = row["Type"] as? String, !["internal","frontend"].contains(kind),
                  let last = timestamp(row["LastUsedAt"]) ?? timestamp(row["CreatedAt"]),
                  last <= now - Double(days)*day,
                  let size = row["Size"] as? Int64, size >= 0 else { continue }
            bytes += size
            count += 1
        }
        guard count > 0 else { return nil }
        return Item(group: .cache, key: "local-build-cache", title: "Docker build cache",
                    detail: "Unused for at least \(days) days · \(count) unshared entries counted",
                    size: bytes, age: days, proof: String(days))
    }
    func inspect(_ id: String, _ size: Int64, _ days: Int, _ now: TimeInterval) throws -> Item? {
        guard id.count == 64, id.allSatisfy({ $0.isHexDigit && $0.isASCII }) else { throw changed }
        let data = try read("/containers/" + id + "/json")
        guard data["Id"] as? String == id, let state = data["State"] as? Dict,
              state["Status"] as? String == "exited", state["Running"] as? Bool == false,
              state["Restarting"] as? Bool == false, state["Paused"] as? Bool == false,
              let end = state["FinishedAt"] as? String, let last = timestamp(end),
              last > 0, last <= now - Double(days)*day,
              let host = data["HostConfig"] as? Dict, let policy = host["RestartPolicy"] as? Dict,
              let mode = policy["Name"] as? String, ["","no"].contains(mode),
              let config = data["Config"] as? Dict, let image = config["Image"] as? String,
              let name = data["Name"] as? String else { return nil }
        let labels = config["Labels"] as? [String:String] ?? [:]
        if ["true","1","yes"].contains(labels["cleanup.keep"]?.lowercased() ?? "") ||
            labels["io.kubernetes.pod.name"] != nil || labels["name.minikube.sigs.k8s.io"] != nil ||
            image.contains("k8s-minikube/") || image.contains("registry.k8s.io/") { return nil }
        let display = String(name.drop(while: { $0 == "/" }))
        let imageName = String(image.prefix(while: { $0 != "@" }))
        return Item(group: .containers, key: id, title: display, detail: imageName + " · " + id.prefix(12),
                    size: max(0,size), age: Int((now - last)/day), proof: end)
    }
    func containers(_ days: Int, _ now: TimeInterval) throws -> [Item] {
        let query = try filters(["status":["exited"]])
        let data = try send("GET","/containers/json?all=1&size=1&filters=" + query)
        guard let rows = try JSONSerialization.jsonObject(with: data) as? [Dict] else { throw changed }
        var result = [Item]()
        for row in rows {
            guard row["State"] as? String == "exited", let id = row["Id"] as? String else { continue }
            if let item = try inspect(id, row["SizeRw"] as? Int64 ?? 0, days, now) { result.append(item) }
        }
        return result
    }
    func remove(_ item: Item, days: Int) throws -> Int64 {
        guard days > 0 else { throw changed }
        let now = Date().timeIntervalSince1970
        switch item.group {
        case .containers:
            guard let fresh = try inspect(item.key, item.size, days, now), fresh.proof == item.proof,
                  fresh.title == item.title, fresh.detail == item.detail else { throw changed }
            _ = try send("DELETE","/containers/" + item.key + "?force=false&v=false")
            return item.size
        case .cache:
            guard item.proof == String(days), try cache(days,now) != nil else { throw changed }
            // This is a time-based Docker policy, not a list of individual file deletions.
            let query = try filters(["until":["\(days * 24)h"]])
            let data = try send("POST","/build/prune?all=false&filters=" + query)
            guard let response = try JSONSerialization.jsonObject(with: data) as? Dict,
                  let reclaimed = response["SpaceReclaimed"] as? Int64 else {
                throw Problem("Docker did not return a total. Rescan to check remaining space.")
            }
            return reclaimed
        default: throw changed
        }
    }
}
