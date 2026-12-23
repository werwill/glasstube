import Foundation
import Testing
@testable import YTKit

/// El idioma del audio en videos doblados y el PoToken de TV (arreglos de la 0.7).
@Suite struct AudioTrackTests {
    static func audio(_ itag: Int, _ bitrate: Int, _ codec: String = "opus", id: String? = nil, name: String? = nil,
                      isDefault: Bool? = nil, drc: Bool = false, xtags: String? = nil) throws -> StreamFormat {
        var raw: [String: Any] = ["itag": itag, "mimeType": "audio/webm; codecs=\"\(codec)\"", "bitrate": bitrate, "isDrc": drc]
        if let id { raw["audioTrack"] = ["id": id, "displayName": name ?? id, "audioIsDefault": isDefault ?? false] as [String: Any] }
        if let xtags { raw["xtags"] = xtags }
        let data = try JSONSerialization.data(withJSONObject: raw)
        return StreamFormat(raw: try JSONDecoder().decode(RawFormat.self, from: data), kind: .audio)
    }

    /// Como los da YouTube: por itag y, dentro de cada uno, los idiomas en orden alfabético de código.
    static func dubbed() throws -> [StreamFormat] {
        let languages = [("ar.3", "Árabe"), ("de.3", "Alemán"), ("es.3", "Español"), ("fr.3", "Francés")]
        return try [(140, 130_000, "mp4a.40.2"), (249, 50_000, "opus"), (251, 140_000, "opus")].flatMap { itag, bitrate, codec in
            try languages.map { try audio(itag, bitrate, codec, id: $0.0, name: $0.1, isDefault: $0.0 == "es.3", xtags: "X-\($0.0)") }
        }
    }

    @Test func offersEachLanguageOnceWithTheDefaultFirst() throws {
        let choices = TrackSelector.audioChoices(try Self.dubbed())
        #expect(choices.map(\.trackId) == ["251:es.3", "251:de.3", "251:ar.3", "251:fr.3"])
    }

    /// Cada opción del menú lleva a su propio formato: antes `itag:140` era siempre el primero de la lista, el árabe.
    @Test func everyFormatHasItsOwnTrackId() throws {
        let formats = try Self.dubbed()
        #expect(Set(formats.map(\.trackId)).count == formats.count)
        #expect(Set(formats.map { SabrTrackKey($0) }).count == formats.count)
        #expect(formats.first { $0.trackId == "140:es.3" }?.audioTrack == "Español")
    }

    @Test func keepsTheQualityListWithASingleLanguage() throws {
        // El último es la «voz realzada»: mismo itag y sin idioma, así que no se repite en la lista.
        let formats = try [Self.audio(249, 50_000), Self.audio(251, 140_000), Self.audio(251, 141_000, drc: true, xtags: "drc"),
                           Self.audio(140, 130_000, "mp4a.40.2"), Self.audio(251, 140_000, xtags: "vb")]
        #expect(TrackSelector.audioChoices(formats).map(\.trackId) == ["251", "140", "249"])
        #expect(TrackSelector.audioChoices([]).isEmpty)
    }

    // MARK: - PoToken de TV

    @MainActor static func mint(_ results: [Result<Int, Error>]) async throws -> (length: Int, mints: Int) {
        var mints = 0
        let length = try await PoTokenWebViewProvider.mintingTrusted(length: { $0 }, log: { _ in }) { () -> Int in
            defer { mints += 1 }
            return try results[mints].get()
        }
        return (length, mints)
    }

    @MainActor @Test func mintsAgainWhileTheTokenIsNotTrusted() async throws {
        let failure = YTKitError.badResponse("webPoSignalOutput is empty")
        #expect(try await Self.mint([.success(120)]) == (120, 1))
        #expect(try await Self.mint([.success(124), .success(120)]) == (120, 2))
        // Ninguno de confianza: el más corto, con tres intentos como mucho.
        #expect(try await Self.mint([.success(128), .success(124), .success(128)]) == (124, 3))
        // Un intento extra que falla no tira el primero; si falla el primero, no hay token.
        #expect(try await Self.mint([.success(128), .failure(failure), .success(124)]) == (124, 3))
        await #expect(throws: YTKitError.self) { try await Self.mint([.failure(failure)]) }
    }
}
