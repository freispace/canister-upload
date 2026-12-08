import Foundation
import SwiftUI
import CryptoKit

enum Destination: Hashable, Codable {
    case unassigned, create, media(UUID)
}

struct Tape: Identifiable, Codable {
    var id = UUID()
    let filename: String
    let inventory: Inventory
    var destination = Destination.unassigned
    var label: String?
    var uploaded = false
    var uploadedAt: Date?
    var creating = false
    var error: String?
}

@MainActor
final class Store: ObservableObject {
    @Published var tapes: [Tape] = []
    @Published var media: [Media] = []
    @Published var environment: APIEnvironment? = nil
    @Published var filter: UUID?
    @Published var activeAsset = false
    @Published var ready = false
    @Published var refreshing = false
    @Published var uploading = false
    @Published var current: UUID?
    @Published var importing = false
    @Published var message: String?
    @Published var needsSetup = false
    @Published var showSettings = false

    private struct Saved: Codable {
        var environment: APIEnvironment?
        var filter: UUID?
        var keyFingerprint: String?
        var tapes: [Tape]
    }
    private var key = ""
    private let file = URL.applicationSupportDirectory.appending(path: "CanisterUpload/Queue.json")
    private var started = false

    var canEdit: Bool { !refreshing && !uploading }
    var hasReady: Bool { ready && tapes.contains(where: isEligible) }

    func start() async {
        guard !started else { return }
        started = true
        do {
            if FileManager.default.fileExists(atPath: file.path) {
                let saved = try JSONDecoder().decode(Saved.self, from: Data(contentsOf: file))
                environment = saved.environment
                filter = saved.filter
                tapes = saved.tapes
                for index in tapes.indices where tapes[index].creating {
                    tapes[index].error = "Creation may have succeeded. Refresh and select the existing record."
                }
                if let environment { key = try environment.key() }
                if saved.keyFingerprint != fingerprint(key) { resetPending() }
            }
        } catch { message = error.localizedDescription }
        needsSetup = key.isEmpty || environment == nil
        if !needsSetup { await refresh() }
    }

    private func fingerprint(_ key: String) -> String {
        SHA256.hash(data: Data(key.utf8)).description
    }

    func configure(_ environment: APIEnvironment, key: String, filter: UUID?) async throws {
        guard canEdit else { throw Problem("Wait for the current freispace operation to finish.") }
        try environment.saveKey(key)
        if self.environment != environment || self.key != key { resetPending() }
        self.environment = environment
        self.key = key
        self.filter = filter
        needsSetup = false
        persist()
        await refresh()
    }

    private func resetPending() {
        for index in tapes.indices where !tapes[index].uploaded {
            tapes[index].destination = .unassigned
            tapes[index].label = nil
        }
    }

    @discardableResult
    private func persist() -> Bool {
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            let saved = Saved(environment: environment, filter: filter, keyFingerprint: fingerprint(key), tapes: tapes)
            try JSONEncoder().encode(saved).write(to: file, options: .atomic)
            return true
        } catch {
            message = "Could not save the queue. \(error.localizedDescription)"
            return false
        }
    }

    func refresh() async {
        guard canEdit, let environment, !key.isEmpty else { return }
        refreshing = true
        ready = false
        defer { refreshing = false }
        let api = Freispace(environment: environment, key: key)
        do {
            let assets = try await api.assets()
            let loaded = try await api.media(asset: filter)
            activeAsset = assets.contains { $0.id == filter && $0.is_active }
            media = loaded
            ready = true
            matchTapes()
            persist()
        } catch {
            message = "Could not refresh freispace media. \(error.localizedDescription)"
        }
    }

    func add(_ urls: [URL]) async {
        guard !importing, !uploading else { return }
        importing = true
        defer { importing = false }
        let result = await Task.detached {
            var imported: [Tape] = []
            var errors: [String] = []
            for url in urls {
                do {
                    guard url.isFileURL, url.pathExtension.lowercased() == "txt" else {
                        throw Problem("Choose a .txt file.")
                    }
                    let accessed = url.startAccessingSecurityScopedResource()
                    defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                    let text = try String(contentsOf: url, encoding: .utf8)
                    imported.append(Tape(filename: url.lastPathComponent, inventory: try Inventory.parse(text)))
                } catch { errors.append("\(url.lastPathComponent): \(error.localizedDescription)") }
            }
            return (imported, errors)
        }.value
        tapes.append(contentsOf: result.0)
        if !result.1.isEmpty { message = result.1.joined(separator: "\n") }
        if ready { matchTapes() }
        persist()
    }

    private func matchTapes() {
        for index in tapes.indices where !tapes[index].uploaded && tapes[index].destination == .unassigned {
            let matches = media.filter { $0.matches(tapes[index].inventory.name) }
            if matches.count == 1, let match = matches.first {
                tapes[index].destination = .media(match.id)
                tapes[index].label = match.label
            }
        }
    }

    func select(_ destination: Destination, for id: UUID) {
        guard let index = tapes.firstIndex(where: { $0.id == id }), !tapes[index].uploaded else { return }
        tapes[index].destination = destination
        if case .media(let id) = destination {
            tapes[index].label = media.first(where: { $0.id == id })?.label
            tapes[index].creating = false
        }
        tapes[index].error = nil
        persist()
    }

    func clear() {
        tapes.removeAll()
        message = nil
        persist()
    }

    func isEligible(_ tape: Tape) -> Bool {
        guard !tape.uploaded else { return false }
        switch tape.destination {
        case .unassigned: return false
        case .create: return activeAsset && !tape.creating
        case .media(let id): return media.contains(where: { $0.id == id })
        }
    }

    func upload(only id: UUID? = nil) async {
        guard canEdit, !importing, ready, let environment else { return }
        let indices = tapes.indices.filter { index in
            isEligible(tapes[index]) && (id == nil || tapes[index].id == id)
        }
        var destinations = Set<Destination>()
        var newNames = Set<String>()
        for index in indices {
            let tape = tapes[index]
            let unique = tape.destination == .create
                ? newNames.insert(tape.inventory.name.lowercased()).inserted
                : destinations.insert(tape.destination).inserted
            guard unique else {
                message = "Multiple exports target the same record. Choose a different destination before uploading."
                return
            }
        }
        uploading = true
        defer { uploading = false; current = nil }
        let api = Freispace(environment: environment, key: key)
        for index in indices {
            current = tapes[index].id
            tapes[index].error = nil
            let inventory = tapes[index].inventory
            do {
                let id: UUID
                switch tapes[index].destination {
                case .media(let target): id = target
                case .create:
                    guard let filter else { throw Problem("Select an asset type in Settings.") }
                    tapes[index].creating = true
                    guard persist() else {
                        tapes[index].creating = false
                        throw Problem("Could not save the creation attempt.")
                    }
                    let created: Media
                    do { created = try await api.create(name: inventory.name, asset: filter) }
                    catch {
                        if let failure = error as? HTTPFailure, [400, 401, 403, 404, 409, 422, 429].contains(failure.status) {
                            tapes[index].creating = false
                            throw error
                        }
                        throw Problem("Creation may have succeeded. Refresh and select the existing record. \(error.localizedDescription)")
                    }
                    id = created.id
                    media.append(created)
                    tapes[index].destination = .media(id)
                    tapes[index].label = created.label
                    tapes[index].creating = false
                    guard persist() else { throw Problem("Could not save the new record ID. Retry to upload to this record.") }
                case .unassigned: continue
                }
                try await api.transfer(inventory, to: id)
                tapes[index].uploaded = true
                tapes[index].uploadedAt = Date()
            } catch {
                tapes[index].error = error.localizedDescription
            }
            persist()
        }
    }
}
