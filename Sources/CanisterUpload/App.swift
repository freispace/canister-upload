import SwiftUI
import UniformTypeIdentifiers

@main
struct CanisterUploadApp: App {
    @StateObject private var store = Store()

    var body: some Scene {
        Window("Canister Upload", id: "main") {
            MainView(store: store)
                .frame(minWidth: 680, minHeight: 420)
                .task { await store.start() }
        }
        .commands {
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") { store.showSettings = true }
                    .keyboardShortcut(",", modifiers: .command)
                    .disabled(store.showSettings)
            }
        }
    }
}

struct MainView: View {
    private enum FileSort: String, CaseIterable {
        case uploaded = "Uploaded"
        case name = "Name"
        case size = "Size"
    }

    @ObservedObject var store: Store
    @State private var hovering = false
    @State private var choosing = false
    @State private var confirmUpload = false
    @State private var retryID: UUID?
    @State private var fileSort = FileSort.uploaded
    @State private var ascending = false

    private var sortedTapes: [Tape] {
        let rows = store.tapes.map { tape in
            (tape: tape, bytes: fileSort == .size ? (try? Inventory.bytes(tape.inventory.size)) ?? 0 : 0)
        }
        return rows.sorted { lhs, rhs in
            let first = ascending ? lhs : rhs
            let second = ascending ? rhs : lhs
            switch fileSort {
            case .uploaded:
                if first.tape.uploaded != second.tape.uploaded {
                    return !first.tape.uploaded
                }
                return (first.tape.uploadedAt ?? .distantPast) < (second.tape.uploadedAt ?? .distantPast)
            case .name:
                return first.tape.filename.localizedStandardCompare(second.tape.filename) == .orderedAscending
            case .size:
                return first.bytes < second.bytes
            }
        }.map(\.tape)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(store.environment?.rawValue ?? "Connect to freispace")
                    .font(.headline)
                Spacer()
                if store.refreshing || store.importing { ProgressView().controlSize(.small) }
                Button("Add Files…") { choosing = true }.disabled(store.uploading || store.importing)
                Button("Refresh") { Task { await store.refresh() } }.disabled(!store.canEdit || store.needsSetup)
                Button("Clear List") { store.clear() }.disabled(store.tapes.isEmpty || store.uploading || store.importing)
                Button("Upload") { retryID = nil; confirmUpload = true }
                    .buttonStyle(.borderedProminent)
                    .disabled(!store.hasReady || !store.canEdit || store.importing)
            }
            if let message = store.message {
                HStack(alignment: .top) {
                    ScrollView { Text(message).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled) }
                        .frame(maxHeight: 90)
                    Button("Dismiss") { store.message = nil }
                }
            }
            if store.tapes.isEmpty {
                ContentUnavailableView("Drop Canister exports here", systemImage: "externaldrive",
                                       description: Text("Add one or more .txt files to map their tapes to freispace."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HStack {
                    Spacer()
                    Picker("Sort by", selection: $fileSort) {
                        ForEach(FileSort.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    Button {
                        ascending.toggle()
                    } label: {
                        Label(ascending ? "Ascending" : "Descending",
                              systemImage: ascending ? "arrow.up" : "arrow.down")
                            .labelStyle(.iconOnly)
                    }
                    .help(ascending ? "Sort descending" : "Sort ascending")
                }
                let rows = sortedTapes
                List(rows) { tape in
                    HStack(alignment: .top, spacing: 16) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(tape.inventory.name).font(.headline)
                            HStack(spacing: 4) {
                                Text(tape.filename)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                    .help(tape.filename)
                                Text("· \(tape.inventory.size) · \(tape.inventory.count.formatted()) files")
                                    .fixedSize(horizontal: true, vertical: false)
                            }
                            if let error = tape.error { Text(error).font(.caption).foregroundStyle(.red).textSelection(.enabled) }
                        }
                        Spacer()
                        VStack(alignment: .trailing) {
                            destination(tape)
                            if tape.error != nil && store.ready && store.isEligible(tape) {
                                Button("Retry") { retryID = tape.id; confirmUpload = true }
                                    .disabled(!store.canEdit || store.importing)
                            }
                        }
                    }
                    .padding(.vertical, 6)
                    .overlay(alignment: .bottom) {
                        if tape.id != rows.last?.id {
                            Divider().allowsHitTesting(false)
                        }
                    }
                    .listRowSeparator(.hidden)
                }
                .listStyle(.plain)
            }
            Text("Rounded export sizes are uploaded as decimal byte estimates.").font(.caption).foregroundStyle(.secondary)
        }
        .padding()
        .overlay {
            if hovering { RoundedRectangle(cornerRadius: 12).strokeBorder(Color.accentColor, lineWidth: 3).allowsHitTesting(false) }
        }
        .onDrop(of: [.fileURL], isTargeted: $hovering, perform: drop)
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.plainText], allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls): Task { await store.add(urls) }
            case .failure(let error): store.message = error.localizedDescription
            }
        }
        .onChange(of: store.needsSetup) { _, setup in
            if setup { store.showSettings = true }
        }
        .sheet(isPresented: $store.showSettings) {
            SettingsView(store: store)
        }
        .confirmationDialog("Upload to \(store.environment?.rawValue ?? "freispace")?", isPresented: $confirmUpload, titleVisibility: .visible) {
            Button("Upload Inventories") { Task { await store.upload(only: retryID) } }
        } message: {
            Text("The file inventory on each selected record will be updated.")
        }
    }

    @ViewBuilder
    private func destination(_ tape: Tape) -> some View {
        if tape.uploaded {
            VStack(alignment: .trailing) {
                Label("Uploaded", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    .help(tape.uploadedAt?.formatted(date: .abbreviated, time: .shortened) ?? "Uploaded")
                Text(tape.label ?? "").font(.caption)
            }
        } else if store.current == tape.id {
            ProgressView("Uploading…").controlSize(.small)
        } else {
            Picker("Destination", selection: Binding(get: { tape.destination }, set: { store.select($0, for: tape.id) })) {
                Text("Choose media…").tag(Destination.unassigned)
                if store.activeAsset && !tape.creating || tape.destination == .create {
                    Text(tape.creating ? "Creation needs review" : "Create New").tag(Destination.create)
                        .disabled(tape.creating || !store.activeAsset)
                }
                if case .media(let id) = tape.destination, !store.media.contains(where: { $0.id == id }) {
                    Text("\(tape.label ?? "Media") (unavailable)").tag(tape.destination)
                }
                ForEach(store.media) { item in
                    Text(item.label).tag(Destination.media(item.id))
                }
            }
            .labelsHidden()
            .frame(width: 260)
            .disabled(!store.ready || !store.canEdit)
        }
    }

    private func drop(_ providers: [NSItemProvider]) -> Bool {
        guard !store.uploading, !store.importing, !providers.isEmpty else { return false }
        Task {
            var urls: [URL] = []
            for provider in providers {
                let url = await withCheckedContinuation { (continuation: CheckedContinuation<URL?, Never>) in
                    _ = provider.loadObject(ofClass: NSURL.self) { item, _ in continuation.resume(returning: item as? URL) }
                }
                if let url { urls.append(url) }
            }
            if urls.isEmpty { store.message = "No readable files were dropped." }
            else { await store.add(urls) }
        }
        return true
    }
}

struct SettingsView: View {
    @ObservedObject var store: Store
    @Environment(\.dismiss) private var dismiss
    @State private var environment = APIEnvironment.production
    @State private var key = ""
    @FocusState private var keyFocused: Bool
    @State private var asset: UUID?
    @State private var assets: [Asset] = []
    @State private var tested = false
    @State private var busy = false
    @State private var status = ""
    @State private var initialized = false
    @State private var connectionError = ""

    var body: some View {
        Form {
            Picker("Environment", selection: $environment) {
                ForEach(APIEnvironment.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .onChange(of: environment) { _, _ in
                guard initialized else { return }
                Task { await loadSavedKey() }
            }
            LabeledContent("API key") {
                HStack {
                    SecureField("API key", text: Binding(get: { key }, set: {
                        key = $0
                        tested = false
                        assets = []
                        status = ""
                        connectionError = ""
                    }))
                        .labelsHidden()
                        .focused($keyFocused)
                        .onChange(of: keyFocused) { wasFocused, isFocused in
                            if wasFocused && !isFocused && !normalizedKey.isEmpty {
                                Task { await test() }
                            }
                        }
                    Button("Test") { Task { await test() } }
                        .disabled(normalizedKey.isEmpty)
                }
            }
            Picker("Asset type filter", selection: $asset) {
                Text("All asset types").tag(nil as UUID?)
                ForEach(assets) { item in
                    Text(item.is_active ? item.name : "\(item.name) (inactive)").tag(Optional(item.id))
                }
            }
            .disabled(!tested)
            Text("Create New uses the selected active asset type.").font(.caption).foregroundStyle(.secondary)
            if !connectionError.isEmpty { Text(connectionError).textSelection(.enabled) }
            HStack {
                if busy { ProgressView().controlSize(.small) }
                if !status.isEmpty { Text(status).lineLimit(1) }
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save") {
                    Task {
                        guard tested, !busy else { return }
                        busy = true
                        defer { busy = false }
                        do {
                            try await store.configure(environment, key: normalizedKey, filter: asset)
                            dismiss()
                        } catch { connectionError = error.localizedDescription }
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(.blue)
                .disabled(!tested || !store.canEdit)
                .keyboardShortcut(.defaultAction)
            }
        }
        .disabled(busy)
        .padding(24)
        .frame(width: 480)
        .task {
            guard !initialized else { return }
            environment = store.environment ?? .production
            await loadSavedKey()
            initialized = true
        }
    }

    private func loadSavedKey() async {
        tested = false
        assets = []
        status = ""
        connectionError = ""
        asset = environment == store.environment ? store.filter : nil
        do {
            key = try environment.key()
            if !normalizedKey.isEmpty { await test(checkConnection: false) }
        } catch {
            key = ""
            connectionError = error.localizedDescription
        }
    }

    private var normalizedKey: String {
        key.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func test(checkConnection: Bool = true) async {
        guard !busy, !normalizedKey.isEmpty else { return }
        busy = true
        tested = false
        status = ""
        connectionError = ""
        defer { busy = false }
        let api = Freispace(environment: environment, key: normalizedKey)
        do {
            if checkConnection { try await api.test() }
            assets = try await api.assets()
            if !assets.contains(where: { $0.id == asset }) { asset = nil }
            status = "Connected to \(environment.rawValue)."
            tested = true
        } catch { connectionError = error.localizedDescription }
    }
}
