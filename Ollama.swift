import Foundation
import CryptoKit

// The daemon owns the blob store. Never unlink a manifest or a weight file.
// Only talk to the default loopback endpoint, without redirects, proxies or shell configuration.
struct Ollama {
    typealias Request = (_ endpoint: String, _ modelToDelete: String?) throws -> Data
    var request: Request = { endpoint, model in
        // A loopback address alone could also be an SSH port forward.
        if endpoint == "tags" || model != nil {
            let owner = try run("/usr/sbin/lsof",["-nP","-a","-u",String(myID),"-iTCP:11434","-sTCP:LISTEN","-Fpcn"])
            guard Ollama.isLocalListener(owner) else { throw Problem("Cannot verify the local Ollama service.") }
        }
        var args = ["-q","--silent","--noproxy","*","--connect-timeout","2","--max-time",
                    model == nil ? "5" : "60","--max-filesize","8388608","--write-out","%{http_code}"]
        if let model = model {
            let body = try JSONEncoder().encode(["model":model])
            args += ["--request","DELETE","--header","Content-Type: application/json",
                     "--data-binary",String(decoding:body,as:UTF8.self)]
        }
        let data = try run("/usr/bin/curl",args + ["http://127.0.0.1:11434/api/" + endpoint])
        guard data.suffix(3) == Data("200".utf8) else { throw Problem("Ollama did not confirm the request. Rescan to check its status.") }
        return data.dropLast(3)
    }

    static func isLocalListener(_ data: Data) -> Bool {
        let fields = String(decoding:data,as:UTF8.self).split(separator:"\n")
        return fields.filter { $0.hasPrefix("c") }.map { $0.lowercased() } == ["collama"]
            && fields.contains("n127.0.0.1:11434")
    }

    struct Model: Decodable {
        let name, digest: String
    }
    private struct Response: Decodable { let models: [Model] }
    func models(_ endpoint: String) throws -> [Model] {
        let rows = try JSONDecoder().decode(Response.self,from:request(endpoint,nil)).models
        guard Set(rows.map { $0.name.lowercased() }).count == rows.count,
              rows.allSatisfy({ !$0.name.isEmpty && Self.isDigest($0.digest) }) else { throw changed }
        return rows
    }
    static func isDigest(_ value: String) -> Bool {
        value.count == 64 && value.allSatisfy { $0.isASCII && $0.isHexDigit }
    }
}

private struct Manifest: Decodable {
    struct Blob: Decodable {
        let digest: String
        let size: Int64
    }
    let schemaVersion: Int
    let config: Blob
    let layers: [Blob]
}

extension DeveloperLocations {
    // Bind API names to exact, user-owned local manifests. A custom server, a
    // different store layout or a stale digest must never authorize a removal.
    private func manifest(_ model: Ollama.Model) throws -> (String, [String:Int64]) {
        let name = model.name
        guard name.range(of:#"\A(?:[a-zA-Z0-9][a-zA-Z0-9_.-]*/){0,2}[a-zA-Z0-9][a-zA-Z0-9_.-]*:[a-zA-Z0-9][a-zA-Z0-9_.-]*\z"#,
                         options:.regularExpression) != nil else { throw changed }
        var parts = name.replacingOccurrences(of:":",with:"/").components(separatedBy:"/")
        if parts.count == 2 { parts.insert("library",at:0) }
        if parts.count == 3 { parts.insert("registry.ollama.ai",at:0) }
        let path = models + "/manifests/" + parts.joined(separator:"/")
        try checkParents(path)
        let data = Data(try contents(path).utf8)
        let digest = SHA256.hash(data:data).map { String(format:"%02x",$0) }.joined()
        guard digest == model.digest else { throw changed }
        let manifest = try JSONDecoder().decode(Manifest.self,from:data)
        guard manifest.schemaVersion == 2, !manifest.layers.isEmpty else { throw changed }
        var files = [String:Int64]()
        for blob in manifest.layers + [manifest.config] {
            guard blob.digest.hasPrefix("sha256:"), Ollama.isDigest(String(blob.digest.dropFirst(7))) else { throw changed }
            let file = models + "/blobs/" + blob.digest.replacingOccurrences(of:":",with:"-")
            guard let st = metadata(file), st.st_mode & S_IFMT == S_IFREG, st.st_uid == myID,
                  st.st_nlink == 1, st.st_size == blob.size else { throw changed }
            files[file] = Int64(st.st_blocks)*512
        }
        return (path,files)
    }

    func ollamaInventory(_ busy: Busy) throws -> Report {
        guard let api = ollama, (environment["OLLAMA_MODELS"] ?? models) == models else { throw changed }
        try checkDirectory(models + "/blobs")
        let installed = try api.models("tags")
        guard !installed.isEmpty else { return Report() }
        let local = try installed.map(manifest)
        guard Set(local.map { $0.0.lowercased() }).count == installed.count else { throw changed }
        var counts = [String:Int]()
        for (_,files) in local {
            for path in files.keys { counts[path,default:0] += 1 }
        }
        let loaded = try api.models("ps")
        var result = Report()
        for (model,(path,files)) in zip(installed,local) {
            let active = loaded.contains { $0.digest == model.digest || $0.name.lowercased() == model.name.lowercased() }
            let total = files.values.reduce(0,+)
            let exclusive = files.reduce(Int64(0)) { $0 + (counts[$1.key] == 1 ? $1.value : 0) }
            if active || busy.paths.contains(path) || files.keys.contains(where:busy.paths.contains) {
                result.usage.append(Measurement(title:model.name,path:path,reason:"Ollama model in use. Unload it and rescan.",bytes:total))
                continue
            }
            let detail = exclusive == total ? "Local Ollama model" : "Local model · " + human(total-exclusive) + " shared, excluded"
            result.items.append(Item(group:.developer,key:path,title:model.name,detail:detail,
                                     size:exclusive,age:0,developer:.ollama,proof:model.digest))
        }
        return result
    }

    func eraseModel(_ item: Item, busy: Busy) throws {
        guard let api = ollama, item.developer == .ollama,
              let fresh = try ollamaInventory(busy).items.first(where:{ $0.key == item.key }),
              fresh.title == item.title, fresh.proof == item.proof else { throw changed }
        _ = try api.request("delete",fresh.title)
        guard try !api.models("tags").contains(where:{ $0.name == fresh.title }),
              metadata(item.key) == nil, errno == ENOENT else {
            throw Problem("Could not verify model removal. Rescan to check Ollama.")
        }
    }
}
