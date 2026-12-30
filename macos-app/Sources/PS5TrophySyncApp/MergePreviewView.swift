import PS5TrophyCore
import SwiftUI

struct MergePreviewView: View {
    @ObservedObject var vm: AppViewModel
    @State private var filterStatus: MergeItemStatus?
    @State private var selectedItemID: String?

    var body: some View {
        VStack(spacing: 0) {
            controlsHeader
            Divider()
            if let plan = vm.mergePlan {
                summaryStrip(plan)
                Divider()
                HSplitView {
                    gamesList(plan)
                        .frame(minWidth: 340, idealWidth: 400)
                    itemDiffDetail(plan)
                        .frame(minWidth: 440)
                }
            } else {
                missingInputsView
            }
        }
    }

    private var controlsHeader: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Multi-Game Merge Preview & Safe Dual Export")
                    .font(.headline)
                Text("Reviews every matched NPWR title before writing separate backup/ and modified/ folders.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if !vm.scanResult.profiles.isEmpty {
                Picker("Target Profile", selection: Binding(
                    get: { vm.selectedProfileID ?? "" },
                    set: {
                        vm.selectedProfileID = $0
                        vm.recomputeMergePlan()
                    }
                )) {
                    ForEach(vm.scanResult.profiles) { p in
                        Text("\(p.uid) (\(p.accountHex))").tag(p.id)
                    }
                }
                .frame(maxWidth: 260)
            }
            Picker("Shared Dates", selection: Binding(
                get: { vm.datePolicy },
                set: {
                    vm.datePolicy = $0
                    vm.recomputeMergePlan()
                }
            )) {
                ForEach(MergeDatePolicy.allCases, id: \.self) { policy in
                    Text(policy.displayTitle).tag(policy)
                }
            }
            .frame(maxWidth: 250)
            Button {
                vm.exportBackupAndModified()
            } label: {
                Label("Export Backup & Modified…", systemImage: "externaldrive.badge.plus")
            }
            .buttonStyle(.borderedProminent)
            .disabled((vm.mergePlan?.mergeableItems.isEmpty ?? true))
        }
        .padding()
    }

    private func summaryStrip(_ plan: ProfileMergePlan) -> some View {
        VStack(spacing: 8) {
            HStack(spacing: 16) {
                statPill("Ready to Merge", value: "\(plan.mergeableItems.count)", color: .green)
                statPill("Trophies to Add", value: "+\(plan.totalTrophiesAdded)", color: .teal)
                statPill("Local-Only Kept", value: "\(plan.totalLocalOnlyTrophiesPreserved)", color: .blue)
                statPill("Conflicts Kept Local", value: "\(plan.totalConflictsPreserved)", color: .secondary)
                statPill("Needs PS5 Launch", value: "\(plan.items.filter { $0.status == .missingLocalDat }.count)", color: .orange)
                statPill("Non-PS5 Skipped", value: "\(plan.items.filter { $0.status == .unsupportedPlatform }.count)", color: .secondary)
                Spacer()
                if vm.lastExportSummary != nil {
                    Button {
                        vm.revealExportInFinder()
                    } label: {
                        Label("Reveal Export in Finder", systemImage: "folder.fill")
                    }
                }
            }
            HStack(spacing: 6) {
                filterChip(title: "All (\(plan.items.count))", status: nil)
                filterChip(title: "Ready (\(plan.items.filter { $0.status == .readyToMerge }.count))", status: .readyToMerge)
                filterChip(title: "Up to Date (\(plan.items.filter { $0.status == .upToDate }.count))", status: .upToDate)
                filterChip(title: "Needs Launch (\(plan.items.filter { $0.status == .missingLocalDat }.count))", status: .missingLocalDat)
                filterChip(title: "Local-Only (\(plan.items.filter { $0.status == .localOnly }.count))", status: .localOnly)
                filterChip(title: "Non-PS5 (\(plan.items.filter { $0.status == .unsupportedPlatform }.count))", status: .unsupportedPlatform)
                Spacer()
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
    }

    private func statPill(_ label: String, value: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label).font(.caption2).foregroundStyle(.secondary)
            Text(value).font(.headline.monospacedDigit()).foregroundStyle(color)
        }
    }

    private func filterChip(title: String, status: MergeItemStatus?) -> some View {
        Button(title) {
            filterStatus = status
        }
        .buttonStyle(.bordered)
        .tint(filterStatus == status ? .accentColor : .secondary)
        .controlSize(.small)
    }

    private func gamesList(_ plan: ProfileMergePlan) -> some View {
        let filtered = plan.items.filter { filterStatus == nil || $0.status == filterStatus }
        return List(filtered, selection: $selectedItemID) { item in
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(item.titleName)
                        .font(.callout.weight(.semibold))
                        .lineLimit(1)
                    Spacer()
                    statusBadge(item.status)
                }
                Text("\(item.npwr) · \(item.platform)")
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
                Text(item.detailMessage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            .padding(.vertical, 2)
            .tag(item.id)
        }
    }

    @ViewBuilder
    private func itemDiffDetail(_ plan: ProfileMergePlan) -> some View {
        let selected = plan.items.first { $0.id == selectedItemID } ?? plan.items.first
        if let item = selected {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.titleName).font(.title2.weight(.bold))
                        Text("\(item.npwr) · \(item.status.displayLabel)")
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    statusBadge(item.status)
                }

                Text(item.detailMessage)
                    .font(.callout)

                if let res = item.mergeResult {
                    GroupBox("DAT Integrity & Path Summary") {
                        Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 4) {
                            GridRow {
                                Text("Earned Count:").foregroundStyle(.secondary)
                                Text("\(res.before.earned) → \(res.after.earned) / \(res.after.total)").font(.body.monospacedDigit().weight(.semibold))
                                Text("Changed Blocks:").foregroundStyle(.secondary)
                                Text("\(res.metadata.changedBlocks) / \(res.after.blocks) SHA-256 blocks (\(res.changedBytes) bytes)").font(.body.monospacedDigit())
                            }
                            GridRow {
                                Text("Output Path:").foregroundStyle(.secondary)
                                Text("/\(item.localRecord?.consoleRelativePath ?? "")")
                                    .font(.caption.monospaced())
                                    .gridCellColumns(3)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(4)
                    }

                    if !res.metadata.added.isEmpty {
                        Text("Trophies to Unlock (\(res.metadata.added.count))")
                            .font(.headline)
                        Table(res.metadata.added) {
                            TableColumn("ID") { t in
                                Text(String(format: "%02d", t.id)).font(.body.monospacedDigit())
                            }.width(42)
                            TableColumn("Trophy") { t in
                                Text(t.name).font(.callout)
                            }
                            TableColumn("Grade") { t in
                                Text(t.grade.displayName).font(.caption)
                            }.width(72)
                            TableColumn("Original PSN Timestamp (UTC)") { t in
                                Text(t.earnedDateTime).font(.caption.monospaced())
                            }.width(185)
                        }
                    }

                    if !res.metadata.datesUpdated.isEmpty {
                        Text("Shared Timestamp Replacements (\(res.metadata.datesUpdated.count))")
                            .font(.headline)
                        Table(res.metadata.datesUpdated) {
                            TableColumn("ID") { t in
                                Text(String(format: "%02d", t.id)).font(.body.monospacedDigit())
                            }.width(42)
                            TableColumn("Trophy") { t in
                                Text(t.name).font(.callout)
                            }
                            TableColumn("Local Timestamp") { t in
                                Text(t.localDateTime ?? "—").font(.caption.monospaced())
                            }.width(175)
                            TableColumn("PSN Timestamp") { t in
                                Text(t.psnDateTime).font(.caption.monospaced())
                            }.width(175)
                        }
                    }
                }
                Spacer(minLength: 0)
            }
            .padding()
        } else {
            Text("Select a game to inspect its merge diff.")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func statusBadge(_ status: MergeItemStatus) -> some View {
        let color: Color = switch status {
        case .readyToMerge: .green
        case .upToDate: .teal
        case .missingLocalDat, .missingCatalog: .orange
        case .accountMismatch, .incompatible: .red
        case .unsupportedPlatform: .secondary
        case .localOnly: .blue
        }
        return Text(status.displayLabel)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(color.opacity(0.16))
            .foregroundStyle(color)
            .clipShape(Capsule())
    }

    private var missingInputsView: some View {
        VStack(spacing: 12) {
            Image(systemName: "arrow.triangle.merge")
                .font(.system(size: 40))
                .foregroundStyle(.secondary)
            Text("Load both your local PS5 backup (Step 1) and your PSN trophy library or JSON (Step 2) to generate the multi-game merge preview.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .frame(maxWidth: 500)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
