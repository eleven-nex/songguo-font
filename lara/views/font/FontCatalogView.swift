//
//  FontCatalogView.swift
//  松果字体：字体库下载页
//
//  自有云端源 + 用户自定义源混排；线路只管自有源。
//  下载串行排队，后台会话继续下载，完成后导入本地字体组。
//

import SwiftUI
import Foundation
import Combine
import CoreText
import UIKit

enum FontCatalogSourceKind: String {
    case cloud
    case custom

    var title: String {
        switch self {
        case .cloud: return "云端"
        case .custom: return "自己添加的源"
        }
    }
}

struct FontCatalogItem: Identifiable {
    let font: fontrepofont
    let repoName: String
    let author: String
    let sourceURL: String
    let kind: FontCatalogSourceKind

    var id: String { sourceURL + "|" + font.downloadKey }
    /// 已下载标识与当前线路无关，切线路不丢已下载状态。
    var cloudKey: String {
        let stableSource = kind == .cloud
            ? CloudLine.primary.rewriteOwnURL(sourceURL)
            : sourceURL
        let stableDownload = kind == .cloud
            ? CloudLine.primary.rewriteOwnURL(font.downloadKey)
            : font.downloadKey
        return stableSource + "|" + stableDownload
    }
}

enum FontDownloadJobState: Equatable {
    case queued
    case downloading(progress: Double?)
    case failed(reason: String)
    case cancelled
}

@MainActor
final class FontCatalogStore: ObservableObject {
    static let shared = FontCatalogStore()

    @Published private(set) var items: [FontCatalogItem] = []
    @Published private(set) var loading = false
    @Published private(set) var loadError: String?
    @Published private(set) var selectedLine: CloudLine = .primary
    @Published private(set) var latencies: [CloudLine: Double] = [:]
    @Published private(set) var measuring = false
    @Published private(set) var jobs: [String: FontDownloadJobState] = [:]
    @Published var completionMessages: [String] = []
    var completionMessage: String? { completionMessages.first }
    @Published private(set) var sourceWarning: String?

    let sourceStore = FontSourceIndexStore()

    private var queue: [FontCatalogItem] = []
    private var processing = false
    private var currentItemID: String?
    private let downloader = FontBackgroundDownloader.shared
    private let pendingMetadataKey = "songguo.fontCatalog.pendingDownloads.v1"

    private init() {
        downloader.onProgress = { [weak self] jobID, progress in
            Task { @MainActor in
                guard let self, self.currentItemID == jobID else { return }
                self.jobs[jobID] = .downloading(progress: progress)
            }
        }
        downloader.onOrphanFinish = { [weak self] jobID, data in
            Task { @MainActor in
                await self?.importOrphanDownload(jobID: jobID, data: data)
                FontBackgroundDownloader.shared.orphanImportFinished()
            }
        }
        Task { @MainActor in
            await recoverPendingDownloads()
        }
    }

    var downloadableCount: Int { items.count }
    var currentLineText: String {
        if measuring { return "正在测速" }
        if let latency = latencies[selectedLine] {
            return "\(selectedLine.title) · \(Int(latency))ms"
        }
        return selectedLine.title
    }

    func refresh(autoMeasure: Bool) async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        if autoMeasure {
            await measureLines()
            if let best = latencies.min(by: { $0.value < $1.value })?.key {
                selectedLine = best
            }
        }
        await sourceStore.refresh(line: selectedLine)
        loadError = sourceStore.loadError

        var entries: [(FontSourceEntry, FontCatalogSourceKind)] =
            sourceStore.sources.map { ($0, .cloud) }
        entries += sourceStore.manualSources.map { ($0, .custom) }

        let line = selectedLine
        let fetched = await withTaskGroup(
            of: ([FontCatalogItem], String?).self
        ) { group in
            for (entry, kind) in entries {
                group.addTask {
                    let urlString = kind == .cloud
                        ? line.rewriteOwnURL(entry.url)
                        : entry.url
                    guard let url = URL(string: urlString) else {
                        return ([], entry.name)
                    }
                    var req = URLRequest(url: url)
                    req.timeoutInterval = 12
                    req.cachePolicy = .reloadIgnoringLocalCacheData
                    guard let (data, response) = try? await URLSession.shared.data(for: req),
                          let http = response as? HTTPURLResponse,
                          http.statusCode == 200,
                          let repo = try? JSONDecoder().decode(fontrepodata.self, from: data)
                    else { return ([], entry.name) }
                    return (repo.fonts.map { font in
                        FontCatalogItem(
                            font: font,
                            repoName: repo.name,
                            author: repo.author,
                            sourceURL: entry.url,
                            kind: kind
                        )
                    }, nil)
                }
            }
            var all: [FontCatalogItem] = []
            var failed: [String] = []
            for await (part, failedName) in group {
                all += part
                if let failedName { failed.append(failedName) }
            }
            return (all, failed)
        }
        // 同一源同一字体去重；每次刷新重新随机排序。
        sourceWarning = fetched.1.isEmpty
            ? nil
            : "这些源暂时拉不到：\(fetched.1.joined(separator: "、"))。"
        var seen = Set<String>()
        items = fetched.0
            .filter { seen.insert($0.id).inserted }
            .shuffled()
        if items.isEmpty, loadError == nil {
            loadError = "字体列表拉取失败，检查网络后重试。"
        }
        laramgr.shared.logmsg(
            "[font-catalog] refresh line=\(selectedLine.rawValue) title=\(selectedLine.title) index=\(selectedLine.indexURL) ownSources=\(sourceStore.sources.count) customSources=\(sourceStore.manualSources.count) items=\(items.count) names=\(items.map { $0.font.name }.joined(separator: ","))")
    }

    func measureLines() async {
        measuring = true
        defer { measuring = false }
        let results = await withTaskGroup(
            of: (CloudLine, Double?).self
        ) { group in
            for line in CloudLine.allCases {
                group.addTask {
                    guard let url = URL(string: line.indexURL) else {
                        return (line, nil)
                    }
                    var req = URLRequest(url: url)
                    req.httpMethod = "GET"
                    req.timeoutInterval = 6
                    req.cachePolicy = .reloadIgnoringLocalCacheData
                    let start = Date()
                    guard let (_, response) = try? await URLSession.shared.data(for: req),
                          let http = response as? HTTPURLResponse,
                          http.statusCode == 200 else {
                        return (line, nil)
                    }
                    return (line, Date().timeIntervalSince(start) * 1000)
                }
            }
            var values: [CloudLine: Double] = [:]
            for await (line, latency) in group {
                if let latency { values[line] = latency }
            }
            return values
        }
        latencies = results
    }

    func selectLine(_ line: CloudLine) async {
        selectedLine = line
        await refresh(autoMeasure: false)
    }

    // MARK: - 下载队列

    func enqueue(_ item: FontCatalogItem) {
        if FontGroupStore.shared.isDownloaded(cloudKey: item.cloudKey) {
            return
        }
        if let state = jobs[item.id] {
            switch state {
            case .queued, .downloading:
                return
            case .failed, .cancelled:
                break
            }
        }
        jobs[item.id] = .queued
        savePendingMetadata(for: item)
        queue.append(item)
        processQueueIfNeeded()
    }

    func cancel(_ item: FontCatalogItem) {
        if currentItemID == item.id {
            downloader.cancel(jobID: item.id)
        } else {
            queue.removeAll { $0.id == item.id }
            jobs[item.id] = .cancelled
            removePendingMetadata(jobID: item.id)
        }
    }

    private func processQueueIfNeeded() {
        guard !processing, !queue.isEmpty else { return }
        processing = true
        Task { @MainActor in
            while !queue.isEmpty {
                let item = queue.removeFirst()
                currentItemID = item.id
                jobs[item.id] = .downloading(progress: nil)
                await download(item)
                currentItemID = nil
            }
            processing = false
        }
    }

    private func download(_ item: FontCatalogItem) async {
        guard let rawURLString = item.font.packageURL ?? item.font.url else {
            jobs[item.id] = .failed(reason: "这个字体没有下载地址。")
            removePendingMetadata(jobID: item.id)
            return
        }
        var candidates = [rawURLString]
        if item.kind == .cloud, selectedLine.isOwnURL(rawURLString) {
            let selected = selectedLine.rewriteOwnURL(rawURLString)
            candidates = [selected]
            let alternate: CloudLine = selectedLine == .primary ? .github : .primary
            let alternateURL = alternate.rewriteOwnURL(rawURLString)
            if alternateURL != selected { candidates.append(alternateURL) }
        }

        var lastReason = "下载失败，检查网络后重试。"
        for candidate in candidates {
            guard let url = URL(string: candidate) else { continue }
            let result = await downloader.download(jobID: item.id, from: url)
            switch result {
            case .success(let data):
                do {
                    if item.font.isPackage {
                        _ = try await FontGroupStore.shared.importZipData(
                            data,
                            destination: nil,
                            fallbackName: item.font.name,
                            replaceConflicts: true,
                            cloudKey: item.cloudKey,
                            author: item.author,
                            directCloudPackage: item.kind == .cloud
                        )
                    } else {
                        let filename = url.lastPathComponent.isEmpty
                            ? item.font.name + ".ttf"
                            : url.lastPathComponent
                        _ = try await FontGroupStore.shared.importDownloadedFont(
                            data: data,
                            filename: filename,
                            displayName: item.font.name,
                            cloudKey: item.cloudKey,
                            author: item.author
                        )
                    }
                    jobs.removeValue(forKey: item.id)
                    removePendingMetadata(jobID: item.id)
                    completionMessages.append(
                        "「\(item.font.name)」已经下载并导入到本地字体。")
                    laramgr.shared.logmsg(
                        "[font-catalog] download ok \(item.font.name) kind=\(item.kind.rawValue)")
                    return
                } catch {
                    let message = (error as? FontPackageError)?.message
                        ?? error.localizedDescription
                    lastReason = "下载完成但导入失败：\(message)"
                    jobs[item.id] = .failed(reason: lastReason)
                    removePendingMetadata(jobID: item.id)
                    return
                }
            case .failure(let reason):
                lastReason = reason
                if reason == "已取消" {
                    jobs[item.id] = .cancelled
                    removePendingMetadata(jobID: item.id)
                    return
                }
                continue
            }
        }
        jobs[item.id] = .failed(reason: lastReason)
        removePendingMetadata(jobID: item.id)
        laramgr.shared.logmsg(
            "[font-catalog] download failed \(item.font.name) reason=\(lastReason)")
    }

    private func recoverPendingDownloads() async {
        let all = UserDefaults.standard.dictionary(forKey: pendingMetadataKey)
            as? [String: [String: String]] ?? [:]
        guard !all.isEmpty else { return }
        let active = await downloader.activeJobIDs()
        for (jobID, meta) in all where !active.contains(jobID) {
            guard let name = meta["name"],
                  let downloadURL = meta["downloadURL"],
                  !downloadURL.isEmpty else { continue }
            let isPackage = meta["isPackage"] == "1"
            let font = fontrepofont(
                name: name,
                url: isPackage ? nil : downloadURL,
                format: nil,
                preview: nil,
                pingfang: nil,
                packageURL: isPackage ? downloadURL : nil
            )
            let item = FontCatalogItem(
                font: font,
                repoName: meta["repoName"] ?? "",
                author: meta["author"] ?? "",
                sourceURL: meta["sourceURL"] ?? "",
                kind: FontCatalogSourceKind(rawValue: meta["kind"] ?? "") ?? .cloud
            )
            // item.id 可能与旧 jobID 不同；以 cloudKey 对齐已下载判断，
            // 旧元数据在新任务入队后清理，避免重复恢复。
            removePendingMetadata(jobID: jobID)
            enqueue(item)
        }
    }

    private func savePendingMetadata(for item: FontCatalogItem) {
        var all = UserDefaults.standard.dictionary(forKey: pendingMetadataKey)
            as? [String: [String: String]] ?? [:]
        all[item.id] = [
            "name": item.font.name,
            "author": item.author,
            "cloudKey": item.cloudKey,
            "isPackage": item.font.isPackage ? "1" : "0",
            "filename": URL(string: item.font.packageURL ?? item.font.url ?? "")?
                .lastPathComponent ?? (item.font.name + ".ttf"),
            "kind": item.kind.rawValue,
            "sourceURL": item.sourceURL,
            "downloadURL": item.font.packageURL ?? item.font.url ?? "",
            "repoName": item.repoName
        ]
        UserDefaults.standard.set(all, forKey: pendingMetadataKey)
    }

    private func removePendingMetadata(jobID: String) {
        var all = UserDefaults.standard.dictionary(forKey: pendingMetadataKey)
            as? [String: [String: String]] ?? [:]
        all.removeValue(forKey: jobID)
        UserDefaults.standard.set(all, forKey: pendingMetadataKey)
    }

    /// App 被系统回收后后台下载完成：按保存的元数据导入本地组。
    private func importOrphanDownload(jobID: String, data: Data) async {
        let all = UserDefaults.standard.dictionary(forKey: pendingMetadataKey)
            as? [String: [String: String]] ?? [:]
        guard let meta = all[jobID],
              let name = meta["name"],
              let cloudKey = meta["cloudKey"] else { return }
        do {
            if meta["isPackage"] == "1" {
                _ = try await FontGroupStore.shared.importZipData(
                    data,
                    destination: nil,
                    fallbackName: name,
                    replaceConflicts: true,
                    cloudKey: cloudKey,
                    author: meta["author"],
                    directCloudPackage: meta["kind"] == FontCatalogSourceKind.cloud.rawValue
                )
            } else {
                _ = try await FontGroupStore.shared.importDownloadedFont(
                    data: data,
                    filename: meta["filename"] ?? (name + ".ttf"),
                    displayName: name,
                    cloudKey: cloudKey,
                    author: meta["author"] ?? ""
                )
            }
            completionMessages.append("「\(name)」已经下载并导入到本地字体。")
            jobs.removeValue(forKey: jobID)
        } catch {
            jobs[jobID] = .failed(
                reason: "后台下载完成但导入失败：\(error.localizedDescription)")
        }
        removePendingMetadata(jobID: jobID)
    }
}

/// 后台下载会话：切页面、切到后台都继续；进度回队列状态。
final class FontBackgroundDownloader: NSObject, URLSessionDownloadDelegate {
    static let shared = FontBackgroundDownloader()

    var onProgress: ((String, Double) -> Void)?
    var onOrphanFinish: ((String, Data) -> Void)?
    var backgroundCompletionHandler: (() -> Void)?

    private var session: URLSession!
    private var continuations: [String: CheckedContinuation<Result<Data, String>, Never>] = [:]
    private var tasks: [String: URLSessionDownloadTask] = [:]
    private var orphanImportsInFlight = 0
    private let lock = NSLock()

    private override init() {
        super.init()
        let config = URLSessionConfiguration.background(
            withIdentifier: "com.songguo.font.downloads")
        config.isDiscretionary = false
        config.sessionSendsLaunchEvents = true
        config.timeoutIntervalForResource = 30 * 60
        session = URLSession(configuration: config,
                             delegate: self,
                             delegateQueue: nil)
    }

    func download(jobID: String, from url: URL) async -> Result<Data, String> {
        await withCheckedContinuation { continuation in
            lock.lock()
            continuations[jobID] = continuation
            let task = session.downloadTask(with: url)
            task.taskDescription = jobID
            tasks[jobID] = task
            lock.unlock()
            task.resume()
        }
    }

    func activeJobIDs() async -> Set<String> {
        await withCheckedContinuation { continuation in
            session.getAllTasks { tasks in
                continuation.resume(
                    returning: Set(tasks.compactMap(\.taskDescription)))
            }
        }
    }

    func cancel(jobID: String) {
        lock.lock()
        let task = tasks[jobID]
        lock.unlock()
        task?.cancel()
    }

    private func finish(jobID: String, result: Result<Data, String>) {
        lock.lock()
        let continuation = continuations.removeValue(forKey: jobID)
        tasks.removeValue(forKey: jobID)
        lock.unlock()
        if let continuation {
            continuation.resume(returning: result)
        } else if case .success(let data) = result {
            lock.lock()
            orphanImportsInFlight += 1
            lock.unlock()
            onOrphanFinish?(jobID, data)
        }
    }

    func orphanImportFinished() {
        lock.lock()
        orphanImportsInFlight = max(0, orphanImportsInFlight - 1)
        let shouldFinish = orphanImportsInFlight == 0
            && backgroundCompletionHandler != nil
        lock.unlock()
        if shouldFinish {
            DispatchQueue.main.async { [weak self] in
                self?.backgroundCompletionHandler?()
                self?.backgroundCompletionHandler = nil
            }
        }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        lock.lock()
        let shouldFinish = orphanImportsInFlight == 0
        lock.unlock()
        guard shouldFinish else { return }
        DispatchQueue.main.async { [weak self] in
            self?.backgroundCompletionHandler?()
            self?.backgroundCompletionHandler = nil
        }
    }

    func urlSession(_ session: URLSession,
                    downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        guard let jobID = downloadTask.taskDescription,
              totalBytesExpectedToWrite > 0 else { return }
        onProgress?(jobID,
                    Double(totalBytesWritten) / Double(totalBytesExpectedToWrite))
    }

    func urlSession(_ session: URLSession,
                    downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        guard let jobID = downloadTask.taskDescription else { return }
        if let http = downloadTask.response as? HTTPURLResponse,
           http.statusCode != 200 {
            finish(jobID: jobID,
                   result: .failure("服务器返回 \(http.statusCode)，稍后重试。"))
            return
        }
        do {
            let data = try Data(contentsOf: location)
            guard !data.isEmpty else {
                finish(jobID: jobID, result: .failure("下载文件为空，重新下载再试。"))
                return
            }
            finish(jobID: jobID, result: .success(data))
        } catch {
            finish(jobID: jobID,
                   result: .failure("下载文件保存失败：\(error.localizedDescription)"))
        }
    }

    func urlSession(_ session: URLSession,
                    task: URLSessionTask,
                    didCompleteWithError error: Error?) {
        guard let error, let jobID = task.taskDescription else { return }
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain,
           nsError.code == NSURLErrorCancelled {
            finish(jobID: jobID, result: .failure("已取消"))
        } else {
            finish(jobID: jobID,
                   result: .failure("下载失败：\(error.localizedDescription)"))
        }
    }
}

struct FontCatalogView: View {
    @ObservedObject var mgr: laramgr
    @ObservedObject private var store = FontCatalogStore.shared
    @ObservedObject private var groupStore = FontGroupStore.shared

    @State private var searchText = ""
    @State private var filter: FontCatalogSourceKind?
    @State private var visibleCount = 15
    @State private var showLinePicker = false
    @State private var showSourceManager = false

    private var filteredItems: [FontCatalogItem] {
        store.items.filter { item in
            if let filter, item.kind != filter { return false }
            if searchText.trimmingCharacters(in: .whitespaces).isEmpty {
                return true
            }
            return item.font.name.localizedCaseInsensitiveContains(searchText)
        }
    }

    private var catalogFooterText: String {
        var text: String = "共 \(filteredItems.count) 个字体组，当前\(store.currentLineText)。"
        if store.selectedLine == .primary {
            text += "服务器列表如与最新字体不一致，右上角切换云端线路到 GitHub 数据仓。"
        }
        text += "下载完成后自动导入本地字体。"
        if let warning: String = store.sourceWarning {
            text += " " + warning
        }
        return text
    }

    var body: some View { catalogBodyStage4 }

    private var catalogBodyStage1: AnyView {
        AnyView(
        List {
            Section {
                HStack(spacing: 10) {
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass")
                            .foregroundColor(.primary.opacity(0.55))
                        TextField("搜索字体组名字", text: $searchText)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                    Menu {
                        Button {
                            filter = nil
                            visibleCount = 15
                        } label: {
                            Label("全部", systemImage: filter == nil ? "checkmark" : "line.3.horizontal.decrease.circle")
                        }
                        Button {
                            filter = .cloud
                            visibleCount = 15
                        } label: {
                            Label("云端", systemImage: filter == .cloud ? "checkmark" : "cloud")
                        }
                        Button {
                            filter = .custom
                            visibleCount = 15
                        } label: {
                            Label("自己添加的源", systemImage: filter == .custom ? "checkmark" : "person.crop.circle")
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text(filter?.title ?? "全部")
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.caption)
                        }
                        .font(.subheadline)
                    }
                }
            }

            if store.loading, store.items.isEmpty {
                Section {
                    HStack {
                        Text("正在加载字体…")
                        Spacer()
                        ProgressView()
                    }
                }
            } else if filteredItems.isEmpty {
                Section {
                    Text(store.loadError ?? "没有找到字体。")
                        .foregroundColor(.primary.opacity(0.72))
                    Button {
                        Task { await store.refresh(autoMeasure: true) }
                    } label: {
                        Label("重新加载", systemImage: "arrow.clockwise")
                    }
                }
            } else {
                Section {
                    ForEach(Array(filteredItems.prefix(visibleCount))) { item in
                        FontCatalogRow(item: item)
                    }
                    if visibleCount < filteredItems.count {
                        Button {
                            visibleCount += 15
                        } label: {
                            HStack {
                                Spacer()
                                Text("加载更多")
                                Spacer()
                            }
                        }
                    }
                } footer: {
                    Text(catalogFooterText)
                }
            }

            Section {
                Color.clear.frame(height: 80)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }
        }
        )
    }

    private var catalogBodyStage2: AnyView {
        AnyView(
            catalogBodyStage1
        .safeAreaInset(edge: .bottom) { Color.clear.frame(height: 96) }
        .navigationTitle("字体库")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Menu {
                    Button {
                        showLinePicker = true
                        Task { await store.measureLines() }
                    } label: {
                        Label("切换云端线路", systemImage: "arrow.triangle.branch")
                    }
                    Button {
                        showSourceManager = true
                    } label: {
                        Label("自定义源管理", systemImage: "link")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
            }
        }
        )
    }

    private var catalogBodyStage3: AnyView {
        AnyView(
            catalogBodyStage2
        .refreshable {
            visibleCount = 15
            await store.refresh(autoMeasure: true)
        }
        .task {
            visibleCount = 15
            await store.refresh(autoMeasure: true)
        }
        .onChange(of: searchText) { _ in visibleCount = 15 }
        .sheet(isPresented: $showLinePicker) {
            CloudLinePickerView(store: store)
        }
        .sheet(isPresented: $showSourceManager) {
            CustomSourceManagerView(store: store)
        }
        )
    }

    private var catalogBodyStage4: AnyView {
        AnyView(
            catalogBodyStage3
        .alert("下载完成", isPresented: Binding(
            get: { !store.completionMessages.isEmpty },
            set: { if !$0, !store.completionMessages.isEmpty {
                store.completionMessages.removeFirst()
            } }
        )) {
            Button("知道了", role: .cancel) {
                if !store.completionMessages.isEmpty {
                    store.completionMessages.removeFirst()
                }
            }
        } message: {
            Text(store.completionMessage ?? "")
        }
        )
    }

}

private struct FontCatalogRow: View {
    let item: FontCatalogItem
    @ObservedObject private var store = FontCatalogStore.shared
    @ObservedObject private var groupStore = FontGroupStore.shared
    @State private var previewFont: Font?
    @State private var sampleFont: Font?

    private var downloaded: Bool {
        groupStore.isDownloaded(cloudKey: item.cloudKey)
    }

    private var job: FontDownloadJobState? { store.jobs[item.id] }

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(item.font.name)
                        .font(previewFont ?? .system(size: 17))
                        .lineLimit(1)
                    FontBadge(text: item.kind.title,
                              color: item.kind == .cloud ? .blue : .purple)
                    FontBadge(text: item.author, color: .green)
                }
                if let sampleFont {
                    Text("松果字体全局预览 Aa 123")
                        .font(sampleFont)
                        .foregroundColor(.primary.opacity(0.72))
                        .lineLimit(1)
                }
                switch job {
                case .queued:
                    Text("等待下载")
                        .font(.footnote)
                        .foregroundColor(.primary.opacity(0.72))
                case .downloading(let progress):
                    if let progress {
                        ProgressView(value: progress)
                            .frame(maxWidth: 170)
                        Text("下载中 \(Int(progress * 100))%")
                            .font(.footnote)
                            .foregroundColor(.primary.opacity(0.72))
                            .monospacedDigit()
                    } else {
                        HStack(spacing: 6) {
                            ProgressView().scaleEffect(0.8)
                            Text("下载中…")
                                .font(.footnote)
                                .foregroundColor(.primary.opacity(0.72))
                        }
                    }
                case .failed(let reason):
                    Text(reason)
                        .font(.footnote)
                        .foregroundColor(.red)
                case .cancelled:
                    Text("已取消")
                        .font(.footnote)
                        .foregroundColor(.primary.opacity(0.72))
                case nil:
                    if downloaded {
                        Label("已下载", systemImage: "checkmark.circle.fill")
                            .font(.footnote)
                            .foregroundColor(.green)
                    }
                }
            }
            Spacer()
            actionButton
        }
        .padding(.vertical, 2)
        .task { await loadPreview() }
    }

    @ViewBuilder
    private var actionButton: some View {
        if downloaded {
            Text("已下载")
                .font(.subheadline)
                .foregroundColor(.primary.opacity(0.55))
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(Color.secondary.opacity(0.12))
                .clipShape(Capsule())
        } else {
            switch job {
            case .queued, .downloading:
                Button(role: .destructive) {
                    store.cancel(item)
                } label: {
                    Text("取消")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            case .failed, .cancelled:
                Button {
                    store.enqueue(item)
                } label: {
                    Text("重试")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            case nil:
                Button {
                    store.enqueue(item)
                } label: {
                    Text("下载")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
    }

    @MainActor
    private func loadPreview() async {
        guard previewFont == nil,
              let preview = item.font.preview,
              let remote = URL(string: preview) else { return }
        let fm = FileManager.default
        let dir = fm.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("FontPreviews", isDirectory: true)
        let safeName = item.id.unicodeScalars.map {
            CharacterSet.alphanumerics.contains($0) ? Character($0) : "_"
        }
        let local = dir.appendingPathComponent(
            String(safeName) + "-" + remote.lastPathComponent)
        if !fm.fileExists(atPath: local.path) {
            var candidates = [preview]
            if item.kind == .cloud, store.selectedLine.isOwnURL(preview) {
                candidates = [store.selectedLine.rewriteOwnURL(preview)]
            }
            var data: Data?
            for candidate in candidates {
                guard let url = URL(string: candidate) else { continue }
                var req = URLRequest(url: url)
                req.timeoutInterval = 10
                if let (body, response) = try? await URLSession.shared.data(for: req),
                   let http = response as? HTTPURLResponse,
                   http.statusCode == 200,
                   body.count > 1024,
                   body.count < 2 * 1024 * 1024 {
                    data = body
                    break
                }
            }
            guard let data else { return }
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            guard (try? data.write(to: local, options: .atomic)) != nil else {
                return
            }
        }
        previewFont = catalogPreviewFont(path: local.path, size: 17)
        sampleFont = catalogPreviewFont(path: local.path, size: 15)
    }
}

private func catalogPreviewFont(path: String, size: CGFloat) -> Font {
    let url = URL(fileURLWithPath: path)
    if let data = try? Data(contentsOf: url) as CFData,
       let provider = CGDataProvider(data: data),
       let cgFont = CGFont(provider) {
        let ctFont = CTFontCreateWithGraphicsFont(cgFont, size, nil, nil)
        return Font(ctFont as UIFont)
    }
    return .system(size: size)
}

private struct CloudLinePickerView: View {
    @ObservedObject var store: FontCatalogStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(CloudLine.allCases) { line in
                        Button {
                            Task {
                                await store.selectLine(line)
                                dismiss()
                            }
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(line.title)
                                        .foregroundColor(.primary)
                                    Text(latencyText(line))
                                        .font(.footnote)
                                        .foregroundColor(.primary.opacity(0.72))
                                }
                                Spacer()
                                if store.selectedLine == line {
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundColor(.blue)
                                }
                            }
                        }
                    }
                } footer: {
                    Text("线路只管松果自有源，不管自己添加的源。手动选线只管本次，下次进字体库重新自动测速。")
                }
            }
            .navigationTitle("切换云端线路")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        Task { await store.measureLines() }
                    } label: {
                        if store.measuring {
                            ProgressView()
                        } else {
                            Label("重新测速", systemImage: "speedometer")
                        }
                    }
                    .disabled(store.measuring)
                }
            }
        }
    }

    private func latencyText(_ line: CloudLine) -> String {
        if store.measuring { return "测速中…" }
        if let latency = store.latencies[line] {
            return "延迟 \(Int(latency))ms"
        }
        return "暂未测到延迟"
    }
}

private struct CustomSourceManagerView: View {
    @ObservedObject var store: FontCatalogStore
    @ObservedObject private var sourceStore = FontCatalogStore.shared.sourceStore
    @Environment(\.dismiss) private var dismiss
    @State private var editingEntry: FontSourceEntry?
    @State private var adding = false
    @State private var linkText = ""
    @State private var message: String?
    @State private var deletingEntry: FontSourceEntry?

    var body: some View {
        NavigationStack { sourceManagerStage4 }
    }

    private var sourceManagerStage1: AnyView {
        AnyView(
            List {
                if sourceStore.manualSources.isEmpty {
                    Section {
                        Text("还没有自己添加的源。点右上角加号，粘贴链接添加。")
                            .foregroundColor(.primary.opacity(0.72))
                    }
                } else {
                    Section {
                        ForEach(sourceStore.manualSources) { entry in
                            HStack(spacing: 10) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(entry.name).font(.headline)
                                    Text(entry.author)
                                        .font(.footnote)
                                        .foregroundColor(.primary.opacity(0.72))
                                    Text(entry.url)
                                        .font(.caption)
                                        .foregroundColor(.primary.opacity(0.55))
                                        .lineLimit(1)
                                }
                                Spacer()
                                Button {
                                    editingEntry = entry
                                    linkText = entry.url
                                } label: {
                                    Label("编辑", systemImage: "pencil")
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                Button(role: .destructive) {
                                    deletingEntry = entry
                                } label: {
                                    Label("删除", systemImage: "trash")
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                        }
                    }
                }
            }
        )
    }

    private var sourceManagerStage2: AnyView {
        AnyView(
            sourceManagerStage1
            .navigationTitle("自定义源管理")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        adding = true
                        linkText = ""
                    } label: {
                        Image(systemName: "plus")
                    }
                }
            }
        )
    }

    private var sourceManagerStage3: AnyView {
        AnyView(
            sourceManagerStage2
            .alert("添加自定义源", isPresented: $adding) {
                TextField("粘贴 sources.json 或 fonts.json 链接", text: $linkText)
                    .textInputAutocapitalization(.never)
                    .keyboardType(.URL)
                    .autocorrectionDisabled()
                Button("添加") {
                    let target = linkText
                    Task {
                        message = await store.sourceStore.addManual(
                            urlString: target)
                        await store.refresh(autoMeasure: false)
                    }
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("只支持粘贴链接。")
            }
            .alert("编辑自定义源", isPresented: Binding(
                get: { editingEntry != nil },
                set: { if !$0 { editingEntry = nil } }
            )) {
                TextField("粘贴新链接", text: $linkText)
                    .textInputAutocapitalization(.never)
                    .keyboardType(.URL)
                    .autocorrectionDisabled()
                Button("保存") {
                    guard let entry = editingEntry else { return }
                    let target = linkText
                    editingEntry = nil
                    Task {
                        message = await store.sourceStore.updateManual(
                            entry, urlString: target)
                        await store.refresh(autoMeasure: false)
                    }
                }
                Button("取消", role: .cancel) { editingEntry = nil }
            }
        )
    }

    private var sourceManagerStage4: AnyView {
        AnyView(
            sourceManagerStage3
            .confirmationDialog(
                "删除这个自定义源？",
                isPresented: Binding(
                    get: { deletingEntry != nil },
                    set: { if !$0 { deletingEntry = nil } }
                ),
                titleVisibility: .visible
            ) {
                Button("删除", role: .destructive) {
                    if let entry = deletingEntry {
                        store.sourceStore.removeManual(entry)
                        deletingEntry = nil
                        Task { await store.refresh(autoMeasure: false) }
                    }
                }
                Button("取消", role: .cancel) { deletingEntry = nil }
            } message: {
                Text("只删除源，不删除已经下载到本地的字体组。")
            }
            .alert("提示", isPresented: Binding(
                get: { message != nil },
                set: { if !$0 { message = nil } }
            )) {
                Button("好", role: .cancel) { message = nil }
            } message: {
                Text(message ?? "")
            }
        )
    }

}
