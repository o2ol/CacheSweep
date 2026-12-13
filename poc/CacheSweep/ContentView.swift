//
//  ContentView.swift
//  hotd0g-cacheclean
//
//  只做一件事：清理各 App 的 Library/Caches 与 tmp。
//  基于 hotd0g（GPL-3.0, Simon Münch / lostfnm）。
//

import SwiftUI
import UIKit
import Foundation

// MARK: - 模型

struct AppEntry: Identifiable {
    let id: String            // bundle id（按 App 聚合）
    let bundleID: String
    var name: String
    var bytes: Int64          // -1 = 尚未计算
    var selected: Bool
}

enum Brand {
    static let name = "缓存清理"
    static let sub = "只清理 Library/Caches 与 tmp"
}

// MARK: - 引擎

final class CacheEngine: ObservableObject {
    @Published var apps: [AppEntry] = []
    @Published var log: String = ""
    @Published var status: String = "未连接"
    @Published var busy: Bool = false
    @Published var connected: Bool = false
    @Published var lastFreed: String = ""
    @Published var sizesRev: Int = 0
    var autoClear = false

    private var rootPath = ""
    private var didHook = false
    private var catalog: [String: String] = [:]
    private var sizesLoading: Set<String> = []

    let containers = "/private/var/mobile/Containers/Data/Application"

    // MARK: 计算属性

    var totalBytes: Int64 { apps.reduce(0) { $0 + max(0, $1.bytes) } }
    var selectedBytes: Int64 { apps.filter { $0.selected }.reduce(0) { $0 + max(0, $1.bytes) } }
    var selectedCount: Int { apps.filter { $0.selected }.count }
    var pendingCount: Int { apps.filter { $0.bytes < 0 }.count }

    // MARK: 日志

    func append(_ s: String) {
        if let d = (s + "\n").data(using: .utf8) { FileHandle.standardOutput.write(d) }
        DispatchQueue.main.async { self.log += s + "\n" }
    }

    func hook() {
        guard !didHook else { return }
        didHook = true
        cs_set_logger { [weak self] line in
            let t = line ?? ""
            if !t.isEmpty, let self = self { self.append(t) }
        }
    }

    private func d(_ v: Any?) -> [AnyHashable: Any] { (v as? [AnyHashable: Any]) ?? [:] }
    private func s(_ d: [AnyHashable: Any], _ k: String) -> String { d[k] as? String ?? "" }
    private func b(_ d: [AnyHashable: Any], _ k: String) -> Bool { d[k] as? Bool ?? false }

    // MARK: 名称目录

    func loadCatalog() {
        let p = Bundle.main.bundlePath + "/names.json"
        guard let d = try? Data(contentsOf: URL(fileURLWithPath: p)),
              let obj = try? JSONSerialization.jsonObject(with: d) as? [String: [String: Any]] else { return }
        var m: [String: String] = [:]
        for (bid, v) in obj {
            if let n = v["name"] as? String, !n.isEmpty { m[bid] = n }
        }
        catalog = m
    }

    // MARK: 连接 + 授权 + 秒出列表

    func bootstrap() {
        guard !busy else { return }
        busy = true
        status = "连接中…"
        hook()
        loadCatalog()
        DispatchQueue.global(qos: .userInitiated).async {
            let g = self.d(cs_grant_containers())
            guard self.b(g, "ok") else {
                DispatchQueue.main.async {
                    self.status = "授权失败"
                    self.busy = false
                }
                self.append("grant failed: \(self.s(g, "error"))")
                return
            }
            self.rootPath = self.s(g, "path")
            DispatchQueue.main.async {
                self.connected = true
                self.busy = false
                self.scan()
            }
        }
    }

    func scan() {
        guard !busy, !rootPath.isEmpty else { return }
        busy = true
        status = "扫描中…"
        DispatchQueue.global(qos: .userInitiated).async {
            let fm = FileManager.default
            var agg: [String: [String]] = [:]
            let uuids = (try? fm.contentsOfDirectory(atPath: self.rootPath)) ?? []
            for u in uuids where !u.hasPrefix(".") {
                let cdir = self.rootPath + "/" + u
                var isDir: ObjCBool = false
                guard fm.fileExists(atPath: cdir, isDirectory: &isDir), isDir.boolValue else { continue }
                let bid = self.bundleID(cdir)
                var dirs: [String] = []
                for rel in ["Library/Caches", "tmp"] {
                    let p = cdir + "/" + rel
                    var d: ObjCBool = false
                    if fm.fileExists(atPath: p, isDirectory: &d), d.boolValue { dirs.append(p) }
                }
                guard !dirs.isEmpty else { continue }
                agg[bid, default: []].append(contentsOf: dirs)
            }
            let out = agg.map { bid, _ in
                AppEntry(id: bid, bundleID: bid,
                         name: bid == "(unknown)" ? "未知容器" : (self.catalog[bid] ?? bid),
                         bytes: -1,
                         selected: !bid.hasPrefix("com.apple."))
            }.sorted { $0.name.localizedCompare($1.name) == .orderedAscending }
            DispatchQueue.main.async {
                self.apps = out
                self.status = "\(out.count) 个 App"
                self.busy = false
                if self.autoClear {
                    self.autoClear = false
                    self.clear()
                }
            }
            self.append("扫描完成：\(out.count) 个 App")
        }
    }

    func bundleID(_ container: String) -> String {
        let meta = container + "/.com.apple.mobile_container_manager.metadata.plist"
        if let data = try? Data(contentsOf: URL(fileURLWithPath: meta)),
           let o = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
           let id = o["MCMMetadataIdentifier"] as? String, !id.isEmpty { return id }
        for (rel, suffix) in [("Library/Preferences", ".plist"),
                              ("Library/Saved Application State", ".savedState")] {
            let dir = container + "/" + rel
            if let names = try? FileManager.default.contentsOfDirectory(atPath: dir) {
                for n in names where n.hasSuffix(suffix) {
                    let id = String(n.dropLast(suffix.count))
                    if id.contains("."), !id.hasPrefix("."), id.count > 3 { return id }
                }
            }
        }
        return "(unknown)"
    }

    // MARK: 按需大小

    func computeSize(_ i: Int) {
        guard apps.indices.contains(i) else { return }
        let app = apps[i]
        guard app.bytes < 0, !sizesLoading.contains(app.bundleID) else { return }
        sizesLoading.insert(app.bundleID)
        let bid = app.bundleID
        let dirs = dirsFor(bid)
        DispatchQueue.global(qos: .utility).async {
            var bytes: Int64 = 0
            for p in dirs { bytes += self.measure(p) }
            DispatchQueue.main.async {
                if let idx = self.apps.firstIndex(where: { $0.bundleID == bid }) {
                    self.apps[idx].bytes = bytes
                    if bytes == 0 { self.apps[idx].selected = false }
                }
                self.sizesLoading.remove(bid)
                self.sizesRev &+= 1
            }
        }
    }

    /// 目录是按 bundle id 聚合的，这里重新定位容器目录
    private func dirsFor(_ bid: String) -> [String] {
        let fm = FileManager.default
        var out: [String] = []
        let uuids = (try? fm.contentsOfDirectory(atPath: rootPath)) ?? []
        for u in uuids where !u.hasPrefix(".") {
            let cdir = rootPath + "/" + u
            guard bundleID(cdir) == bid else { continue }
            for rel in ["Library/Caches", "tmp"] {
                let p = cdir + "/" + rel
                var d: ObjCBool = false
                if fm.fileExists(atPath: p, isDirectory: &d), d.boolValue { out.append(p) }
            }
        }
        return out
    }

    func computeAllSizes() {
        for i in apps.indices where apps[i].bytes < 0 { computeSize(i) }
    }

    // MARK: 清理

    func clear() {
        guard !busy else { return }
        let targets = apps.filter { $0.selected }
        guard !targets.isEmpty else { return }
        busy = true
        status = "清理中…"
        let t0 = Date()
        DispatchQueue.global(qos: .userInitiated).async {
            var freed: Int64 = 0
            var removed = 0, failed = 0
            for app in targets {
                for dir in self.dirsFor(app.bundleID) {
                    guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir) else { continue }
                    for n in names {
                        let full = dir + "/" + n
                        let size = self.measure(full)
                        do {
                            try FileManager.default.removeItem(atPath: full)
                            freed += size
                            removed += 1
                        } catch {
                            failed += 1
                        }
                    }
                }
            }
            let secs = String(format: "%.1fs", Date().timeIntervalSince(t0))
            let summary = "释放 \(CacheEngine.fmt(freed)) · 删除 \(removed) 项 · 失败 \(failed) · \(secs)"
            self.append(summary)
            DispatchQueue.main.async {
                self.lastFreed = summary
                self.status = summary
                self.busy = false
                self.apps = self.apps.map { var a = $0; a.bytes = -1; return a }
                self.scan()
            }
        }
    }

    // MARK: 选择

    func selectAll(_ on: Bool) {
        for i in apps.indices { apps[i].selected = on }
    }

    // MARK: 真实图标（iTunes lookup + 本地缓存）

    @Published var iconsRev = 0
    private var iconCache: [String: UIImage] = [:]
    private var iconLoading: Set<String> = []
    private var iconFailed: Set<String> = []
    private lazy var iconDir: URL = {
        let d = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Icons", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()

    func icon(_ bid: String) -> UIImage? {
        if let img = iconCache[bid] { return img }
        guard bid != "(unknown)", !iconLoading.contains(bid), !iconFailed.contains(bid) else { return nil }
        iconLoading.insert(bid)
        let file = iconDir.appendingPathComponent(bid + ".png")
        DispatchQueue.global(qos: .utility).async {
            if let d = try? Data(contentsOf: file), let img = UIImage(data: d) {
                DispatchQueue.main.async {
                    self.iconCache[bid] = img
                    self.iconLoading.remove(bid)
                    self.iconsRev &+= 1
                }
                return
            }
            self.fetchIcon(bid) { img in
                DispatchQueue.main.async {
                    if let img = img {
                        self.iconCache[bid] = img
                        if let d = img.pngData() { try? d.write(to: file) }
                    } else {
                        self.iconFailed.insert(bid)
                    }
                    self.iconLoading.remove(bid)
                    self.iconsRev &+= 1
                }
            }
        }
        return nil
    }

    private func fetchIcon(_ bid: String, done: @escaping (UIImage?) -> Void) {
        var comps = URLComponents(string: "https://itunes.apple.com/lookup")!
        comps.queryItems = [URLQueryItem(name: "bundleId", value: bid),
                            URLQueryItem(name: "country", value: "cn")]
        guard let url = comps.url else { return done(nil) }
        URLSession.shared.dataTask(with: url) { data, _, _ in
            guard let data = data,
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let results = obj["results"] as? [[String: Any]],
                  let first = results.first,
                  let art = first["artworkUrl100"] as? String,
                  let artURL = URL(string: art) else { return done(nil) }
            URLSession.shared.dataTask(with: artURL) { d, _, _ in
                done(d.flatMap { UIImage(data: $0) })
            }.resume()
        }.resume()
    }

    // MARK: 工具

    func measure(_ path: String) -> Int64 {
        let fm = FileManager.default
        guard let en = fm.enumerator(atPath: path) else { return 0 }
        var bytes: Int64 = 0
        while let rel = en.nextObject() as? String {
            let full = path + "/" + rel
            if let a = try? fm.attributesOfItem(atPath: full),
               (a[.type] as? FileAttributeType) == .typeRegular {
                bytes += (a[.size] as? NSNumber)?.int64Value ?? 0
            }
        }
        return bytes
    }

    static func fmt(_ bytes: Int64) -> String {
        if bytes < 0 { return "…" }
        if bytes == 0 { return "空" }
        let units = ["B", "KB", "MB", "GB"]
        var v = Double(bytes), i = 0
        while v >= 1024 && i < units.count - 1 { v /= 1024; i += 1 }
        return String(format: "%.1f %@", v, units[i])
    }
}

// MARK: - 组件

struct AppRow: View {
    let app: AppEntry
    let icon: UIImage?

    private func avatarColor(_ seed: String) -> Color {
        var h: UInt32 = 5381
        for b in seed.utf8 { h = (h &* 33) &+ UInt32(b) }
        return Color(hue: Double(h % 360) / 360.0, saturation: 0.55, brightness: 0.72)
    }

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                if let icon = icon {
                    Image(uiImage: icon)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                } else {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(avatarColor(app.bundleID))
                    Text(String(app.name.prefix(1)))
                        .font(.system(size: 15, weight: .bold))
                        .foregroundColor(.white)
                }
            }
            .frame(width: 34, height: 34)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

            VStack(alignment: .leading, spacing: 2) {
                Text(app.name).font(.body).lineLimit(1)
                if app.name != app.bundleID {
                    Text(app.bundleID)
                        .font(.caption2)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 8)

            Text(CacheEngine.fmt(app.bytes))
                .font(.subheadline.monospacedDigit())
                .foregroundColor(app.bytes == 0 ? .secondary : .primary)

            Image(systemName: app.selected ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 20))
                .foregroundColor(app.selected ? .blue : Color(.tertiaryLabel))
        }
        .padding(.vertical, 2)
    }
}

// MARK: - 主界面（底部 Tab，参考 Facet）

struct ContentView: View {
    @StateObject private var engine = CacheEngine()
    @State private var tab = 0

    var body: some View {
        TabView(selection: $tab) {
            NavigationView { CleanView() }
                .tabItem { Label("清理", systemImage: "trash.circle") }
                .tag(0)
            NavigationView { LogView() }
                .tabItem { Label("日志", systemImage: "text.alignleft") }
                .tag(1)
            NavigationView { AboutView() }
                .tabItem { Label("关于", systemImage: "info.circle") }
                .tag(2)
        }
        .tint(.blue)
        .environmentObject(engine)
        .onAppear {
            engine.hook()
            if ProcessInfo.processInfo.arguments.contains("--autorun") { engine.bootstrap() }
            if ProcessInfo.processInfo.arguments.contains("--shot") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 6) {
                    let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
                    guard let win = scenes.first?.windows.first else { return }
                    let renderer = UIGraphicsImageRenderer(bounds: win.bounds)
                    let img = renderer.image { _ in
                        win.drawHierarchy(in: win.bounds, afterScreenUpdates: true)
                    }
                    if let data = img.pngData() {
                        let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                            .appendingPathComponent("ui.png")
                        try? data.write(to: url)
                        print("[cachesweep] shot -> \(url.path) \(data.count) B")
                    }
                }
            }
            if ProcessInfo.processInfo.arguments.contains("--autoclear") { engine.autoClear = true }
        }
    }
}

// MARK: - 清理页

struct CleanView: View {
    @EnvironmentObject private var engine: CacheEngine
    @State private var confirm = false

    var body: some View {
        List {
            Section {
                header
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
            }

            Section {
                let _ = engine.iconsRev
                ForEach(Array(engine.apps.enumerated()), id: \.element.id) { i, app in
                    AppRow(app: app, icon: engine.icon(app.bundleID))
                        .contentShape(Rectangle())
                        .onTapGesture { engine.apps[i].selected.toggle() }
                        .onAppear { engine.computeSize(i) }
                }
            } header: {
                HStack {
                    Text("App 缓存 (\(engine.apps.count))")
                    Spacer()
                    Button("全选") { engine.selectAll(true) }.font(.caption)
                    Button("全不选") { engine.selectAll(false) }.font(.caption)
                }
            }
        }
        .listStyle(.insetGrouped)
        .safeAreaInset(edge: .bottom) { Color.clear.frame(height: 56) }
        .navigationTitle(Brand.name)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button { engine.bootstrap() } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .disabled(engine.busy)
            }
        }
        .alert("清理缓存", isPresented: $confirm) {
            Button("取消", role: .cancel) {}
            Button("清理", role: .destructive) { engine.clear() }
        } message: {
            Text("将删除 \(engine.selectedCount) 个 App 的 Caches 与 tmp，共 \(CacheEngine.fmt(engine.selectedBytes))。不会触碰 Documents 与设置。")
        }
    }

    private var header: some View {
        VStack(spacing: 14) {
            HStack(alignment: .lastTextBaseline) {
                Text(engine.totalBytes > 0 ? CacheEngine.fmt(engine.totalBytes) : "0 B")
                    .font(.system(size: 34, weight: .bold, design: .rounded))
                Text("可清理")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                Spacer()
                if engine.pendingCount > 0 {
                    Text("\(engine.pendingCount) 项待算")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
            }

            HStack(spacing: 10) {
                Button {
                    engine.bootstrap()
                } label: {
                    Label(engine.connected ? "重新扫描" : "连接并扫描", systemImage: "magnifyingglass")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .disabled(engine.busy)

                Button {
                    confirm = true
                } label: {
                    Label("清理 \(engine.selectedCount)", systemImage: "trash")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(engine.busy || engine.selectedCount == 0)
            }

            if engine.busy {
                HStack(spacing: 6) {
                    ProgressView().scaleEffect(0.7)
                    Text(engine.status)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                    Spacer()
                }
            }
        }
        .padding(.vertical, 6)
    }
}

// MARK: - 日志页

struct LogView: View {
    @EnvironmentObject private var engine: CacheEngine

    var body: some View {
        ScrollView {
            Text(engine.log.isEmpty ? "暂无日志。先到「清理」页扫描一次。" : engine.log)
                .font(.system(size: 11, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
        }
        .navigationTitle("日志")
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button("清空") { engine.log = "" }
                    .disabled(engine.log.isEmpty)
            }
        }
    }
}

// MARK: - 关于页

struct AboutView: View {
    private var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "7.0"
    }
    private var build: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"
    }

    var body: some View {
        List {
            Section {
                HStack(spacing: 14) {
                    Image(systemName: "trash.circle.fill")
                        .font(.system(size: 44))
                        .foregroundColor(.blue)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(Brand.name).font(.headline)
                        Text(Brand.sub).font(.caption).foregroundColor(.secondary)
                    }
                }
                .padding(.vertical, 4)
            }

            Section("范围") {
                Label("只删除 Library/Caches 与 tmp 的子项", systemImage: "checkmark.seal")
                Label("不触碰 Documents、Preferences、数据库", systemImage: "lock.shield")
                Label("不做备份、不改系统设置", systemImage: "nosign")
            }

            Section("信息") {
                HStack { Text("版本"); Spacer(); Text("\(version) (\(build))").foregroundColor(.secondary) }
                HStack { Text("漏洞链"); Spacer(); Text("hotd0g").foregroundColor(.secondary) }
                HStack { Text("许可"); Spacer(); Text("GPL-3.0").foregroundColor(.secondary) }
            }

            Section {
                Text("hotd0g — Simon Münch (lostfnm)，iOS 15.0–27.3 RC 沙盒逃逸。本项目仅复用其文件访问能力，并按 GPL-3.0 分发。")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
        .navigationTitle("关于")
    }
}
