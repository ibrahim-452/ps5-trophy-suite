import AppKit
import Foundation
import PS5TrophyCore
import UniformTypeIdentifiers

enum AppSection: String, CaseIterable, Identifiable {
    case localFiles = "1. Local PS5 Files"
    case psnData = "2. PSN Account & JSON"
    case mergePreview = "3. Merge Preview & Export"

    var id: String { rawValue }
    var iconName: String {
        switch self {
        case .localFiles: return "folder.badge.gearshape"
        case .psnData: return "cloud.fill"
        case .mergePreview: return "arrow.triangle.merge"
        }
    }
}

@MainActor
final class AppViewModel: ObservableObject {
    @Published var selectedSection: AppSection = .localFiles

    // Local PS5 state
    @Published var scanResult = LocalScanResult(records: [], catalogs: [:], profiles: [], warnings: [], errors: [])
    @Published var selectedLocalRecordID: String?
    @Published var selectedProfileID: String?
    @Published var isScanningLocal = false

    // PSN auth & library state
    @Published var psnConnected = false
    @Published var psnSessionRemembered = false
    @Published var psnProfile: PSNProfileSummary?
    @Published var psnTitles: [PSNTitleSummary] = []
    @Published var psnLibrary: PSNLoadedLibrary?
    @Published var selectedPSNSnapshotID: String?
    @Published var psnBusy = false
    @Published var psnProgress: PSNBulkDownloadProgress?
    @Published var psnOnlyDownload = false
    @Published var targetOnlineID = ""

    // Merge & export state
    @Published var datePolicy: MergeDatePolicy = .keepLocal
    @Published var mergePlan: ProfileMergePlan?
    @Published var lastExportSummary: SafeExportSummary?

    // Global banners
    @Published var statusMessage: String?
    @Published var errorMessage: String?

    private let psnClient = PSNClient()
    private var downloadTask: Task<Void, Never>?
    private var sessionRestored = false

    var selectedLocalRecord: LocalDatRecord? {
        scanResult.records.first { $0.id == selectedLocalRecordID } ?? scanResult.records.first
    }

    var selectedProfile: LocalUserProfile? {
        scanResult.profiles.first { $0.id == selectedProfileID } ?? scanResult.profiles.first
    }

    var selectedPSNSnapshot: PSNTitleSnapshot? {
        psnLibrary?.snapshots.first { $0.id == selectedPSNSnapshotID } ?? psnLibrary?.snapshots.first
    }

    func catalog(for record: LocalDatRecord) -> ParsedUCP? {
        scanResult.catalogs["\(record.dat.npwr):\(record.dat.catalogHash)"]?.catalog
    }

    // MARK: - Local PS5 File Import

    func openLocalFilesOrFolders(directories: Bool) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = !directories
        panel.canChooseDirectories = directories
        panel.allowsMultipleSelection = true
        if !directories {
            panel.allowedContentTypes = [
                UTType(filenameExtension: "dat") ?? .data,
                UTType(filenameExtension: "ucp") ?? .data,
                .zip,
            ]
        }
        panel.prompt = directories ? "Open Folder" : "Add Files"
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        ingestLocal(urls: panel.urls)
    }

    func ingestLocal(urls: [URL]) {
        isScanningLocal = true
        errorMessage = nil
        Task.detached(priority: .userInitiated) {
            let result = LocalLibraryScanner.scan(urls: urls)
            await MainActor.run {
                self.mergeLocalScan(result)
                self.isScanningLocal = false
            }
        }
    }

    private func mergeLocalScan(_ next: LocalScanResult) {
        var existingByHash = Dictionary(uniqueKeysWithValues: scanResult.records.map { ($0.dat.sha256, $0) })
        for rec in next.records {
            existingByHash[rec.dat.sha256] = rec
        }
        var catalogs = scanResult.catalogs
        for (k, v) in next.catalogs {
            catalogs[k] = v
        }
        let combinedRecords = Array(existingByHash.values).sorted {
            ($0.dat.uid, $0.dat.npwr) < ($1.dat.uid, $1.dat.npwr)
        }
        let profiles = LocalLibraryScanner.buildProfiles(from: combinedRecords)
        scanResult = LocalScanResult(
            records: combinedRecords,
            catalogs: catalogs,
            profiles: profiles,
            warnings: next.warnings,
            errors: next.errors
        )
        if selectedLocalRecordID == nil {
            selectedLocalRecordID = combinedRecords.first?.id
        }
        if selectedProfileID == nil || !profiles.contains(where: { $0.id == selectedProfileID }) {
            selectedProfileID = profiles.first?.id
        }
        if !next.errors.isEmpty {
            errorMessage = next.errors.prefix(4).joined(separator: "\n")
        } else if !next.warnings.isEmpty {
            statusMessage = next.warnings.prefix(2).joined(separator: "\n")
        } else {
            statusMessage = "Loaded \(combinedRecords.count) TRPTITLE.DAT file(s) and \(catalogs.count) TROPHY.UCP catalog(s) read-only."
        }
        recomputeMergePlan()
    }

    func clearLocalLibrary() {
        scanResult = LocalScanResult(records: [], catalogs: [:], profiles: [], warnings: [], errors: [])
        selectedLocalRecordID = nil
        selectedProfileID = nil
        mergePlan = nil
        lastExportSummary = nil
        statusMessage = "Cleared loaded local files."
    }

    // MARK: - PSN Authentication & Download

    func restoreSessionIfNeeded() {
        guard !sessionRestored else { return }
        sessionRestored = true
        Task {
            do {
                if let prof = try await psnClient.restoreSavedSession() {
                    await syncClientState(profile: prof)
                    statusMessage = "Restored PSN session for \(prof.account.onlineId.isEmpty ? prof.account.accountHex : prof.account.onlineId) from macOS Keychain."
                }
            } catch {
                // Keep UI clear unless a saved session explicitly failed
                let state = await psnClient.currentState()
                psnConnected = state.connected
                psnSessionRemembered = state.sessionRemembered
            }
        }
    }

    func openSonySignIn() {
        NSWorkspace.shared.open(PSNClient.sonySignInURL)
    }

    func openSonyNpsso() {
        NSWorkspace.shared.open(PSNClient.sonyNpssoURL)
    }

    func connectPSN(npsso: String) {
        guard !psnBusy else { return }
        psnBusy = true
        errorMessage = nil
        Task {
            defer { psnBusy = false }
            do {
                let prof = try await psnClient.connect(npssoInput: npsso)
                let titles = try await psnClient.listTitles()
                await syncClientState(profile: prof, titles: titles)
                statusMessage = "Connected to PSN (\(prof.account.onlineId.isEmpty ? prof.account.accountHex : prof.account.onlineId)) · \(titles.count) titles found."
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    func disconnectPSN() {
        downloadTask?.cancel()
        downloadTask = nil
        Task {
            try? await psnClient.disconnect(forgetSession: true)
            psnConnected = false
            psnSessionRemembered = false
            psnProfile = nil
            psnTitles = []
            statusMessage = "Disconnected from PSN and removed Keychain session."
        }
    }

    func fetchAllPSNTrophies() {
        guard !psnBusy else { return }
        psnBusy = true
        errorMessage = nil
        psnProgress = PSNBulkDownloadProgress(phase: "Starting PSN download…", completedTitles: 0, totalTitles: 0, currentTitleName: "")
        let ps5Only = psnOnlyDownload
        let targetID = targetOnlineID.trimmingCharacters(in: .whitespacesAndNewlines)

        downloadTask = Task {
            defer {
                psnBusy = false
                psnProgress = nil
                downloadTask = nil
            }
            do {
                let library = try await psnClient.downloadAllTitles(
                    ps5Only: ps5Only,
                    targetOnlineID: targetID.isEmpty ? nil : targetID
                ) { progress in
                    Task { @MainActor in
                        self.psnProgress = progress
                    }
                }
                self.psnLibrary = library
                self.selectedPSNSnapshotID = library.snapshots.first?.id
                self.recomputeMergePlan()
                self.statusMessage = "Downloaded \(library.snapshots.count) PSN title(s) (\(library.skippedTitles.count) skipped)."
            } catch is CancellationError {
                self.statusMessage = "PSN download cancelled."
            } catch {
                self.errorMessage = error.localizedDescription
            }
        }
    }

    func cancelPSNDownload() {
        downloadTask?.cancel()
    }

    private func syncClientState(profile: PSNProfileSummary, titles: [PSNTitleSummary]? = nil) async {
        let state = await psnClient.currentState()
        psnConnected = state.connected
        psnSessionRemembered = state.sessionRemembered
        psnProfile = profile
        if let titles {
            psnTitles = titles
        } else {
            psnTitles = state.titles
        }
        if let warn = state.sessionWarning {
            statusMessage = warn.userMessage
        }
    }

    // MARK: - PSN JSON Import / Export

    func exportPSNJSON() {
        guard let library = psnLibrary else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "psn-trophies-\(library.account.onlineId.isEmpty ? library.account.accountHex : library.account.onlineId).json"
        panel.prompt = "Export PSN JSON"
        guard panel.runModal() == .OK, let url = panel.url else { return }

        do {
            let exportObj = PSNFullExport(
                exportedAt: library.exportedAt,
                account: library.account,
                titles: library.snapshots,
                skippedTitles: library.skippedTitles.isEmpty ? nil : library.skippedTitles
            )
            let data = try PSNBackupCodec.encodeFullExport(exportObj)
            try data.write(to: url, options: .atomic)
            statusMessage = "Exported PSN JSON (\(library.snapshots.count) titles) to \(url.lastPathComponent)."
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func importPSNJSON() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.json]
        panel.prompt = "Import PSN JSON"
        guard panel.runModal() == .OK, let url = panel.url else { return }

        do {
            let data = try Data(contentsOf: url, options: .mappedIfSafe)
            let loaded = try PSNBackupCodec.decodeImportedJSON(data)
            psnLibrary = loaded
            selectedPSNSnapshotID = loaded.snapshots.first?.id
            recomputeMergePlan()
            statusMessage = "Imported PSN JSON: \(loaded.snapshots.count) title(s) for account \(loaded.account.accountHex)."
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: - Multi-Game Merge Plan & Safe Dual Export

    func recomputeMergePlan() {
        lastExportSummary = nil
        guard let profile = selectedProfile, let psnLibrary else {
            mergePlan = nil
            return
        }
        mergePlan = ProfileMergePlanner.buildPlan(
            profile: profile,
            scanResult: scanResult,
            psnLibrary: psnLibrary,
            datePolicy: datePolicy
        )
    }

    func exportBackupAndModified() {
        guard let plan = mergePlan, !plan.mergeableItems.isEmpty else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "Choose Export Folder"
        panel.message = "Creates a new folder containing backup/, modified/, and merge-report.json. Original files are never modified."
        guard panel.runModal() == .OK, let parentURL = panel.url else { return }

        let profileRecords = scanResult.records.filter {
            $0.dat.uid == plan.profile.uid && $0.dat.accountHex == plan.profile.accountHex
        }
        do {
            let summary = try SafeExporter.export(plan: plan, allProfileRecords: profileRecords, into: parentURL)
            lastExportSummary = summary
            errorMessage = nil
            statusMessage = "Exported \(summary.backupCount) backup(s) and \(summary.modifiedCount) modified TRPTITLE.DAT file(s)."
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func revealExportInFinder() {
        guard let root = lastExportSummary?.rootDirectory else { return }
        NSWorkspace.shared.activateFileViewerSelecting([root])
    }
}
