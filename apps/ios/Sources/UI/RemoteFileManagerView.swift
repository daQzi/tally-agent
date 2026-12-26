import SwiftUI
import UniformTypeIdentifiers

/// Native Remote File Manager on iOS backed by Rust `FsRequest`/`FsResponse` chunked transfer.
public struct RemoteFileManagerView: View {
    public var viewModel: MobileSessionViewModel
    public let onClose: () -> Void

    private let l10n = L10nStore.shared
    @Environment(\.colorScheme) private var colorScheme
    @State private var showFileImporter = false
    @State private var showNewFolderAlert = false
    @State private var newFolderName = ""
    @State private var renameTarget: RemoteFsEntry?
    @State private var renameText = ""
    @State private var deleteTarget: RemoteFsEntry?

    public init(viewModel: MobileSessionViewModel, onClose: @escaping () -> Void) {
        self.viewModel = viewModel
        self.onClose = onClose
    }

    public var body: some View {
        let palette = DingPinMobilePalette.palette(for: colorScheme)
        NavigationStack {
            VStack(spacing: 0) {
                pathBreadcrumbBar(palette: palette)

                if let transfer = viewModel.remoteFsTransferLabel {
                    VStack(spacing: 4) {
                        HStack {
                            Text(transfer)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(palette.ink)
                                .lineLimit(1)
                            Spacer()
                            Text("\(Int((viewModel.remoteFsTransferProgress * 100).rounded()))%")
                                .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                                .foregroundStyle(palette.azure)
                        }
                        ProgressView(value: viewModel.remoteFsTransferProgress)
                            .tint(palette.azure)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(palette.surface)
                    .overlay(alignment: .bottom) { Rectangle().fill(palette.border).frame(height: 0.5) }
                }

                if let downloaded = viewModel.remoteFsDownloadedURL {
                    HStack(spacing: 10) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(palette.emerald)
                        Text(downloaded.lastPathComponent)
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(palette.ink)
                            .lineLimit(1)
                        Spacer()
                        ShareLink(item: downloaded) {
                            Label(l10n.t("mobile.files.download"), systemImage: "square.and.arrow.up")
                                .font(.system(size: 12, weight: .semibold))
                        }
                        .tint(palette.azure)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(palette.emeraldSoft)
                }

                if let err = viewModel.remoteFsError, !err.isEmpty {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 13))
                            .foregroundStyle(palette.vermilion)
                        Text(err)
                            .font(.system(size: 12.5))
                            .foregroundStyle(palette.vermilion)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer()
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(palette.vermilionSoft)
                }

                List {
                    if !viewModel.remoteFsParentPath.isEmpty {
                        Button {
                            viewModel.listRemoteDirectory(path: viewModel.remoteFsParentPath)
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: "arrow.turn.left.up")
                                    .font(.system(size: 14, weight: .medium))
                                    .foregroundStyle(palette.azure)
                                    .frame(width: 24)
                                Text(l10n.t("mobile.files.parent"))
                                    .font(.system(size: 14, weight: .medium))
                                    .foregroundStyle(palette.azure)
                            }
                        }
                        .listRowBackground(palette.surface)
                    }

                    if viewModel.remoteFsLoading && viewModel.remoteFsEntries.isEmpty {
                        HStack(spacing: 8) {
                            ProgressView()
                            Text(l10n.t("mobile.files.loading"))
                                .font(.system(size: 13))
                                .foregroundStyle(palette.muted)
                        }
                        .listRowBackground(palette.surface)
                    } else if viewModel.remoteFsEntries.isEmpty {
                        Text(l10n.t("mobile.files.empty"))
                            .font(.system(size: 13))
                            .foregroundStyle(palette.muted)
                            .listRowBackground(palette.surface)
                    } else {
                        ForEach(viewModel.remoteFsEntries) { entry in
                            entryRow(entry, palette: palette)
                                .listRowBackground(palette.surface)
                        }
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .background(palette.canvas)
                .refreshable {
                    viewModel.listRemoteDirectory(path: viewModel.remoteFsPath)
                }
            }
            .background(palette.canvas.ignoresSafeArea())
            .navigationTitle(l10n.t("mobile.remote.files"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(l10n.t("btn.close")) { onClose() }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        showFileImporter = true
                    } label: {
                        Image(systemName: "arrow.up.doc")
                    }
                    Button {
                        newFolderName = ""
                        showNewFolderAlert = true
                    } label: {
                        Image(systemName: "folder.badge.plus")
                    }
                }
            }
            .fileImporter(isPresented: $showFileImporter, allowedContentTypes: [.item]) { result in
                if case .success(let url) = result {
                    viewModel.uploadLocalFileToRemote(url)
                }
            }
            .alert(l10n.t("mobile.files.new_folder"), isPresented: $showNewFolderAlert) {
                TextField(l10n.t("mobile.files.new_folder_placeholder"), text: $newFolderName)
                Button(l10n.t("btn.cancel"), role: .cancel) {}
                Button(l10n.t("mobile.files.create")) {
                    viewModel.createRemoteFolder(name: newFolderName)
                }
            }
            .alert(l10n.t("mobile.files.rename"), isPresented: Binding(
                get: { renameTarget != nil },
                set: { if !$0 { renameTarget = nil } }
            )) {
                TextField(l10n.t("mobile.files.rename"), text: $renameText)
                Button(l10n.t("btn.cancel"), role: .cancel) { renameTarget = nil }
                Button(l10n.t("mobile.files.rename")) {
                    if let target = renameTarget {
                        viewModel.renameRemoteEntry(target, newName: renameText)
                    }
                    renameTarget = nil
                }
            }
            .alert(l10n.t("mobile.files.delete"), isPresented: Binding(
                get: { deleteTarget != nil },
                set: { if !$0 { deleteTarget = nil } }
            )) {
                Button(l10n.t("btn.cancel"), role: .cancel) { deleteTarget = nil }
                Button(l10n.t("mobile.files.delete"), role: .destructive) {
                    if let target = deleteTarget {
                        viewModel.deleteRemoteEntry(target)
                    }
                    deleteTarget = nil
                }
            } message: {
                Text(l10n.f("mobile.files.delete_confirm", deleteTarget?.name ?? ""))
            }
            .onAppear {
                viewModel.listRemoteDirectory(path: viewModel.remoteFsPath)
            }
        }
    }

    private func pathBreadcrumbBar(palette: DingPinMobilePalette) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "folder")
                .font(.system(size: 12.5))
                .foregroundStyle(palette.muted)
            Text(viewModel.remoteFsPath.isEmpty ? "~" : viewModel.remoteFsPath)
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(palette.ink)
                .lineLimit(1)
                .truncationMode(.head)
            Spacer(minLength: 4)
            Text(l10n.f("mobile.files.items_count", "\(viewModel.remoteFsEntries.count)"))
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(palette.muted)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(palette.surface)
        .overlay(alignment: .bottom) { Rectangle().fill(palette.border).frame(height: 0.5) }
    }

    private func entryRow(_ entry: RemoteFsEntry, palette: DingPinMobilePalette) -> some View {
        HStack(spacing: 10) {
            Button {
                if entry.is_dir {
                    viewModel.listRemoteDirectory(path: entry.path)
                } else {
                    viewModel.downloadRemoteFile(entry)
                }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: entry.is_dir ? "folder.fill" : "doc")
                        .font(.system(size: 16))
                        .foregroundStyle(entry.is_dir ? palette.azure : palette.muted)
                        .frame(width: 24)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.name)
                            .font(.system(size: 14, weight: entry.is_dir ? .medium : .regular))
                            .foregroundStyle(palette.ink)
                            .lineLimit(1)
                        HStack(spacing: 8) {
                            if !entry.is_dir {
                                Text(Self.formatBytes(entry.size))
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(palette.muted)
                            }
                            if entry.modified_ms > 0 {
                                Text(Self.formatDate(entry.modified_ms))
                                    .font(.system(size: 11))
                                    .foregroundStyle(palette.muted)
                            }
                        }
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Menu {
                if !entry.is_dir {
                    Button {
                        viewModel.downloadRemoteFile(entry)
                    } label: {
                        Label(l10n.t("mobile.files.download"), systemImage: "arrow.down.doc")
                    }
                }
                Button {
                    renameTarget = entry
                    renameText = entry.name
                } label: {
                    Label(l10n.t("mobile.files.rename"), systemImage: "pencil")
                }
                Button(role: .destructive) {
                    deleteTarget = entry
                } label: {
                    Label(l10n.t("mobile.files.delete"), systemImage: "trash")
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 14))
                    .foregroundStyle(palette.muted)
                    .frame(width: 30, height: 30)
            }
        }
    }

    private static func formatBytes(_ bytes: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }

    private static func formatDate(_ ms: UInt64) -> String {
        let date = Date(timeIntervalSince1970: Double(ms) / 1000.0)
        let f = DateFormatter()
        f.dateStyle = .short
        f.timeStyle = .short
        return f.string(from: date)
    }
}
