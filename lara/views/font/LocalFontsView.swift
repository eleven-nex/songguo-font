//
//  LocalFontsView.swift
//  松果字体：本地字体组列表、详情、预览与导入
//

import SwiftUI
import Foundation
import CoreText
import UIKit
import UniformTypeIdentifiers

struct LocalFontsView: View {
    @ObservedObject var mgr: laramgr
    let goInit: () -> Void

    @ObservedObject private var store = FontGroupStore.shared
    @State private var detailGroupID: String?
    @State private var previewGroupID: String?
    @State private var message: String?
    @State private var pendingOutcome: FontApplyOutcome?
    @State private var showNotInitialized = false
    @State private var applying = false

    @State private var showImporter = false
    @State private var importKind: ImportKind = .fonts
    @State private var pendingDestinationGroupID: String?
    @State private var pendingItems: [FontImportItem] = []
    @State private var pendingZipData: Data?
    @State private var pendingZipName = ""
    @State private var showDestinationPicker = false
    @State private var newGroupName = ""
    @State private var destinationGroupID: String?
    @State private var conflictNames: [String] = []
    @State private var importing = false

    @State private var creatingGroup = false
    @State private var createGroupName = ""
    @State private var renamingGroup: FontGroup?
    @State private var renameText = ""
    @State private var deletingGroup: FontGroup?
    @State private var categoryPicker: CategoryPickerRequest?
    @State private var pendingWholeGroupID: String?

    private enum ImportKind {
        case fonts
        case zip
    }

    private struct CategoryPickerRequest: Identifiable {
        let id = UUID()
        let groupID: String
        let category: FontFileCategory
    }

    var body: some View { localBodyStage4 }

    private var localBodyStage1: AnyView {
        AnyView(
        List {
            if store.groups.isEmpty {
                Section {
                    Text("还没有本地字体组。点右上角菜单导入字体包或本地字体，也可以新建字体组。")
                        .foregroundColor(.primary.opacity(0.72))
                }
            } else {
                Section {
                    ForEach(store.groups) { group in
                        groupRow(group)
                    }
                } footer: {
                    Text("点字体组看详情；点 a 大预览；点应用可整组应用或只应用某一类。")
                }
            }

            Section {
                Color.clear.frame(height: 80)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }
        }
        .safeAreaInset(edge: .bottom) { Color.clear.frame(height: 96) }
        .navigationTitle("本地字体")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Menu {
                    Button {
                        startImport(kind: .zip, destinationGroupID: nil)
                    } label: {
                        Label("导入字体包", systemImage: "archivebox")
                    }
                    Button {
                        startImport(kind: .fonts, destinationGroupID: nil)
                    } label: {
                        Label("导入本地字体", systemImage: "doc.badge.plus")
                    }
                    Button {
                        createGroupName = ""
                        creatingGroup = true
                    } label: {
                        Label("新建字体组", systemImage: "folder.badge.plus")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
            }
        }
        )
    }

    private var localBodyStage2: AnyView {
        AnyView(
            localBodyStage1
        .overlay {
            if importing {
                VStack(spacing: 10) {
                    ProgressView()
                    Text("正在导入并处理字体…")
                        .font(.subheadline)
                }
                .padding(20)
                .background(.regularMaterial)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
        }
        .sheet(item: Binding(
            get: { detailGroupID.flatMap { store.group(id: $0) } },
            set: { detailGroupID = $0?.id }
        )) { group in
            FontGroupDetailView(
                groupID: group.id,
                mgr: mgr,
                goInit: goInit
            )
        }
        .sheet(item: Binding(
            get: { previewGroupID.flatMap { store.group(id: $0) } },
            set: { previewGroupID = $0?.id }
        )) { group in
            FontGroupPreviewView(group: group)
        }
        .fileImporter(
            isPresented: $showImporter,
            allowedContentTypes: importKind == .zip
                ? [.zip]
                : [UTType.font,
                   UTType(filenameExtension: "ttf") ?? .data,
                   UTType(filenameExtension: "otf") ?? .data,
                   UTType(filenameExtension: "ttc") ?? .data],
            allowsMultipleSelection: importKind == .fonts
        ) { result in
            handlePickedFiles(result)
        }
        .sheet(isPresented: $showDestinationPicker) {
            destinationPicker
        }
        )
    }

    private var localBodyStage3: AnyView {
        AnyView(
            localBodyStage2
        .alert("同名文件已存在", isPresented: Binding(
            get: { !conflictNames.isEmpty },
            set: { if !$0 { conflictNames = [] } }
        )) {
            Button("替换旧文件", role: .destructive) {
                let names = conflictNames
                conflictNames = []
                _ = names
                performPendingImport(replaceConflicts: true)
            }
            Button("取消", role: .cancel) {
                conflictNames = []
                clearPendingImport()
            }
        } message: {
            Text("组里已有同名文件：\(conflictNames.joined(separator: "、"))。替换后旧文件会被新文件顶替。")
        }
        .alert("新建字体组", isPresented: $creatingGroup) {
            TextField("字体组名字", text: $createGroupName)
            Button("新建") {
                let group = store.createGroup(name: createGroupName)
                detailGroupID = group.id
            }
            Button("取消", role: .cancel) {}
        }
        .alert("重命名字体组", isPresented: Binding(
            get: { renamingGroup != nil },
            set: { if !$0 { renamingGroup = nil } }
        )) {
            TextField("字体组名字", text: $renameText)
            Button("保存") {
                if let group = renamingGroup {
                    store.rename(groupID: group.id, name: renameText)
                }
                renamingGroup = nil
            }
            Button("取消", role: .cancel) { renamingGroup = nil }
        }
        .confirmationDialog(
            "删除字体组？",
            isPresented: Binding(
                get: { deletingGroup != nil },
                set: { if !$0 { deletingGroup = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("删除字体组", role: .destructive) {
                if let group = deletingGroup {
                    store.delete(groupID: group.id)
                    message = "已删除「\(group.name)」字体组。"
                }
                deletingGroup = nil
            }
            Button("取消", role: .cancel) { deletingGroup = nil }
        } message: {
            Text("只删除本地这组文件，不会恢复系统原字体。正在使用的字体仍继续生效；想换回原样，请另外点“恢复原字体”。")
        }
        )
    }

    private var localBodyStage4: AnyView {
        AnyView(
            localBodyStage3
        .confirmationDialog(
            categoryPicker.map { "选择\($0.category.title)字体" } ?? "选择字体",
            isPresented: Binding(
                get: { categoryPicker != nil },
                set: { if !$0 { categoryPicker = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let request = categoryPicker,
               let group = store.group(id: request.groupID) {
                ForEach(group.files(in: request.category)) { file in
                    Button(file.sourceName.map { "\(file.filename)（\($0)）" }
                           ?? file.filename) {
                        store.setSelected(groupID: group.id,
                                          fileID: file.id,
                                          selected: true)
                        categoryPicker = nil
                        if pendingWholeGroupID == group.id {
                            pendingWholeGroupID = nil
                            if let refreshed = store.group(id: group.id) {
                                apply(group: refreshed, category: nil)
                            }
                        } else {
                            apply(group: group, category: request.category)
                        }
                    }
                }
            }
            Button("取消", role: .cancel) { categoryPicker = nil }
        } message: {
            Text("系统只有一个对应位置，只能选一个应用。")
        }
        .alert("还没初始化", isPresented: $showNotInitialized) {
            Button("去初始化") { goInit() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("先到「初始化」页一键初始化，成功后再回来应用字体。")
        }
        .alert("应用结果", isPresented: Binding(
            get: { pendingOutcome != nil },
            set: { if !$0 { pendingOutcome = nil } }
        )) {
            if pendingOutcome?.shouldPromptRespring == true {
                Button("注销") {
                    pendingOutcome = nil
                    mgr.respring()
                }
                Button("稍后", role: .cancel) { pendingOutcome = nil }
            } else {
                Button("知道了", role: .cancel) { pendingOutcome = nil }
            }
        } message: {
            Text(pendingOutcome?.message ?? "")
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


    // MARK: - 列表行

    @ViewBuilder
    private func groupRow(_ group: FontGroup) -> some View {
        HStack(spacing: 8) {
            Button {
                detailGroupID = group.id
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(group.name)
                            .font(groupPreviewFont(group: group, size: 17))
                            .foregroundColor(.primary)
                            .lineLimit(1)
                        if store.isGroupCurrent(group) {
                            FontBadge(text: "正在使用", color: .blue)
                        }
                    }
                    Text("\(group.visibleFiles.count) 个字体文件 · \(statusText(group))")
                        .font(.footnote)
                        .foregroundColor(.primary.opacity(0.72))
                        .lineLimit(1)
                        .minimumScaleFactor(0.82)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button {
                previewGroupID = group.id
            } label: {
                Text("a")
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(.blue)
                    .frame(width: 36, height: 36)
                    .background(Color.secondary.opacity(0.12))
                    .clipShape(Circle())
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("预览")

            Menu {
                Button {
                    startImport(kind: .fonts, destinationGroupID: group.id)
                } label: {
                    Label("添加字体", systemImage: "doc.badge.plus")
                }
                Button {
                    detailGroupID = group.id
                } label: {
                    Label("字体详情", systemImage: "list.bullet.rectangle")
                }
                Button {
                    renamingGroup = group
                    renameText = group.name
                } label: {
                    Label("重命名", systemImage: "pencil")
                }
                Button(role: .destructive) {
                    deletingGroup = group
                } label: {
                    Label("删除字体组", systemImage: "trash")
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(.blue)
                    .frame(width: 36, height: 36)
                    .background(Color.secondary.opacity(0.12))
                    .clipShape(Circle())
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Menu {
                Button {
                    apply(group: group, category: nil)
                } label: {
                    Label("应用字体组", systemImage: "checkmark.circle")
                }
                ForEach(FontFileCategory.menuCategories.filter {
                    !group.files(in: $0).isEmpty
                }) { category in
                    Button {
                        apply(group: group, category: category)
                    } label: {
                        Label("应用\(category.title)", systemImage: "textformat")
                    }
                }
            } label: {
                Group {
                    if applying {
                        ProgressView().scaleEffect(0.8)
                    } else {
                        Text("应用")
                            .font(.subheadline.weight(.semibold))
                    }
                }
                .foregroundColor(.white)
                .padding(.horizontal, 14)
                .frame(height: 36)
                .background(Color.blue)
                .clipShape(Capsule())
                .frame(height: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(applying || group.visibleFiles.isEmpty)
        }
        .padding(.vertical, 2)
    }

    private func statusText(_ group: FontGroup) -> String {
        if store.isGroupCurrent(group) { return "正在使用" }
        let categories = FontFileCategory.menuCategories.filter {
            !group.files(in: $0).isEmpty
        }
        if categories.isEmpty { return "暂无可应用字体" }
        return categories.map(\.title).joined(separator: "、")
    }

    // MARK: - 应用

    private func apply(group: FontGroup, category: FontFileCategory?) {
        guard mgr.dsready && mgr.vfsready && mgr.sbxready else {
            showNotInitialized = true
            return
        }
        if category == nil {
            for menuCategory in FontFileCategory.menuCategories {
                let files = group.files(in: menuCategory)
                if files.count > 1,
                   group.selectedFile(in: menuCategory) == nil {
                    pendingWholeGroupID = group.id
                    categoryPicker = CategoryPickerRequest(
                        groupID: group.id, category: menuCategory)
                    return
                }
                if files.count == 1,
                   group.selectedFile(in: menuCategory) == nil,
                   let only = files.first {
                    store.setSelected(groupID: group.id,
                                      fileID: only.id,
                                      selected: true)
                }
            }
        }
        if let category {
            let files = group.files(in: category)
            if group.selectedFile(in: category) == nil {
                if files.count > 1 {
                    categoryPicker = CategoryPickerRequest(
                        groupID: group.id, category: category)
                    return
                }
                if let only = files.first {
                    store.setSelected(groupID: group.id,
                                      fileID: only.id,
                                      selected: true)
                }
            }
        }
        applying = true
        Task { @MainActor in
            await Task.yield()
            let outcome = store.apply(groupID: group.id,
                                      category: category,
                                      mgr: mgr)
            applying = false
            if outcome.ok, !outcome.shouldPromptRespring {
                mgr.respring()
            } else {
                pendingOutcome = outcome
            }
        }
    }

    // MARK: - 导入

    private func startImport(kind: ImportKind, destinationGroupID: String?) {
        importKind = kind
        pendingDestinationGroupID = destinationGroupID
        showImporter = true
    }

    private func handlePickedFiles(_ result: Result<[URL], Error>) {
        guard case .success(let urls) = result, !urls.isEmpty else { return }
        do {
            if importKind == .zip {
                let url = urls[0]
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                pendingZipData = try Data(contentsOf: url)
                pendingZipName = url.deletingPathExtension().lastPathComponent
                pendingItems = []
            } else {
                pendingZipData = nil
                pendingItems = try urls.map { url in
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    return FontImportItem(filename: url.lastPathComponent,
                                          data: try Data(contentsOf: url))
                }
            }
        } catch {
            message = "文件读不了，重新选择再试。"
            return
        }

        if let pendingDestinationGroupID {
            destinationGroupID = pendingDestinationGroupID
            beginImportWithConflictCheck()
        } else {
            newGroupName = defaultImportGroupName()
            destinationGroupID = nil
            showDestinationPicker = true
        }
    }

    private func defaultImportGroupName() -> String {
        if importKind == .zip { return pendingZipName }
        if let first = pendingItems.first {
            return (first.filename as NSString).deletingPathExtension
        }
        return "未命名字体组"
    }

    private var destinationPicker: some View {
        NavigationStack {
            List {
                Section("新建字体组") {
                    TextField("字体组名字", text: $newGroupName)
                    Button {
                        destinationGroupID = nil
                        showDestinationPicker = false
                        beginImportWithConflictCheck()
                    } label: {
                        Label("新建并导入", systemImage: "folder.badge.plus")
                    }
                }
                if !store.groups.isEmpty {
                    Section("加入已有字体组") {
                        ForEach(store.groups) { group in
                            Button {
                                destinationGroupID = group.id
                                showDestinationPicker = false
                                beginImportWithConflictCheck()
                            } label: {
                                HStack {
                                    Text(group.name)
                                        .foregroundColor(.primary)
                                    Spacer()
                                    Text("\(group.visibleFiles.count) 个文件")
                                        .font(.footnote)
                                        .foregroundColor(.primary.opacity(0.72))
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("导入到哪里")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        showDestinationPicker = false
                        clearPendingImport()
                    }
                }
            }
        }
    }

    private func beginImportWithConflictCheck() {
        if let destinationGroupID {
            let conflicts: [String]
            if importKind == .fonts {
                conflicts = store.conflicts(
                    items: pendingItems,
                    destination: .existingGroup(id: destinationGroupID))
            } else if let pendingZipData,
                      let entries = try? ZipReader.entries(pendingZipData) {
                let items = entries.keys
                    .filter {
                        ["ttf", "otf", "ttc"].contains(
                            ($0 as NSString).pathExtension.lowercased())
                            && $0 != "preview.ttf"
                    }
                    .map { FontImportItem(filename: $0, data: Data()) }
                conflicts = store.conflicts(
                    items: items,
                    destination: .existingGroup(id: destinationGroupID))
            } else {
                conflicts = []
            }
            if !conflicts.isEmpty {
                conflictNames = conflicts
                return
            }
        }
        performPendingImport(replaceConflicts: false)
    }

    private func performPendingImport(replaceConflicts: Bool) {
        let destination: FontImportDestination
        if let destinationGroupID {
            destination = .existingGroup(id: destinationGroupID)
        } else {
            destination = .newGroup(name: newGroupName)
        }
        importing = true
        Task { @MainActor in
            do {
                let group: FontGroup
                if importKind == .zip {
                    guard let pendingZipData else {
                        throw FontPackageError(message: "字体包文件不见了，重新选择再试。")
                    }
                    group = try await store.importZipData(
                        pendingZipData,
                        destination: destination,
                        fallbackName: pendingZipName,
                        replaceConflicts: replaceConflicts
                    )
                } else {
                    group = try await store.importItems(
                        pendingItems,
                        destination: destination,
                        replaceConflicts: replaceConflicts
                    )
                }
                importing = false
                clearPendingImport()
                detailGroupID = group.id
            } catch {
                importing = false
                let errorMessage = (error as? FontPackageError)?.message
                    ?? "导入失败：\(error.localizedDescription)"
                if errorMessage.hasPrefix("CONFLICT:") {
                    conflictNames = errorMessage
                        .dropFirst("CONFLICT:".count)
                        .split(separator: "、")
                        .map(String.init)
                } else {
                    clearPendingImport()
                    message = errorMessage
                }
            }
        }
    }

    private func clearPendingImport() {
        pendingItems = []
        pendingZipData = nil
        pendingZipName = ""
        pendingDestinationGroupID = nil
        destinationGroupID = nil
    }
}

func groupPreviewFont(group: FontGroup,
                      category: FontFileCategory? = nil,
                      size: CGFloat) -> Font {
    let store = FontGroupStore.shared
    let file: FontGroupFile?
    if let category {
        file = group.selectedFile(in: category)
            ?? group.files(in: category).first
    } else if let previewURL = store.previewURL(group: group) {
        return fontFromFile(url: previewURL, size: size)
    } else {
        file = group.visibleFiles.first
    }
    guard let file else { return .system(size: size) }
    let scaledSize = size * CGFloat(file.scalePercent) / 100
    return fontFromFile(url: store.fileURL(group: group, file: file),
                        size: scaledSize)
}

func fontFromFile(url: URL, size: CGFloat) -> Font {
    if let data = try? Data(contentsOf: url) as CFData,
       let provider = CGDataProvider(data: data),
       let cgFont = CGFont(provider) {
        let ctFont = CTFontCreateWithGraphicsFont(cgFont, size, nil, nil)
        return Font(ctFont as UIFont)
    }
    return .system(size: size)
}

struct FontGroupDetailView: View {
    let groupID: String
    @ObservedObject var mgr: laramgr
    let goInit: () -> Void

    @ObservedObject private var store = FontGroupStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var wholeScale: Double = 100
    @State private var fileScales: [String: Double] = [:]
    @State private var switchRequest: SwitchRequest?
    @State private var deletingFile: FontGroupFile?
    @State private var outcome: FontApplyOutcome?
    @State private var showNotInitialized = false
    @State private var categoryPicker: FontFileCategory?
    @State private var pendingWholeApply = false

    private struct SwitchRequest: Identifiable {
        let id = UUID()
        let file: FontGroupFile
        let current: FontGroupFile
    }

    private var group: FontGroup? { store.group(id: groupID) }

    var body: some View {
        NavigationStack { detailBodyStage4 }
            .presentationDetents([.medium, .large])
    }

    private var detailBodyStage1: AnyView {
        AnyView(
            Group {
                if let group {
                    List {
                        Section {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("松果字体 Aa 123")
                                    .font(livePreviewFont(group: group))
                                Text("中文、英文、数字、标点一起预览。调大小后重新应用才生效。")
                                    .font(.footnote)
                                    .foregroundColor(.primary.opacity(0.72))
                            }
                            .padding(.vertical, 4)
                        }

                        Section {
                            HStack {
                                Text("整包大小")
                                Spacer()
                                Text("\(Int(wholeScale.rounded()))%")
                                    .monospacedDigit()
                                    .foregroundColor(.primary.opacity(0.72))
                            }
                            Slider(
                                value: Binding(
                                    get: { wholeScale },
                                    set: { value in
                                        wholeScale = value
                                        for file in group.visibleFiles {
                                            fileScales[file.id] = value
                                        }
                                    }
                                ),
                                in: 80...120,
                                step: 1,
                                onEditingChanged: { editing in
                                    if !editing {
                                        store.setScale(
                                            groupID: group.id,
                                            fileID: nil,
                                            percent: Int(wholeScale.rounded()))
                                        syncScales()
                                    }
                                }
                            )
                            Button {
                                wholeScale = 100
                                store.setScale(groupID: group.id,
                                               fileID: nil,
                                               percent: 100)
                                syncScales()
                            } label: {
                                Label("恢复默认 100%", systemImage: "arrow.counterclockwise")
                            }
                        } header: {
                            Text("字体大小")
                        } footer: {
                            Text("拖整包大小会同步全部文件；之后可单独微调。实时预览，松手保存，重新应用并注销后生效。")
                        }

                        Section("字体文件") {
                            if group.visibleFiles.isEmpty {
                                Text("这个组还没有字体文件。")
                                    .foregroundColor(.primary.opacity(0.72))
                            }
                            ForEach(group.visibleFiles) { file in
                                fileRow(group: group, file: file)
                            }
                        }

                        Section {
                            Menu {
                                Button {
                                    apply(group: group, category: nil)
                                } label: {
                                    Label("应用字体组", systemImage: "checkmark.circle")
                                }
                                ForEach(FontFileCategory.menuCategories.filter {
                                    !group.files(in: $0).isEmpty
                                }) { category in
                                    Button {
                                        apply(group: group, category: category)
                                    } label: {
                                        Label("应用\(category.title)",
                                              systemImage: "textformat")
                                    }
                                }
                            } label: {
                                HStack {
                                    Spacer()
                                    Text("应用")
                                        .font(.headline)
                                    Spacer()
                                }
                            }
                            .disabled(group.visibleFiles.isEmpty)
                        }
                    }
                } else {
                    Text("字体组不见了。")
                        .foregroundColor(.primary.opacity(0.72))
                }
            }
        )
    }

    private var detailBodyStage2: AnyView {
        AnyView(
            detailBodyStage1
            .navigationTitle(group?.name ?? "字体详情")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .onAppear { syncScales() }
            .confirmationDialog(
                "切换同类别字体？",
                isPresented: Binding(
                    get: { switchRequest != nil },
                    set: { if !$0 { switchRequest = nil } }
                ),
                titleVisibility: .visible
            ) {
                Button("切换") {
                    if let request = switchRequest {
                        store.setSelected(groupID: groupID,
                                          fileID: request.file.id,
                                          selected: true)
                    }
                    switchRequest = nil
                }
                Button("取消", role: .cancel) { switchRequest = nil }
            } message: {
                if let request = switchRequest {
                    Text("系统只有一个\(request.file.category.title)位置。切换后会取消勾选原来的\(request.current.filename)，原字体仍保留在组里。")
                }
            }
        )
    }

    private var detailBodyStage3: AnyView {
        AnyView(
            detailBodyStage2
            .confirmationDialog(
                "删除这个字体文件？",
                isPresented: Binding(
                    get: { deletingFile != nil },
                    set: { if !$0 { deletingFile = nil } }
                ),
                titleVisibility: .visible
            ) {
                Button("删除", role: .destructive) {
                    if let file = deletingFile {
                        store.deleteFile(groupID: groupID, fileID: file.id)
                    }
                    deletingFile = nil
                }
                Button("取消", role: .cancel) { deletingFile = nil }
            } message: {
                Text(deletingFile.map {
                    "只删除组里的 \($0.filename)，不会恢复系统原字体。"
                } ?? "")
            }
            .confirmationDialog(
                categoryPicker.map { "选择\($0.title)字体" } ?? "选择字体",
                isPresented: Binding(
                    get: { categoryPicker != nil },
                    set: { if !$0 { categoryPicker = nil } }
                ),
                titleVisibility: .visible
            ) {
                if let category = categoryPicker, let group {
                    ForEach(group.files(in: category)) { file in
                        Button(file.sourceName.map {
                            "\(file.filename)（\($0)）"
                        } ?? file.filename) {
                            store.setSelected(groupID: group.id,
                                              fileID: file.id,
                                              selected: true)
                            categoryPicker = nil
                            if pendingWholeApply {
                                pendingWholeApply = false
                                if let refreshed = store.group(id: group.id) {
                                    apply(group: refreshed, category: nil)
                                }
                            } else {
                                apply(group: group, category: category)
                            }
                        }
                    }
                }
                Button("取消", role: .cancel) { categoryPicker = nil }
            } message: {
                Text("系统只有一个对应位置，只能选一个应用。")
            }
        )
    }

    private var detailBodyStage4: AnyView {
        AnyView(
            detailBodyStage3
            .alert("还没初始化", isPresented: $showNotInitialized) {
                Button("去初始化") {
                    dismiss()
                    goInit()
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("先到「初始化」页一键初始化，成功后再回来应用字体。")
            }
            .alert("应用结果", isPresented: Binding(
                get: { outcome != nil },
                set: { if !$0 { outcome = nil } }
            )) {
                if outcome?.shouldPromptRespring == true {
                    Button("注销") {
                        outcome = nil
                        mgr.respring()
                    }
                    Button("稍后", role: .cancel) { outcome = nil }
                } else {
                    Button("知道了", role: .cancel) { outcome = nil }
                }
            } message: {
                Text(outcome?.message ?? "")
            }
        )
    }


    @ViewBuilder
    private func fileRow(group: FontGroup, file: FontGroupFile) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 10) {
                Button {
                    toggleSelection(group: group, file: file)
                } label: {
                    Image(systemName: file.selected
                          ? "checkmark.circle.fill"
                          : "circle")
                        .foregroundColor(file.selected ? .blue : .secondary)
                        .font(.title3)
                }
                .buttonStyle(.plain)
                .disabled(file.category == .other)

                VStack(alignment: .leading, spacing: 3) {
                    Text(file.filename)
                        .font(.headline)
                        .lineLimit(1)
                    HStack(spacing: 6) {
                        FontBadge(text: file.category.title,
                                  color: file.category == .other ? .orange : .blue)
                        FontBadge(text: file.origin.title, color: .green)
                        Text(fileSizeText(group: group, file: file))
                            .font(.caption)
                            .foregroundColor(.primary.opacity(0.72))
                    }
                    if let sourceName = file.sourceName {
                        Text("来源：\(sourceName)")
                            .font(.caption)
                            .foregroundColor(.primary.opacity(0.72))
                    }
                    if let note = file.note {
                        Text(note)
                            .font(.caption)
                            .foregroundColor(.orange)
                    }
                }
                Spacer()
                Button(role: .destructive) {
                    deletingFile = file
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            if file.category != .other {
                HStack(spacing: 10) {
                    Text("大小")
                        .font(.footnote)
                        .foregroundColor(.primary.opacity(0.72))
                    Slider(
                        value: Binding(
                            get: { fileScales[file.id] ?? Double(file.scalePercent) },
                            set: { fileScales[file.id] = $0 }
                        ),
                        in: 80...120,
                        step: 1,
                        onEditingChanged: { editing in
                            if !editing {
                                let percent = Int(
                                    (fileScales[file.id]
                                     ?? Double(file.scalePercent)).rounded())
                                store.setScale(groupID: group.id,
                                               fileID: file.id,
                                               percent: percent)
                            }
                        }
                    )
                    Text("\(Int((fileScales[file.id] ?? Double(file.scalePercent)).rounded()))%")
                        .font(.footnote)
                        .monospacedDigit()
                        .frame(width: 42, alignment: .trailing)
                }
            }
        }
        .padding(.vertical, 3)
    }

    private func toggleSelection(group: FontGroup, file: FontGroupFile) {
        guard file.category != .other else { return }
        if file.selected {
            store.setSelected(groupID: group.id,
                              fileID: file.id,
                              selected: false)
            return
        }
        if let current = group.selectedFile(in: file.category),
           current.id != file.id {
            switchRequest = SwitchRequest(file: file, current: current)
        } else {
            store.setSelected(groupID: group.id,
                              fileID: file.id,
                              selected: true)
        }
    }

    private func livePreviewFont(group: FontGroup) -> Font {
        let chineseScale = group.selectedFile(in: .chinese)
            .flatMap { fileScales[$0.id] } ?? wholeScale
        let size = 24 * CGFloat(chineseScale) / 100
        if let url = store.previewURL(group: group) {
            return fontFromFile(url: url, size: size)
        }
        return .system(size: size)
    }

    private func syncScales() {
        guard let group else { return }
        let scales = group.visibleFiles.map(\.scalePercent)
        if let first = scales.first,
           scales.allSatisfy({ $0 == first }) {
            wholeScale = Double(first)
        } else if let chinese = group.selectedFile(in: .chinese) {
            wholeScale = Double(chinese.scalePercent)
        }
        fileScales = Dictionary(
            uniqueKeysWithValues: group.visibleFiles.map {
                ($0.id, Double($0.scalePercent))
            })
    }

    private func fileSizeText(group: FontGroup, file: FontGroupFile) -> String {
        let url = store.fileURL(group: group, file: file)
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size]
            as? NSNumber)?.doubleValue ?? 0
        if size >= 1024 * 1024 {
            return String(format: "%.1f MB", size / 1024 / 1024)
        }
        return String(format: "%.0f KB", max(1, size / 1024))
    }

    private func apply(group: FontGroup, category: FontFileCategory?) {
        guard mgr.dsready && mgr.vfsready && mgr.sbxready else {
            showNotInitialized = true
            return
        }
        if category == nil {
            for menuCategory in FontFileCategory.menuCategories {
                let files = group.files(in: menuCategory)
                if files.count > 1,
                   group.selectedFile(in: menuCategory) == nil {
                    pendingWholeApply = true
                    categoryPicker = menuCategory
                    return
                }
                if files.count == 1,
                   group.selectedFile(in: menuCategory) == nil,
                   let only = files.first {
                    store.setSelected(groupID: group.id,
                                      fileID: only.id,
                                      selected: true)
                }
            }
        }
        if let category,
           group.selectedFile(in: category) == nil {
            let files = group.files(in: category)
            if files.count > 1 {
                categoryPicker = category
                return
            }
            if let only = files.first {
                store.setSelected(groupID: group.id,
                                  fileID: only.id,
                                  selected: true)
            }
        }
        Task { @MainActor in
            await Task.yield()
            let result = store.apply(groupID: group.id,
                                     category: category,
                                     mgr: mgr)
            if result.ok, !result.shouldPromptRespring {
                mgr.respring()
            } else {
                outcome = result
            }
        }
    }
}

struct FontGroupPreviewView: View {
    let group: FontGroup
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(group.name)
                            .font(groupPreviewFont(group: group, size: 28))
                        Text("松果字体全局预览")
                            .font(groupPreviewFont(group: group, size: 24))
                        Text("AaBbCc 1234567890")
                            .font(groupPreviewFont(group: group,
                                                   category: .latin,
                                                   size: 24))
                        Text("中文、英文、数字、标点，。！？")
                            .font(groupPreviewFont(group: group, size: 20))
                    }
                    .padding(.vertical, 6)
                }

                Section("各类别预览") {
                    ForEach(FontFileCategory.menuCategories) { category in
                        HStack(spacing: 10) {
                            Text(category.title)
                                .frame(width: 92, alignment: .leading)
                                .foregroundColor(.primary.opacity(0.72))
                            if group.files(in: category).isEmpty {
                                Text("未包含")
                                    .foregroundColor(.orange)
                            } else {
                                Text(sampleText(category))
                                    .font(groupPreviewFont(
                                        group: group,
                                        category: category,
                                        size: category == .lock ? 30 : 20))
                                    .lineLimit(1)
                            }
                            Spacer()
                        }
                    }
                    if !group.files(in: .cjkFallback).isEmpty {
                        HStack(spacing: 10) {
                            Text("日文回退")
                                .frame(width: 92, alignment: .leading)
                                .foregroundColor(.primary.opacity(0.72))
                            Text("あいうえお")
                                .font(groupPreviewFont(
                                    group: group,
                                    category: .cjkFallback,
                                    size: 20))
                            Spacer()
                        }
                    }
                }

                let others = group.files(in: .other)
                if !others.isEmpty {
                    Section("其他文件") {
                        ForEach(others) { file in
                            VStack(alignment: .leading, spacing: 3) {
                                Text(file.filename)
                                Text(file.note ?? "未找到匹配的系统字体路径。")
                                    .font(.footnote)
                                    .foregroundColor(.orange)
                            }
                        }
                    }
                }
            }
            .navigationTitle("字体预览")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }

    private func sampleText(_ category: FontFileCategory) -> String {
        switch category {
        case .chinese: return "松果字体中文"
        case .latin: return "Aa 123"
        case .italic: return "Italic Aa"
        case .lock: return "12:30"
        case .battery: return "88%"
        case .keyboard: return "QWERTY 123"
        case .cjkFallback: return "あいう"
        case .other: return ""
        }
    }
}
