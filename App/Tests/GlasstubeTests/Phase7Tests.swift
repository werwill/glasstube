import Foundation
import Testing
import YTKit
@testable import Glasstube

/// Fase 7: la cola guardada entre sesiones y la pantalla completa del modo TV como ajuste.
@MainActor
@Suite struct Phase7Tests {
    static func temporaryFile() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("glasstube-pruebas-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("queue.json")
    }

    @Test func queueSurvivesARestartWithoutAccountData() throws {
        let file = Self.temporaryFile()
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }

        let queue = PlayQueue(fileURL: file)
        var withToken = PlayQueueTests.video("a")
        withToken.feedbackToken = "TOKEN_DE_PRUEBA"
        queue.append(withToken)
        queue.append(PlayQueueTests.video("b"))
        queue.flush()

        // Al abrir de nuevo: lo mismo y en el mismo orden, sin el token de la cuenta.
        let reopened = PlayQueue(fileURL: file)
        #expect(reopened.items.map(\.id) == ["a", "b"])
        #expect(reopened.items.allSatisfy { $0.feedbackToken == nil })
        #expect(reopened.sourceTitle == nil)

        // El nombre de la playlist también vuelve.
        let list = [PlayQueueTests.video("1"), PlayQueueTests.video("2"), PlayQueueTests.video("3")]
        reopened.load(playlist: list, after: list[0], title: "Blender")
        reopened.flush()
        let again = PlayQueue(fileURL: file)
        #expect(again.items.map(\.id) == ["2", "3"])
        #expect(again.sourceTitle == "Blender")

        // Vacía, no queda archivo.
        again.clear()
        again.flush()
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(PlayQueue(fileURL: file).isEmpty)
    }

    @Test func queueWritesOnItsOwnAfterAChange() async throws {
        let file = Self.temporaryFile()
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let queue = PlayQueue(fileURL: file)
        queue.append(PlayQueueTests.video("a"))
        // Se escribe 400 ms después del último cambio.
        for _ in 0..<40 where !FileManager.default.fileExists(atPath: file.path) {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(PlayQueue(fileURL: file).items.map(\.id) == ["a"])
    }

    @Test func memoryQueueWritesNothing() {
        let queue = PlayQueue()
        queue.append(PlayQueueTests.video("a"))
        queue.flush()
        #expect(queue.items.count == 1)
    }

    @Test func tvFullScreenIsOnByDefaultAndStaysOutOfBackups() throws {
        let suite = "glasstube-pruebas-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let settings = AppSettings(defaults: defaults)
        #expect(settings.tvFullScreen)
        settings.tvFullScreen = false
        #expect(AppSettings(defaults: defaults).tvFullScreen == false)
        // Es de cada Mac: el respaldo no lo lleva.
        let json = String(decoding: try JSONEncoder().encode(settings.snapshot), as: UTF8.self)
        #expect(!json.contains("tv"))
    }
}
