import AppKit
import PS5TrophyCore
import SwiftUI
import UniformTypeIdentifiers

struct LocalFilesView: View {
    @ObservedObject var vm: AppViewModel
    @State private var searchText = ""
    @State private var showEarnedOnly = false
    @State private var isDropTargeted = false

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider()
            if vm.scanResult.records.isEmpty {
                emptyDropView
            } else {
                HSplitView {
                    leftSidebar
                        .frame(minWidth: 260, idealWidth: 300, maxWidth: 360)
                    detailPane
                        .frame(minWidth: 460)
                }
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            handleDrop(providers)
        }
    }

    private var toolbar: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Local PS5 Trophy Files")
                    .font(.headline)
                Text("Read-only inspection of TRPTITLE.DAT & TROPHY.UCP from your PS5 backup folder or ZIP.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                vm.openLocalFilesOrFolders(directories: true)
            } label: {
                Label("Open Folder…", systemImage: "folder")
            }
            Button {
                vm.openLocalFilesOrFolders(directories: false)
            } label: {
                Label("Add Files / ZIP…", systemImage: "doc.badge.plus")
            }
            if !vm.scanResult.records.isEmpty {
                Button(role: .destructive) {
                    vm.clearLocalLibrary()
                } label: {
                    Label("Clear", systemImage: "trash")
                }
            }
        }
        .padding()
    }

    private var emptyDropView: some View {
        VStack(spacing: 16) {
            Image(systemName: "externaldrive.badge.checkmark")
                .font(.system(size: 46))
                .foregroundStyle(.teal)
            Text("Drop your PS5 trophy2 backup folder or ZIP here")
                .font(.title3.weight(.semibold))
            Text("Keep `/user/home/<USER_ID>/trophy2/` and `/user/trophy2/` separate inside the folder or ZIP. Original files are never modified.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 520)
            HStack(spacing: 12) {
                Button("Open Backup Folder…") {
                    vm.openLocalFilesOrFolders(directories: true)
                }
                .buttonStyle(.borderedProminent)
                Button("Open ZIP / DAT / UCP…") {
                    vm.openLocalFilesOrFolders(directories: false)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 14)
                .strokeBorder(isDropTargeted ? Color.accentColor : Color.secondary.opacity(0.25), style: StrokeStyle(lineWidth: 2, dash: [8]))
                .padding(24)
        )
    }

    private var leftSidebar: some View {
        VStack(spacing: 0) {
            if !vm.scanResult.profiles.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("DETECTED PROFILES")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                    ForEach(vm.scanResult.profiles) { prof in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("User \(prof.uid)")
                                    .font(.callout.weight(.semibold))
                                Text("Acct: \(prof.accountHex)")
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text("\(prof.datCount) games")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .padding(6)
                        .background(vm.selectedProfile?.id == prof.id ? Color.accentColor.opacity(0.15) : Color.clear)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .onTapGesture {
                            vm.selectedProfileID = prof.id
                            vm.recomputeMergePlan()
                        }
                    }
                }
                .padding(10)
                Divider()
            }

            List(vm.scanResult.records, selection: $vm.selectedLocalRecordID) { rec in
                let catalog = vm.catalog(for: rec)
                HStack(spacing: 10) {
                    if let png = catalog?.titleIconPNG, let img = NSImage(data: png) {
                        Image(nsImage: img)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .frame(width: 36, height: 36)
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                    } else {
                        Image(systemName: "trophy")
                            .frame(width: 36, height: 36)
                            .background(Color.secondary.opacity(0.12))
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(catalog?.title ?? rec.dat.npwr)
                            .font(.callout.weight(.medium))
                            .lineLimit(1)
                        Text("\(rec.dat.npwr) · \(rec.dat.earned)/\(rec.dat.total) · \(rec.dat.uid)")
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                    }
                }
                .tag(rec.id)
            }
        }
    }

    @ViewBuilder
    private var detailPane: some View {
        if let rec = vm.selectedLocalRecord {
            let catalog = vm.catalog(for: rec)
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 14) {
                    if let png = catalog?.titleIconPNG, let img = NSImage(data: png) {
                        Image(nsImage: img)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(width: 64, height: 64)
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text(catalog?.title ?? rec.dat.npwr)
                            .font(.title2.weight(.bold))
                        HStack(spacing: 10) {
                            Label(rec.dat.npwr, systemImage: "tag")
                            Label("SHA-256 valid (\(rec.dat.blocks) blocks)", systemImage: "checkmark.shield.fill")
                                .foregroundStyle(.green)
                            if catalog == nil {
                                Label("Missing TROPHY.UCP", systemImage: "exclamationmark.triangle.fill")
                                    .foregroundStyle(.orange)
                            }
                        }
                        .font(.caption)
                    }
                    Spacer()
                    VStack(alignment: .trailing) {
                        Text("\(rec.dat.earned) / \(rec.dat.total)")
                            .font(.title2.monospacedDigit().weight(.bold))
                        Text("Unlocked")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                GroupBox {
                    Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 4) {
                        GridRow {
                            Text("Local User ID:").foregroundStyle(.secondary)
                            Text(rec.dat.uid).font(.body.monospaced())
                            Text("Account ID (Hex):").foregroundStyle(.secondary)
                            Text(rec.dat.accountHex).font(.body.monospaced())
                        }
                        GridRow {
                            Text("Account ID (Base64):").foregroundStyle(.secondary)
                            Text(rec.dat.accountBase64).font(.body.monospaced())
                            Text("Catalog SHA-1:").foregroundStyle(.secondary)
                            Text(rec.dat.catalogHash).font(.caption.monospaced()).lineLimit(1)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(4)
                }

                HStack {
                    TextField("Search trophies…", text: $searchText)
                        .textFieldStyle(.roundedBorder)
                    Toggle("Earned only", isOn: $showEarnedOnly)
                }

                let rows = rec.dat.trophies.filter { t in
                    if showEarnedOnly && !t.earned { return false }
                    if searchText.isEmpty { return true }
                    let q = searchText.lowercased()
                    let name = catalog?.trophies[t.id]?.name.lowercased() ?? ""
                    return name.contains(q) || String(t.id).contains(q)
                }

                Table(rows) {
                    TableColumn("ID") { t in
                        Text(String(format: "%02d", t.id)).font(.body.monospacedDigit())
                    }
                    .width(42)
                    TableColumn("Trophy") { t in
                        let def = catalog?.trophies[t.id]
                        VStack(alignment: .leading, spacing: 1) {
                            Text(def?.name ?? "Trophy #\(t.id)")
                                .font(.callout.weight(.medium))
                            if let desc = def?.description, !desc.isEmpty {
                                Text(desc).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                    }
                    TableColumn("Grade") { t in
                        Text(catalog?.trophies[t.id]?.grade?.displayName ?? "—")
                            .font(.caption)
                    }
                    .width(74)
                    TableColumn("Status") { t in
                        Text(t.earned ? "Unlocked" : "Locked")
                            .foregroundStyle(t.earned ? .green : .secondary)
                            .font(.caption.weight(.medium))
                    }
                    .width(76)
                    TableColumn("Unlocked (UTC)") { t in
                        Text(t.unlockedAt ?? "—")
                            .font(.caption.monospaced())
                    }
                    .width(175)
                }
            }
            .padding()
        } else {
            Text("Select a TRPTITLE.DAT backup to inspect.")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        var urls: [URL] = []
        let group = DispatchGroup()
        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            group.enter()
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                defer { group.leave() }
                if let data = item as? Data,
                   let str = String(data: data, encoding: .utf8),
                   let url = URL(string: str) {
                    urls.append(url)
                } else if let url = item as? URL {
                    urls.append(url)
                }
            }
        }
        group.notify(queue: .main) {
            if !urls.isEmpty {
                vm.ingestLocal(urls: urls)
            }
        }
        return true
    }
}
