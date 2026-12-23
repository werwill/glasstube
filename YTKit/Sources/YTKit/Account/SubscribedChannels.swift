import Foundation

/// Un canal de las suscripciones de la cuenta: las pestañas por canal de Suscripciones de TV
/// (`tvSecondaryNavSectionRenderer.tabs`, el `TabMediaItem` de SmartTube, que las muestra como columna de canales). Los
/// videos del canal se piden con la continuación de la pestaña (`reloadContinuationData`, como `getGroup(reloadPageKey)`
/// de SmartTube). La pestaña no trae el id del canal aparte: va dentro de sus `params` (lo mismo que hace la app de
/// Windows, `Windows/GlasstubeFFI/…/Subscriptions.swift`).
public struct SubscribedChannel: Codable, Sendable, Hashable, Identifiable {
    public var title: String
    public var thumbnails: [Thumbnail]
    /// Tiene videos que la cuenta no ha visto (`presentationStyle.style == "NEW_CONTENT"`): el punto de la app de TV.
    public var hasNewContent: Bool
    /// `content.tvSurfaceContentRenderer.continuation.reloadContinuationData.continuation`: trae los videos del canal.
    public var token: String
    /// `endpoint.browseEndpoint.params` (FEsubscriptions filtrado por el canal).
    public var params: String?
    /// El «UC…» que va en `params`, si se pudo leer.
    public var channelId: String?

    /// No cambia entre respuestas, a diferencia del token.
    public var id: String { channelId ?? params ?? title }

    public init(title: String, thumbnails: [Thumbnail], hasNewContent: Bool, token: String, params: String? = nil,
                channelId: String? = nil) {
        self.title = title
        self.thumbnails = thumbnails
        self.hasNewContent = hasNewContent
        self.token = token
        self.params = params
        self.channelId = channelId ?? params.flatMap(Self.channelId(params:))
    }

    /// `params` es un protobuf en base64 (URL, a veces con `%3D`) que lleva el id del canal en claro: «igMaChhVQ2…» → «UC…».
    public static func channelId(params: String) -> String? {
        var base64 = (params.removingPercentEncoding ?? params)
            .replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while base64.count % 4 != 0 { base64 += "=" }
        guard let data = Data(base64Encoded: base64) else { return nil }
        let text = String(decoding: data.map { (0x20..<0x7f).contains($0) ? $0 : 0x20 }, as: UTF8.self)
        guard let range = text.range(of: "UC[A-Za-z0-9_-]{22}", options: .regularExpression) else { return nil }
        return String(text[range])
    }
}

/// Saca los canales de una respuesta de FEsubscriptions de TV. Es JSON suelto (no `Node`) porque `Node` solo recorre la
/// pestaña elegida: las demás se ignoran al armar la página.
enum SubscribedChannelParser {
    /// En el orden de YouTube (el de la app de TV: primero los que tienen videos nuevos). La pestaña «Todos», sin foto ni
    /// `params`, no cuenta; tampoco una pestaña sin token, que no se podría abrir.
    static func channels(from data: Data) -> [SubscribedChannel] {
        guard let root = try? JSONSerialization.jsonObject(with: data) else { return [] }
        var tabs: [[String: Any]] = []
        collectTabs(root, into: &tabs)
        var seen = Set<String>()
        return tabs.compactMap { tab -> SubscribedChannel? in
            let endpoint = (tab["endpoint"] as? [String: Any])?["browseEndpoint"] as? [String: Any]
            let params = endpoint?["params"] as? String
            let thumbnails = thumbnails(tab["thumbnail"])
            guard params != nil || !thumbnails.isEmpty,
                  let title = text(tab["title"]), !title.isEmpty,
                  let token = reloadToken(tab["content"]) else { return nil }
            let style = (tab["presentationStyle"] as? [String: Any])?["style"] as? String
            let channel = SubscribedChannel(title: title, thumbnails: thumbnails, hasNewContent: style == "NEW_CONTENT",
                                            token: token, params: params)
            return seen.insert(channel.id).inserted ? channel : nil
        }
    }

    /// Los `tabRenderer` de cada `tvSecondaryNavSectionRenderer`, en orden.
    private static func collectTabs(_ value: Any, into tabs: inout [[String: Any]]) {
        if let object = value as? [String: Any] {
            if let section = object["tvSecondaryNavSectionRenderer"] as? [String: Any], let list = section["tabs"] as? [Any] {
                tabs += list.compactMap { ($0 as? [String: Any])?["tabRenderer"] as? [String: Any] }
                return
            }
            // Las claves de un objeto no tienen orden; las listas sí, y es donde van las secciones.
            for key in object.keys.sorted() { collectTabs(object[key] as Any, into: &tabs) }
        } else if let list = value as? [Any] {
            for child in list { collectTabs(child, into: &tabs) }
        }
    }

    /// El primer `reloadContinuationData.continuation` (o `nextContinuationData`) dentro del contenido de la pestaña.
    private static func reloadToken(_ value: Any?) -> String? {
        if let object = value as? [String: Any] {
            for key in ["reloadContinuationData", "nextContinuationData"] {
                if let token = (object[key] as? [String: Any])?["continuation"] as? String, !token.isEmpty { return token }
            }
            for key in object.keys.sorted() { if let token = reloadToken(object[key]) { return token } }
        } else if let list = value as? [Any] {
            for child in list { if let token = reloadToken(child) { return token } }
        }
        return nil
    }

    /// Texto plano, `simpleText` o `runs`.
    private static func text(_ value: Any?) -> String? {
        if let string = value as? String { return string }
        guard let object = value as? [String: Any] else { return nil }
        if let simple = object["simpleText"] as? String { return simple }
        let runs = (object["runs"] as? [[String: Any]])?.compactMap { $0["text"] as? String }
        return runs.map { $0.joined() }
    }

    /// Las fotos del canal, con `https:` delante de las que vienen como `//yt3…`.
    private static func thumbnails(_ value: Any?) -> [Thumbnail] {
        let list = (value as? [String: Any])?["thumbnails"] as? [[String: Any]] ?? []
        return list.compactMap { thumb in
            guard var url = thumb["url"] as? String, !url.isEmpty else { return nil }
            if url.hasPrefix("//") { url = "https:" + url }
            return Thumbnail(url: url, width: thumb["width"] as? Int, height: thumb["height"] as? Int)
        }
    }
}

extension YouTubeService {
    /// Los videos de un canal de las suscripciones (su pestaña en Suscripciones de TV), con la continuación de la
    /// pestaña, como SmartTube. La fila trae su propia continuación para ver más.
    public func subscribedChannelVideos(_ channel: SubscribedChannel) async throws -> BrowsePage {
        let data = try await api.post(.browse, surface: .tv, ["continuation": channel.token], auth: .required("Suscripciones"))
        var page = try await Self.parsePage(data, surface: .tv, api: .browse, kind: .subscriptions, looseTitle: channel.title)
        page.title = channel.title
        return page.mergingUntitledRows(title: channel.title)
    }
}
