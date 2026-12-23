import SwiftUI
import AppKit

extension Group {
    var icon: String {
        switch self {
        case .cache: return "square.3.layers.3d"
        case .modules: return "shippingbox"
        case .temp: return "doc.on.doc"
        case .system: return "internaldrive"
        case .developer: return "hammer"
        case .containers: return "cube"
        case .images: return "square.stack.3d.up"
        case .volumes: return "externaldrive"
        }
    }
    var hue: Color {
        switch self {
        case .cache: return .indigo
        case .modules: return .teal
        case .temp: return .orange
        case .system: return .purple
        case .developer: return .indigo
        case .containers, .images: return .blue
        case .volumes: return .teal
        }
    }
    func explanation(_ settings: Options) -> String {
        switch self {
        case .cache: return "Local Docker cache unused for \(settings.dockerDays)+ days. Rebuilding can take longer."
        case .modules: return "Project and dependency age checks passed for \(settings.nodeDays) days. Reinstall before running."
        case .containers: return "Exited \(settings.dockerDays)+ days ago. Removing a container discards its writable layer."
        case .images: return "Only images with no container references. Estimates exclude shared layers. You may need to pull or rebuild an image."
        case .volumes: return "No running or stopped container uses these volumes. They can still hold databases and project files. Back up anything you need."
        case .developer: return "Choose individual models, images, tool versions or entire caches."
        case .system: return "Temporary files older than \(settings.tempDays) days. Caches, logs and Xcode data older than \(settings.systemDays) days."
        case .temp: return "Your temporary files with no detected changes for \(settings.tempDays)+ days."
        }
    }
}
final class Model: ObservableObject {
    @Published var opts = Options()
    @Published var report = Report()
    @Published var status = ""
    @Published var measuring = ""
    @Published var developerReady = false
    @Published var selected = Set<String>()
    @Published var filter: Group?
    @Published var outcome: Outcome?
    var busy: Bool { !status.isEmpty }
    var choices: [Item] { report.items.filter { selected.contains($0.id) } }

    init() {
        let d = UserDefaults.standard
        if let roots = d.stringArray(forKey: "roots") { opts.roots = roots }
        for (key, kp) in [("nodeDays",\Options.nodeDays),("tempDays",\Options.tempDays),("systemDays",\Options.systemDays),("dockerDays",\Options.dockerDays)] {
            let val = d.integer(forKey: key)
            if [1,7,14,30,60,90,180].contains(val) { opts[keyPath:kp] = val }
        }
    }
    func save(_ options: Options) {
        opts = options
        let d = UserDefaults.standard
        d.set(opts.roots,forKey: "roots")
        d.set(opts.nodeDays,forKey: "nodeDays")
        d.set(opts.tempDays,forKey: "tempDays")
        d.set(opts.systemDays,forKey: "systemDays")
        d.set(opts.dockerDays,forKey: "dockerDays")
        refresh()
    }
    func openCategory(_ group: Group?) {
        filter = group
        if group == .developer { measureDeveloperStorage() }
    }

    // Loading this tab can take time on machines with large package caches.
    // Publish partial measurements and keep the other category views available.
    private func measureDeveloperStorage() {
        guard !busy, measuring.isEmpty, !developerReady else { return }
        measuring = "Checking open files…"
        let progress: Progress = { text in DispatchQueue.main.async { self.measuring = text } }
        let display: (Report) -> Void = { partial in
            DispatchQueue.main.async {
                self.report.items.removeAll { $0.group == .developer }
                self.report.items += partial.items
                self.report.usage = partial.usage
            }
        }
        DispatchQueue.global(qos:.utility).async {
            let extra = developerReport(progress:progress, update:display)
            display(extra)
            DispatchQueue.main.async {
                self.report.notes += extra.notes
                self.report.free = extra.free
                self.developerReady = true
                self.measuring = ""
            }
        }
    }

    func refresh(removing chosen: [Item] = [], confirmedImpact: Bool = false, confirmedVolumes: Bool = false) {
        guard !busy, measuring.isEmpty else { return }
        developerReady = false
        let settings = opts
        selected.removeAll()
        outcome = nil
        status = chosen.isEmpty ? "Starting scan…" : "Verifying selection…"
        let update: Progress = { message in DispatchQueue.main.async { self.status = message } }
        DispatchQueue.global(qos:.userInitiated).async {
            let result = chosen.isEmpty ? nil : clean(chosen,options:settings,confirmedImpact:confirmedImpact,confirmedVolumes:confirmedVolumes,progress:update)
            let data = scan(settings,progress:update)
            DispatchQueue.main.async {
                self.report = data
                self.status = ""
                self.outcome = result
                if self.filter == .developer { self.measureDeveloperStorage() }
            }
        }
    }
}

struct Badge: View {
    let group: Group
    var body: some View {
        Image(systemName: group.icon).font(.system(size: 17, weight: .medium))
            .foregroundStyle(group.hue).frame(width: 34,height: 34)
            .background(group.hue.opacity(0.11),in: RoundedRectangle(cornerRadius: 9))
    }
}
struct CandidateRow: View {
    let item: Item
    @Binding var checked: Bool
    var body: some View {
        HStack(spacing: 12) {
            Toggle(isOn:$checked) {
                VStack(alignment:.leading, spacing:4) {
                    Text(verbatim:item.title).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                    if item.profiles.isEmpty {
                        Text(verbatim:item.detail).font(.callout).foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.middle)
                    } else {
                        Label(item.detail,systemImage:"exclamationmark.triangle")
                            .font(.callout).fixedSize(horizontal:false,vertical:true)
                    }
                }.padding(.leading,4).frame(maxWidth:.infinity,alignment:.leading)
            }.toggleStyle(.checkbox)
            if item.file != nil {
                Button { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath:item.key)]) }
                    label: { Image(systemName:"folder").foregroundStyle(.secondary) }
                    .buttonStyle(.plain).help("Show in Finder")
            }
            if item.group != .cache && item.group != .volumes && item.developer != .ollama {
                Text("\(item.age)d").foregroundStyle(.secondary).monospacedDigit()
                    .help(item.group == .images ? "Time since the image was created" : item.group == .containers ? "Time since exit" : "Time since the last modification in this item")
            }
            Text(human(item.size)).fontWeight(.medium).monospacedDigit().frame(minWidth:84,alignment:.trailing)
        }
        .padding(.horizontal,14).padding(.vertical,11).contentShape(Rectangle())
        .background(checked ? Color.accentColor.opacity(0.07) : .clear)
        .help(item.title + "\n" + item.detail + ((item.file == nil && item.group != .images) || item.detail == shortPath(item.key) ? "" : "\n" + shortPath(item.key)))
    }
}
struct OptionsView: View {
    @Environment(\.dismiss) var dismiss
    @State var edited: Options
    let save: (Options) -> Void
    func age(_ label: String, _ value: Binding<Int>) -> some View {
        Picker(label,selection:value) {
            ForEach([1,7,14,30,60,90,180],id:\.self) { d in Text(d == 1 ? "1 day" : "\(d) days").tag(d) }
        }.frame(width: 225, alignment:.trailing)
    }
    func addFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = "Add"
        if panel.runModal() == .OK {
            for url in panel.urls {
                var path = url.resolvingSymlinksInPath().path
                if path.hasPrefix("/tmp/") || path.hasPrefix("/var/") { path = "/private" + path }
                if path != "/", !edited.roots.contains(path) { edited.roots.append(path) }
            }
        }
    }
    var body: some View {
        VStack(alignment:.leading,spacing:16) {
            Text("Scan settings").font(.title2.bold())
            Text("Minimum age").font(.headline)
            HStack { Text("Node modules"); Spacer(); age("",$edited.nodeDays).labelsHidden() }
            HStack { Text("All temporary files"); Spacer(); age("",$edited.tempDays).labelsHidden() }
            HStack { Text("App caches, logs and Xcode data"); Spacer(); age("",$edited.systemDays).labelsHidden() }
            HStack { Text("Exited containers and build cache"); Spacer(); age("",$edited.dockerDays).labelsHidden() }
            Divider()
            HStack {
                Text("Project folders").font(.headline)
                Spacer()
                Button("Add folder…", action:addFolder)
            }
            Text("Only node_modules next to a package.json are eligible. Add an empty .devsweep-keep file to a project to exclude it.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            List(edited.roots,id:\.self) { root in
                HStack {
                    Label(shortPath(root),systemImage:"folder").lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button { edited.roots.removeAll{ $0 == root } } label: { Image(systemName:"minus.circle") }
                        .buttonStyle(.borderless).help("Stop scanning this folder")
                }
            }.frame(height:130).border(.quaternary)
            HStack {
                Button("Restore defaults") { edited = Options() }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save and rescan") { dismiss(); save(edited) }.keyboardShortcut(.defaultAction)
            }
        }.padding(24).frame(width:525)
    }
}
struct ReviewView: View {
    @Environment(\.dismiss) var dismiss
    let items: [Item]
    let settings: Options
    let remove: ([Item],Bool,Bool) -> Void
    @State private var confirmedVolumes = false
    @State private var acknowledged = false
    var requiresAcknowledgement: Bool { items.contains(where:{ $0.requiresAcknowledgement }) }
    var groups: Set<Group> { Set(items.map(\.group)) }
    var body: some View {
        VStack(alignment:.leading,spacing:14) {
            Label("Review removal",systemImage:"exclamationmark.triangle.fill").font(.title2.bold()).foregroundStyle(.primary)
            Text("\(items.count) selected · approximately \(human(items.bytes))").font(.headline)
            ScrollView {
                VStack(alignment:.leading,spacing:12) {
                    warnings
                    Divider()
                    ForEach(items) { item in
                        HStack(spacing:10) {
                            Badge(group:item.group)
                            VStack(alignment:.leading,spacing:2) {
                                Text(verbatim:item.title).fontWeight(.medium)
                                Text(verbatim:item.detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                            }
                            Spacer()
                            Text(human(item.size)).monospacedDigit()
                        }.padding(.vertical,3)
                    }
                }.padding(.trailing,8)
            }.frame(height:min(330,CGFloat(items.count)*68 + CGFloat(Set(items.compactMap(\.developer)).count)*48 + 90))
            if groups.contains(.volumes) {
                Toggle("I understand that removing the selected volumes permanently deletes their data.",isOn:$confirmedVolumes)
                    .toggleStyle(.checkbox).fixedSize(horizontal:false,vertical:true)
            }
            if requiresAcknowledgement {
                Toggle("I understand how removing these items will affect my tools and local data.",isOn:$acknowledged)
                    .toggleStyle(.checkbox).fixedSize(horizontal:false,vertical:true)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Remove permanently",role:.destructive) { dismiss(); remove(items,acknowledged,confirmedVolumes) }
                    .buttonStyle(.borderedProminent).tint(.red)
                    .disabled((requiresAcknowledgement && !acknowledged) || (groups.contains(.volumes) && !confirmedVolumes))
            }
        }.padding(24).frame(width:550)
    }
    var warnings: some View {
        VStack(alignment:.leading,spacing:8) {
            Text("Removal is permanent. Items will bypass the Trash.").fontWeight(.semibold)
            if groups.contains(.volumes) {
                Text("Unused volumes can contain databases and backups. Verify the names below before deleting their contents.").fontWeight(.medium)
            }
            if groups.contains(.images) {
                Text("Local images may need to be rebuilt or pulled again. Estimates exclude shared layers. Mac free space can change by a different amount.")
            }
            if groups.contains(.containers) {
                Text("Selected containers lose their writable data and configuration. Images and volumes are separate selections.")
            }
            if groups.contains(.cache) {
                Text("Docker will prune eligible build cache unused for at least \(settings.dockerDays) days at cleanup time. The next build may be slower.")
            }
            if groups.contains(.modules) {
                Text("Reinstall project dependencies before use. Any local edits inside node_modules will be lost.")
            }
            if groups.contains(.system) {
                Text("Apps may need to download or rebuild cached data. Deleted logs will no longer be available for troubleshooting.")
            }
            if items.contains(where:{ $0.developer == .ollama }) {
                Text("Ollama will remove the selected tags. Back up custom models first. Shared files are excluded from the estimate.")
            }
            if items.contains(where:{ !$0.profiles.isEmpty }) {
                Text("The listed emulators will stop booting until you reinstall the exact images. Device profiles and user data stay in place.").fontWeight(.medium)
            } else if items.contains(where:{ $0.developer == .android }) {
                Text("Check for other emulators that need these images. Reinstall them in Android SDK Manager.")
            }
            if items.contains(where:{ $0.developer == .claude }) {
                Text("Save any work inside Cowork first. Changes on the VM disk can be lost. Claude may rebuild or download the images. The session data file stays in place.")
            }
            if items.contains(where:{ $0.developer == .ruby }) {
                Text("Removing Ruby deletes its installed gems and local edits. Check your projects’ .ruby-version files first. You may need to reinstall Ruby and its gems.")
            }
            if items.contains(where:{ $0.developer == .packageCache || $0.developer == .gradle }) {
                Text("Selected caches and distributions will be cleared in full, including recent files. Offline builds may fail until you download them again.")
            }
            if groups.contains(.temp) { Text("Check that you no longer need the selected temporary files.") }
        }.fixedSize(horizontal:false,vertical:true)
    }
}

extension DeveloperKind {
    var icon: String {
        switch self {
        case .ollama: return "cpu"
        case .android: return "iphone"
        case .claude: return "desktopcomputer"
        case .gradle: return "hammer"
        case .ruby: return "diamond"
        case .packageCache: return "shippingbox"
        }
    }
}

struct StorageOverview: View {
    let report: Report
    private struct Segment: Identifiable {
        let id: String
        let bytes: Int64
        let color: Color
    }

    var body: some View {
        let used = max(0,report.capacity-report.free)
        let docker = report.items.filter { [.images,.volumes,.cache,.containers].contains($0.group) }.bytes
        let generated = report.group(.modules).bytes + report.group(.developer).bytes
        let system = report.group(.system).bytes + report.group(.temp).bytes
        let parts = [
            Segment(id:"Docker",bytes:docker,color:.blue),
            Segment(id:"Developer",bytes:generated,color:.indigo),
            Segment(id:"System & temp",bytes:system,color:.orange),
            Segment(id:"Other used",bytes:max(0,used-report.items.bytes),color:.secondary.opacity(0.45)),
            Segment(id:"Free",bytes:report.free,color:.green)
        ]
        let scale = max(1,parts.reduce(Int64(0)) { $0 + $1.bytes })
        if report.capacity > 0 {
            VStack(alignment:.leading,spacing:10) {
                HStack {
                    Text("Mac storage").font(.headline)
                    Spacer()
                    Text("\(human(used)) of \(human(report.capacity)) used").monospacedDigit()
                }
                GeometryReader { proxy in
                    HStack(spacing:0) {
                        ForEach(parts) { segment in
                            Rectangle().fill(segment.color)
                                .frame(width:proxy.size.width * CGFloat(segment.bytes) / CGFloat(scale))
                                .help(segment.id + " · " + human(segment.bytes))
                        }
                    }.clipShape(RoundedRectangle(cornerRadius:6))
                }.frame(height:20)
                HStack(spacing:14) {
                    ForEach(parts) { segment in
                        HStack(spacing:4) {
                            Circle().fill(segment.color).frame(width:8,height:8)
                            Text(segment.id).lineLimit(1)
                        }.help(human(segment.bytes))
                    }
                }.font(.caption)
                Text("Categories estimate items available for review. Docker usage can differ from space freed on your Mac.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            }.padding(16).background(Color(nsColor:.controlBackgroundColor),in:RoundedRectangle(cornerRadius:12))
        }
    }
}

struct Dashboard: View {
    @ObservedObject var model: Model
    @State var showOptions = false
    @State var showReview = false
    @State var showIssues = false
    @State private var expanded = Set<SystemArea>()
    @State private var collapsed: Set<DeveloperKind> = [.gradle,.ruby,.packageCache]
    @State private var dockerSearch = ""
    @State private var hideEmpty = false
    private let inset: CGFloat = 24

    func entry(_ group: Group?) -> some View {
        let active = model.filter == group
        let size = group.map { model.report.group($0).bytes } ?? model.report.items.bytes
        return Button {
            model.openCategory(group)
        } label: {
            HStack(spacing:9) {
                Image(systemName:group?.icon ?? "square.grid.2x2")
                    .font(.system(size:15,weight:.medium)).frame(width:20)
                    .foregroundStyle(active ? Color.white : (group?.hue ?? .accentColor))
                Text(group == .images ? "Images" : group == .volumes ? "Volumes" : group?.rawValue ?? "All items").fontWeight(active ? .semibold : .regular)
                    .lineLimit(1).minimumScaleFactor(0.9).layoutPriority(1)
                Spacer(minLength:3)
                Text(group == .developer && !model.developerReady ? (model.measuring.isEmpty ? "Scan" : "Scanning") : human(size))
                    .font(.caption).monospacedDigit()
                    .foregroundStyle(active ? .white.opacity(0.86) : Color.secondary)
            }
            .padding(.horizontal,10).frame(height:32)
            .foregroundStyle(active ? Color.white : .primary)
            .background(active ? Color.accentColor : .clear,in:RoundedRectangle(cornerRadius:8))
            .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
    var sidebar: some View {
        VStack(alignment:.leading,spacing:3) {
            HStack(spacing:10) {
                Image(systemName:"externaldrive.fill").foregroundStyle(.white)
                    .font(.system(size:18)).frame(width:34,height:34)
                    .background(LinearGradient(colors:[.teal,.blue],startPoint:.topLeading,endPoint:.bottomTrailing),
                                in:RoundedRectangle(cornerRadius:10))
                Text("Dev Sweep").font(.system(size:19,weight:.semibold,design:.rounded))
            }.padding(.leading,8).padding(.bottom,12)
            entry(nil)
            Text("On this Mac").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                .padding(.leading,11).padding(.top,10)
            entry(.modules)
            entry(.temp)
            entry(.system)
            entry(.developer)
            Text("Docker Desktop").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                .padding(.leading,11).padding(.top,10)
            entry(.cache)
            entry(.containers)
            entry(.images)
            entry(.volumes)
            Spacer()
            VStack(alignment:.leading,spacing:5) {
                Label("Mac storage",systemImage:"internaldrive").foregroundStyle(.secondary).font(.callout)
                Text(human(model.report.free) + " free").font(.headline).monospacedDigit()
            }.padding(.horizontal,10).padding(.bottom,12)
            Divider()
            Button { showOptions = true } label: {
                Label("Scan settings…",systemImage:"slider.horizontal.3")
                    .frame(maxWidth:.infinity,alignment:.leading).padding(10).contentShape(Rectangle())
            }.buttonStyle(.plain).keyboardShortcut(",",modifiers:.command).disabled(model.busy || !model.measuring.isEmpty)
        }.padding(.horizontal,13).padding(.top,22).padding(.bottom,9).frame(width:260)
        .background(.thinMaterial)
    }
    var header: some View {
        let items = model.filter.map { model.report.group($0) } ?? model.report.items
        return HStack {
            VStack(alignment:.leading,spacing:6) {
                Text(model.filter?.rawValue ?? "Storage review").font(.system(size:25,weight:.semibold))
                if model.busy {
                    Text(model.status).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                } else if let group = model.filter, let total = model.report.dockerTotals[group] {
                    Text("\(items.count) of \(total) eligible · \(human(items.bytes)) estimated").foregroundStyle(.secondary)
                } else if model.filter == .developer {
                    Text("\(human(items.bytes)) available for review · read-only sizes excluded").foregroundStyle(.secondary)
                } else {
                    Text("\(items.count) \(items.count == 1 ? "item" : "items") · \(human(items.bytes)) estimated")
                        .foregroundStyle(.secondary).monospacedDigit()
                }
            }
            Spacer()
            Button { model.refresh() } label: { Label("Rescan",systemImage:"arrow.clockwise") }
                .keyboardShortcut("r",modifiers:.command).disabled(model.busy || !model.measuring.isEmpty)
        }.padding(inset)
    }

    func dockerList(_ kind: Group) -> some View {
        let all = model.report.group(kind)
        let query = dockerSearch.trimmingCharacters(in:.whitespacesAndNewlines)
        let visible = all.filter {
            (kind != .volumes || !hideEmpty || $0.size > 0) &&
            (query.isEmpty || [$0.title,$0.detail,$0.key].contains { $0.localizedCaseInsensitiveContains(query) })
        }
        return VStack(alignment:.leading,spacing:12) {
            Label(kind.explanation(model.opts),systemImage:kind == .volumes ? "exclamationmark.triangle" : "info.circle")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            if all.isEmpty {
                Text("No eligible items to review.").font(.headline).padding(.vertical,16)
            } else {
                HStack(spacing:12) {
                    TextField(kind == .images ? "Search by image name, tag or ID" : "Search by volume name or project",text:$dockerSearch)
                        .textFieldStyle(.roundedBorder)
                    if kind == .volumes {
                        Toggle("Hide empty (\(all.filter { $0.size == 0 }.count))",isOn:$hideEmpty).toggleStyle(.checkbox)
                    }
                }
                HStack {
                    Text("\(visible.count) shown · \(human(visible.bytes))").foregroundStyle(.secondary)
                    Spacer()
                    Text(kind == .images ? "Unique size" : "Data size").fontWeight(.medium)
                }.font(.callout).padding(.horizontal,14)
                if visible.isEmpty {
                    Text("No matches. Your selections are unchanged.").foregroundStyle(.secondary)
                } else { rows(visible) }
            }
        }
    }

    @ViewBuilder func section(_ kind: Group) -> some View {
        let items = model.report.group(kind)
        if !items.isEmpty || (kind == .system && model.filter == .system) {
            VStack(alignment:.leading,spacing:11) {
                if kind != .developer || model.filter == nil {
                    HStack(spacing:10) {
                        Badge(group:kind)
                        VStack(alignment:.leading,spacing:3) {
                            HStack {
                                Text(kind.rawValue).font(.headline)
                                Spacer()
                                Text(human(items.bytes)).font(.callout.bold()).monospacedDigit()
                            }
                            Text(kind.explanation(model.opts)).font(.callout).foregroundStyle(.secondary)
                                .fixedSize(horizontal:false,vertical:true)
                        }
                    }
                }
                if kind == .system {
                    ForEach(SystemArea.allCases) { area in
                        systemRows(area, items.filter { $0.system?.area == area })
                    }
                } else if kind == .developer {
                    ForEach(DeveloperKind.allCases,id:\.self) { type in
                        let subset = items.filter { $0.developer == type }
                        if !subset.isEmpty { developerRows(type,subset) }
                    }
                } else { rows(items) }
            }
        }
    }
    func developerRows(_ type: DeveloperKind, _ items: [Item]) -> some View {
        let open = !collapsed.contains(type)
        let count = items.filter { model.selected.contains($0.id) }.count
        return VStack(alignment:.leading,spacing:6) {
            Button {
                if open { collapsed.insert(type) } else { collapsed.remove(type) }
            } label: {
                HStack(spacing:9) {
                    Image(systemName:"chevron.right").rotationEffect(.degrees(open ? 90 : 0))
                        .font(.caption.bold()).foregroundStyle(.secondary).frame(width:10)
                    Image(systemName:type.icon).foregroundStyle(Color.indigo).frame(width:18)
                    Text(type.rawValue).font(.headline)
                    Text(count == 0 ? "\(items.count)" : "\(count) of \(items.count) selected")
                        .font(.callout).foregroundStyle(count == 0 ? Color.secondary : Color.accentColor)
                    Spacer()
                    Text(human(items.bytes)).fontWeight(.semibold).monospacedDigit()
                }.padding(.trailing,14).frame(height:30).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityValue(open ? "Expanded" : "Collapsed")
            if open {
                rows(items)
            }
        }
    }
    func rows(_ items: [Item]) -> some View {
        LazyVStack(spacing:0) {
            ForEach(items) { item in
                if item.id != items.first?.id { Divider().padding(.leading,44) }
                CandidateRow(item:item,checked:Binding(get:{ model.selected.contains(item.id) },set:{ on in
                    if on { model.selected.insert(item.id) } else { model.selected.remove(item.id) }
                }))
            }
        }.background(Color(nsColor:.controlBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius:10))
    }

    func systemRows(_ area: SystemArea, _ items: [Item]) -> some View {
        let count = items.filter { model.selected.contains($0.id) }.count
        let open = expanded.contains(area)
        let countText = count > 0 ? "\(count) of \(items.count) selected" : "\(items.count) eligible"
        return VStack(spacing:8) {
            HStack(spacing:10) {
                Button {
                    if open { expanded.remove(area) } else { expanded.insert(area) }
                } label: {
                    HStack(spacing:10) {
                        Image(systemName: "chevron.right").font(.caption.bold())
                            .rotationEffect(.degrees(open ? 90 : 0)).frame(width:12)
                        Text(area.rawValue).fontWeight(.medium)
                        Text(countText).foregroundStyle(.secondary).font(.callout)
                        Spacer()
                        Text(human(items.bytes)).monospacedDigit()
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain).disabled(items.isEmpty)
                if open && items.count > 1 {
                    Button(count == items.count ? "Clear" : "Select all") {
                        let keys = items.map(\.id)
                        if count == items.count { model.selected.subtract(keys) }
                        else { model.selected.formUnion(keys) }
                    }.controlSize(.small)
                }
            }.padding(.horizontal,14).frame(height:36)
                .background(Color(nsColor:.controlBackgroundColor),in:RoundedRectangle(cornerRadius:9))
            if open && !items.isEmpty { rows(items) }
        }
    }

    var readOnlyStorage: some View {
        let entries = model.report.usage
        let biggest = max(1,entries.map(\.bytes).max() ?? 0)
        return VStack(alignment:.leading,spacing:12) {
            Label("Storage in use · read-only",systemImage:"lock").font(.headline)
            Text("Excluded from estimates. Close busy tools and rescan to check again.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            ForEach(entries) { entry in
                VStack(alignment:.leading,spacing:5) {
                    HStack {
                        Text(verbatim:entry.title).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Text(human(entry.bytes)).monospacedDigit()
                    }
                    GeometryReader { geo in
                        Capsule().fill(.quaternary).overlay(alignment:.leading) {
                            Capsule().fill(Color.indigo.opacity(0.68))
                                .frame(width:geo.size.width * CGFloat(entry.bytes) / CGFloat(biggest))
                        }
                    }.frame(height:5)
                    Text(entry.reason).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal:false,vertical:true)
                    if entry.path == DeveloperLocations.live.models,
                       let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier:"com.electron.ollama") {
                        Button("Open Ollama") {
                            NSWorkspace.shared.openApplication(at:url,configuration:NSWorkspace.OpenConfiguration())
                        }.buttonStyle(.link)
                    }
                    if entry.path == DeveloperLocations.live.dockerDisk {
                        HStack(spacing:16) {
                            ForEach([Group.images,.volumes,.containers,.cache]) { kind in
                                Button(kind.rawValue) { model.openCategory(kind) }
                            }
                        }.buttonStyle(.link)
                    }
                }.help(shortPath(entry.path))
            }
        }.padding(16).background(Color(nsColor:.controlBackgroundColor),in:RoundedRectangle(cornerRadius:12))
    }

    var warnings: [String] { (model.outcome?.issues ?? []) + model.report.notes }
    var results: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment:.leading,spacing:16) {
                    Color.clear.frame(height:0).id("top")
                    if let result = model.outcome {
                        Label(result.summary,systemImage:result.issues.isEmpty ? "checkmark.circle.fill" : "info.circle")
                            .foregroundStyle(result.issues.isEmpty ? Color.green : Color.primary).fontWeight(.medium)
                    }
                    if !warnings.isEmpty {
                        Button { showIssues = true } label: {
                            Label(warnings.count == 1 ? warnings[0] : "Some items could not be checked or removed. View details…",
                                  systemImage:"exclamationmark.triangle")
                            .multilineTextAlignment(.leading).fixedSize(horizontal:false,vertical:true)
                        }.buttonStyle(.link)
                    }
                    if !model.measuring.isEmpty {
                        HStack {
                            ProgressView().controlSize(.small)
                            Text(model.measuring).foregroundStyle(.secondary)
                        }
                    }
                    if model.filter == nil {
                        StorageOverview(report:model.report)
                    }
                    if let kind = model.filter, kind.isDockerStorage {
                        dockerList(kind)
                    } else if model.filter == .developer {
                        section(.developer)
                        if !model.report.usage.isEmpty { readOnlyStorage }
                        if model.developerReady && model.report.group(.developer).isEmpty {
                            Text("No developer items are available for removal.").foregroundStyle(.secondary)
                        }
                    } else if model.filter != .system && (model.filter.map { model.report.group($0) } ?? model.report.items).isEmpty {
                        VStack(spacing:10) {
                            Image(systemName:"tray").font(.system(size:30)).foregroundStyle(.secondary)
                            Text("No items to review").font(.title3.weight(.medium))
                            Text(model.filter?.explanation(model.opts) ?? "No eligible items were found with these settings.")
                                .foregroundStyle(.secondary).multilineTextAlignment(.center)
                            Button("Scan settings…") { showOptions = true }.padding(.top,5)
                        }.frame(maxWidth:.infinity).padding(.vertical,55)
                    } else {
                        ForEach(Group.allCases) { kind in
                            if model.filter == nil || model.filter == kind { section(kind) }
                        }
                    }
                }.padding(.horizontal,inset).padding(.bottom,20)
            }.onChange(of:model.filter) { _ in dockerSearch = ""; hideEmpty = false; proxy.scrollTo("top",anchor:.top) }
        }
    }
    var footer: some View {
        HStack {
            let chosen = model.choices
            VStack(alignment:.leading,spacing:3) {
                Text(chosen.isEmpty ? "Nothing selected" : "\(chosen.count) selected · \(human(chosen.bytes))")
                    .fontWeight(.semibold).monospacedDigit()
                Text(chosen.isEmpty ? "Select items to estimate savings." : "Estimated savings across all categories.").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if !chosen.isEmpty { Button("Clear selection") { model.selected.removeAll() }.buttonStyle(.plain) }
            Button("Review…") { showReview = true }
                .buttonStyle(.borderedProminent).controlSize(.large).disabled(chosen.isEmpty || model.busy || !model.measuring.isEmpty)
        }.padding(.horizontal,inset).padding(.vertical,15)
    }
    var body: some View {
        HStack(spacing:0) {
            sidebar
            Divider()
            VStack(spacing:0) {
                header
                Divider()
                if model.busy {
                    VStack(spacing:15) {
                        ProgressView().controlSize(.regular)
                        Text(model.status).foregroundStyle(.secondary).lineLimit(2).truncationMode(.middle)
                    }.frame(maxWidth:.infinity,maxHeight:.infinity).padding(24)
                } else { results }
                Divider()
                footer
            }.background(Color(nsColor:.windowBackgroundColor))
        }.frame(minWidth:820,minHeight:535)
            .sheet(isPresented:$showOptions) { OptionsView(edited:model.opts,save:model.save) }
            .sheet(isPresented:$showReview) {
                ReviewView(items:model.choices,settings:model.opts) { model.refresh(removing:$0,confirmedImpact:$1,confirmedVolumes:$2) }
            }
            .sheet(isPresented:$showIssues) {
                VStack(alignment:.leading,spacing:16) {
                    Text("Scan and cleanup details").font(.headline)
                    ScrollView { Text(warnings.joined(separator:"\n\n")).textSelection(.enabled) }
                    HStack { Spacer(); Button("Done") { showIssues = false }.keyboardShortcut(.defaultAction) }
                }.padding(24).frame(width:460,height:280)
            }
    }
}

@main
struct DevSweep: App {
    @StateObject private var model = Model()
    init() {
        guard getuid() != 0 else { print("Run Dev Sweep as your normal macOS user."); exit(1) }
        if CommandLine.arguments.contains("--scan") {
            var report = scan(Options())
            if CommandLine.arguments.contains("--developer") {
                let extra = developerReport()
                report.items += extra.items
                report.usage = extra.usage
                report.notes += extra.notes
                report.free = extra.free
            }
            printReport(report)
            exit(0)
        }
    }
    var body: some Scene {
        Window("Dev Sweep",id:"review") {
            Dashboard(model:model).onAppear { model.refresh() }
        }.defaultSize(width:960,height:665)
    }
}
