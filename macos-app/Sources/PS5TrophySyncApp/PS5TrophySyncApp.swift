import SwiftUI

@main
struct PS5TrophySyncApp: App {
    @StateObject private var vm = AppViewModel()

    var body: some Scene {
        WindowGroup {
            ContentView(vm: vm)
                .frame(minWidth: 1040, minHeight: 700)
        }
        .defaultSize(width: 1280, height: 820)
        .commands {
            CommandGroup(replacing: .newItem) {}
        }
    }
}

struct ContentView: View {
    @ObservedObject var vm: AppViewModel

    var body: some View {
        NavigationSplitView {
            List(AppSection.allCases, selection: $vm.selectedSection) { section in
                Label(section.rawValue, systemImage: section.iconName)
                    .tag(section)
            }
            .navigationSplitViewColumnWidth(min: 210, ideal: 230, max: 260)
            .safeAreaInset(edge: .bottom) {
                VStack(alignment: .leading, spacing: 6) {
                    Divider()
                    Text("Local DATs: \(vm.scanResult.records.count)")
                    Text("Catalogs: \(vm.scanResult.catalogs.count)")
                    Text("PSN Titles: \(vm.psnLibrary?.snapshots.count ?? 0)")
                    if let plan = vm.mergePlan {
                        Text("Ready to Merge: \(plan.mergeableItems.count)")
                            .foregroundStyle(.green)
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding()
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        } detail: {
            VStack(spacing: 0) {
                if let err = vm.errorMessage {
                    banner(text: err, color: .red) {
                        vm.errorMessage = nil
                    }
                } else if let msg = vm.statusMessage {
                    banner(text: msg, color: .teal) {
                        vm.statusMessage = nil
                    }
                }

                switch vm.selectedSection {
                case .localFiles:
                    LocalFilesView(vm: vm)
                case .psnData:
                    PSNImportView(vm: vm)
                case .mergePreview:
                    MergePreviewView(vm: vm)
                }
            }
        }
    }

    private func banner(text: String, color: Color, dismiss: @escaping () -> Void) -> some View {
        HStack {
            Text(text)
                .font(.callout)
                .textSelection(.enabled)
            Spacer()
            Button("Dismiss", action: dismiss)
                .buttonStyle(.borderless)
                .font(.caption)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(color.opacity(0.15))
    }
}
