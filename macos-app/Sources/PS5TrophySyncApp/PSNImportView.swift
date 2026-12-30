import PS5TrophyCore
import SwiftUI

struct PSNImportView: View {
    @ObservedObject var vm: AppViewModel
    @State private var npssoInput = ""
    @State private var searchText = ""

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()
            HSplitView {
                leftControls
                    .frame(minWidth: 320, idealWidth: 360, maxWidth: 420)
                rightSnapshotInspector
                    .frame(minWidth: 440)
            }
        }
        .onAppear {
            vm.restoreSessionIfNeeded()
        }
    }

    private var headerBar: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("PSN Account & Trophy JSON")
                    .font(.headline)
                Text("Sign in via NPSSO to download all your PSN trophies, export/archive JSON, or import a saved JSON.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                vm.importPSNJSON()
            } label: {
                Label("Import PSN JSON…", systemImage: "square.and.arrow.down")
            }
            Button {
                vm.exportPSNJSON()
            } label: {
                Label("Export PSN JSON…", systemImage: "square.and.arrow.up")
            }
            .disabled(vm.psnLibrary == nil)
        }
        .padding()
    }

    private var leftControls: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                GroupBox("1. Sony PSN Authentication") {
                    if vm.psnConnected, let prof = vm.psnProfile {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Image(systemName: "checkmark.seal.fill")
                                    .foregroundStyle(.green)
                                Text(prof.account.onlineId.isEmpty ? prof.account.accountHex : prof.account.onlineId)
                                    .font(.headline)
                                Spacer()
                                Button("Disconnect") {
                                    vm.disconnectPSN()
                                }
                            }
                            Text("Account ID: \(prof.account.accountHex) (\(prof.account.accountId))")
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                            Text("Level \(prof.level ?? 0) · P \(prof.earnedTrophies.platinum) · G \(prof.earnedTrophies.gold) · S \(prof.earnedTrophies.silver) · B \(prof.earnedTrophies.bronze)")
                                .font(.caption)
                            if vm.psnSessionRemembered {
                                Label("Refresh token stored securely in macOS Keychain.", systemImage: "key.fill")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(6)
                    } else {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Sign in to Sony in your browser, copy your 64-character NPSSO (or the full JSON), and paste it below.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            HStack {
                                Button("1. Sony Sign-In") { vm.openSonySignIn() }
                                Button("2. Get NPSSO") { vm.openSonyNpsso() }
                            }
                            SecureField("Paste 64-char NPSSO or {\"npsso\": ...}", text: $npssoInput)
                                .textFieldStyle(.roundedBorder)
                            Button {
                                let value = npssoInput
                                npssoInput = ""
                                vm.connectPSN(npsso: value)
                            } label: {
                                Text(vm.psnBusy ? "Connecting…" : "Connect to PSN")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(vm.psnBusy || npssoInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                        .padding(6)
                    }
                }

                GroupBox("2. Fetch Complete PSN Trophy History") {
                    VStack(alignment: .leading, spacing: 10) {
                        TextField("Target Online ID (optional, blank = signed-in account)", text: $vm.targetOnlineID)
                            .textFieldStyle(.roundedBorder)
                        Toggle("Download PS5 (trophy2) titles only", isOn: $vm.psnOnlyDownload)
                            .font(.callout)
                        if let prog = vm.psnProgress {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("\(prog.phase): \(prog.currentTitleName)")
                                    .font(.caption)
                                    .lineLimit(1)
                                if prog.totalTitles > 0 {
                                    ProgressView(value: Double(prog.completedTitles), total: Double(prog.totalTitles))
                                    Text("\(prog.completedTitles) of \(prog.totalTitles) titles")
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                } else {
                                    ProgressView()
                                        .controlSize(.small)
                                }
                            }
                        }
                        HStack {
                            Button {
                                vm.fetchAllPSNTrophies()
                            } label: {
                                Label("Fetch All PSN Trophies", systemImage: "arrow.down.circle.fill")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(!vm.psnConnected || vm.psnBusy)

                            if vm.psnBusy {
                                Button("Cancel") {
                                    vm.cancelPSNDownload()
                                }
                            }
                        }
                        if let lib = vm.psnLibrary {
                            Text("Loaded \(lib.snapshots.count) title(s) · Source: \(lib.source == .authenticatedSession ? "Live PSN" : "Imported JSON")")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(6)
                }

                if let lib = vm.psnLibrary {
                    GroupBox("Loaded PSN Titles (\(lib.snapshots.count))") {
                        VStack(spacing: 6) {
                            TextField("Filter PSN titles…", text: $searchText)
                                .textFieldStyle(.roundedBorder)
                            let filtered = lib.snapshots.filter {
                                searchText.isEmpty ||
                                $0.title.name.localizedCaseInsensitiveContains(searchText) ||
                                $0.title.npCommunicationId.localizedCaseInsensitiveContains(searchText)
                            }
                            List(filtered, selection: $vm.selectedPSNSnapshotID) { snap in
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(snap.title.name)
                                            .font(.callout.weight(.medium))
                                            .lineLimit(1)
                                        Text("\(snap.title.platform) · \(snap.title.npCommunicationId) · \(snap.earnedCount)/\(snap.trophies.count)")
                                            .font(.caption2.monospaced())
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                }
                                .tag(snap.id)
                            }
                            .frame(minHeight: 240)
                        }
                        .padding(4)
                    }
                }
            }
            .padding()
        }
    }

    @ViewBuilder
    private var rightSnapshotInspector: some View {
        if let snap = vm.selectedPSNSnapshot {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(snap.title.name)
                            .font(.title2.weight(.bold))
                        Text("\(snap.title.npCommunicationId) · \(snap.title.platform) (\(snap.title.npServiceName)) · v\(snap.title.trophySetVersion)")
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    VStack(alignment: .trailing) {
                        Text("\(snap.earnedCount) / \(snap.trophies.count)")
                            .font(.title2.monospacedDigit().weight(.bold))
                        Text("PSN Earned")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                if !snap.isPS5 {
                    Label("Non-PS5 title: included for JSON archival, cannot be merged into PS5 TRPTITLE.DAT.", systemImage: "info.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
                Table(snap.trophies) {
                    TableColumn("ID") { t in
                        Text(String(format: "%02d", t.id)).font(.body.monospacedDigit())
                    }.width(42)
                    TableColumn("Trophy") { t in
                        VStack(alignment: .leading, spacing: 1) {
                            Text(t.name).font(.callout.weight(.medium))
                            if !t.description.isEmpty {
                                Text(t.description).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                    }
                    TableColumn("Grade") { t in
                        Text(t.grade.displayName).font(.caption)
                    }.width(72)
                    TableColumn("Status") { t in
                        Text(t.earned ? "Earned" : "Locked")
                            .foregroundStyle(t.earned ? .green : .secondary)
                            .font(.caption.weight(.medium))
                    }.width(64)
                    TableColumn("PSN Timestamp (UTC)") { t in
                        Text(t.earnedDateTime ?? "—")
                            .font(.caption.monospaced())
                    }.width(175)
                }
            }
            .padding()
        } else {
            VStack(spacing: 10) {
                Image(systemName: "tray")
                    .font(.system(size: 36))
                    .foregroundStyle(.secondary)
                Text("Fetch your PSN library or import a PSN JSON file to inspect games and timestamps.")
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}
