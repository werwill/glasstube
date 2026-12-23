import Foundation
import Observation
import YTKit

/// Cola de reproducción: lo que va después del video actual, antes de los sugeridos («Reproducir a continuación» y
/// «Agregar a la cola» de los menús, o la playlist desde la que se abrió un video). Como la `Playlist` de SmartTube: la
/// cola se reproduce siempre; la reproducción automática con sugeridos (ajuste) solo cuando la cola está vacía.
///
/// Desde la fase 7 se guarda en Application Support/Glasstube/queue.json y sigue ahí al volver a abrir la app. Va sin
/// los datos de la cuenta (el token de «No me interesa» y el menú de la TV), como en el respaldo.
@Observable
final class PlayQueue {
    private(set) var items: [MediaItem] = []
    /// De dónde salió la cola cuando es una playlist («Playlist: Blender Open Movies»); nil si se armó a mano.
    private(set) var sourceTitle: String?
    @ObservationIgnored private let fileURL: URL?
    @ObservationIgnored private var saveTask: Task<Void, Never>?

    private nonisolated struct Store: Codable {
        var title: String?
        var items: [MediaItem]
    }

    nonisolated static let defaultURL: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Glasstube", isDirectory: true).appendingPathComponent("queue.json")
    }()

    /// `fileURL` nil: solo en memoria (pruebas, y capturas con `-GTBibliotecaEnMemoria`).
    init(fileURL: URL? = nil) {
        self.fileURL = fileURL
        if let fileURL, let data = try? Data(contentsOf: fileURL), let store = try? JSONDecoder().decode(Store.self, from: data) {
            items = store.items.filter(\.isPlayable)
            sourceTitle = items.isEmpty ? nil : store.title
        }
    }

    var isEmpty: Bool { items.isEmpty }
    var next: MediaItem? { items.first }

    /// «Reproducir a continuación»: primero en la cola (si ya estaba, se mueve).
    func playNext(_ item: MediaItem) {
        guard item.isPlayable else { return }
        items.removeAll { $0.id == item.id }
        items.insert(item, at: 0)
        scheduleSave()
    }

    /// «Agregar a la cola»: al final (si ya estaba, no se repite).
    func append(_ item: MediaItem) {
        guard item.isPlayable, !items.contains(where: { $0.id == item.id }) else { return }
        items.append(item)
        scheduleSave()
    }

    func remove(_ item: MediaItem) {
        guard items.contains(where: { $0.id == item.id }) else { return }
        items.removeAll { $0.id == item.id }
        if items.isEmpty { sourceTitle = nil }
        scheduleSave()
    }

    func clear() {
        guard !items.isEmpty || sourceTitle != nil else { return }
        items = []
        sourceTitle = nil
        scheduleSave()
    }

    /// Saca el siguiente para reproducirlo.
    func popNext() -> MediaItem? {
        guard !items.isEmpty else { return nil }
        let item = items.removeFirst()
        if items.isEmpty { sourceTitle = nil }
        scheduleSave()
        return item
    }

    /// Restaurar un respaldo (fase 5b): lo que falte va al final. Con la cola vacía, también el nombre de la playlist.
    @discardableResult
    func restore(_ incoming: [MediaItem], title: String?) -> Int {
        let wasEmpty = items.isEmpty
        var added = 0
        for item in incoming where item.isPlayable && !items.contains(where: { $0.id == item.id }) {
            items.append(item)
            added += 1
        }
        if wasEmpty, added > 0 { sourceTitle = title }
        if added > 0 { scheduleSave() }
        return added
    }

    /// Al abrir un video de una playlist: la cola pasa a ser el resto de la lista (lo que viene después), como en
    /// SmartTube. Lo que se había puesto a mano se pierde, igual que al empezar otra lista en YouTube.
    func load(playlist: [MediaItem], after item: MediaItem, title: String?) {
        let playable = playlist.filter { $0.isPlayable && !$0.isShort }
        guard let index = playable.firstIndex(where: { $0.id == item.id }) else { return }
        items = Array(playable[(index + 1)...])
        sourceTitle = items.isEmpty ? nil : title
        scheduleSave()
    }

    // MARK: - Disco

    /// Guarda la cola un momento después del último cambio (varios cambios seguidos se escriben una vez). Vacía, se
    /// borra el archivo.
    private func scheduleSave() {
        guard let fileURL else { return }
        saveTask?.cancel()
        let store = Store(title: sourceTitle, items: items.map { $0.sanitizedForBackup() })
        saveTask = Task.detached(priority: .utility) {
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            Self.write(store, to: fileURL)
        }
    }

    /// Escribe ya lo pendiente (al cerrar la app, para no perder un cambio de los últimos 400 ms).
    func flush() {
        guard let fileURL, let saveTask else { return }
        saveTask.cancel()
        self.saveTask = nil
        Self.write(Store(title: sourceTitle, items: items.map { $0.sanitizedForBackup() }), to: fileURL)
    }

    private nonisolated static func write(_ store: Store, to fileURL: URL) {
        do {
            if store.items.isEmpty {
                if FileManager.default.fileExists(atPath: fileURL.path) { try FileManager.default.removeItem(at: fileURL) }
                return
            }
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(store).write(to: fileURL, options: .atomic)
        } catch {
            NSLog("Glasstube: no se pudo guardar la cola: \(error)")
        }
    }
}
