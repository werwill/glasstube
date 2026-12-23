import AppKit
import SwiftUI
import YTKit

/// Canal: cabecera (banner, avatar, nombre, suscriptores) y sus pestañas (Inicio, Videos, Shorts, En vivo,
/// Playlists…), cada una paginada con `continueGroup`.
struct ChannelView: View {
    let channelId: String
    let fallbackTitle: String?

    @Environment(AppModel.self) private var model
    @Environment(LocalLibrary.self) private var library
    @Environment(AccountModel.self) private var accounts
    @Environment(ChannelGroupStore.self) private var groups
    @ViewState private var page: ChannelPage?
    /// Con cuenta: suscripción al canal (nil mientras no se sabe).
    @ViewState private var subscribed: Bool?
    @ViewState private var subscribeParams: String?
    @ViewState private var tab: ChannelTab.Kind = .home
    @ViewState private var failure: String?
    @ViewState private var loadingMore = false
    @ViewState private var width: CGFloat = 1100
    @ViewState private var grid = GridFocus()
    @FocusState private var gridFocused: Bool

    /// Pestañas que se pueden navegar (Publicaciones y Tienda no traen videos).
    private static let navigable: Set<ChannelTab.Kind> = [.home, .videos, .shorts, .live, .playlists, .releases, .podcasts, .courses, .shows]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                header
                if let page, tabs(of: page).count > 1 {
                    Picker("Pestaña del canal", selection: tabBinding) {
                        ForEach(tabs(of: page), id: \.kind) { tab in
                            Text(tab.title).tag(tab.kind)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                }
                content
            }
            .padding(.horizontal, GridMetrics.pagePadding)
            .padding(.top, 8)
            .padding(.bottom, 36)
            .onGeometryChange(for: CGFloat.self) { $0.size.width - GridMetrics.pagePadding * 2 } action: { width = $0 }
        }
        .scrollEdgeEffectStyle(.soft, for: .top)
        .modifier(GridKeyboardNavigation(sections: rows.map { ($0.items, columns(for: $0.items)) }, grid: grid, isFocused: $gridFocused) { model.open($0) })
        .task(id: TaskKey(tab: tab, reload: model.reloadToken)) { await load() }
    }

    private struct TaskKey: Hashable {
        var tab: ChannelTab.Kind
        var reload: Int
    }

    private var tabBinding: Binding<ChannelTab.Kind> {
        Binding(get: { tab }, set: { newValue in
            guard newValue != tab else { return }
            tab = newValue
        })
    }

    private func tabs(of page: ChannelPage) -> [ChannelTab] {
        page.tabs.filter { Self.navigable.contains($0.kind) }
    }

    @ViewBuilder
    private var header: some View {
        VStack(alignment: .leading, spacing: 18) {
            if let banner = page?.banner, !banner.isEmpty {
                RemoteImage(urls: MediaItemImages.urls(banner, width: 2048))
                    .aspectRatio(6.2, contentMode: .fit)
                    .clipShape(.rect(cornerRadius: thumbnailRadius))
                    .accessibilityHidden(true)
            }
            HStack(spacing: 18) {
                RemoteImage(urls: MediaItemImages.avatar(page?.avatar ?? []))
                    .frame(width: 96, height: 96)
                    .clipShape(.circle)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(page?.title ?? fallbackTitle ?? String(localized: "Canal"))
                        .font(.system(size: 30, weight: .bold))
                        .accessibilityAddTraits(.isHeader)
                    Text([page?.handle, page?.subscriberCountText, page?.videoCountText].compactMap { $0 }.joined(separator: " · "))
                        .font(.system(size: 14))
                        .foregroundStyle(.secondary)
                    if let description = page?.description, !description.isEmpty {
                        Text(description)
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .frame(maxWidth: 640, alignment: .leading)
                    }
                }
                Spacer()
                // Controles de la cabecera en un solo contenedor de vidrio: grupos, suscribirse y más. El menú de grupos va
                // primero para que, al abrirse hacia la derecha, quepa en la ventana.
                GlassEffectContainer(spacing: 8) {
                    HStack(spacing: 8) {
                        groupMenu
                        subscribeButton
                        moreMenu
                    }
                    .controlSize(.large)
                }
                .fixedSize()
            }
            if isBlocked {
                Label("Bloqueaste este canal: sus videos no aparecen en Glasstube.", systemImage: "nosign")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
    }

    /// El canal de la página para grupos, suscripciones de esta Mac y bloqueos.
    private var channel: GroupChannel {
        GroupChannel(id: page?.channelId ?? channelId, title: page?.title ?? fallbackTitle,
                     avatarURL: page?.avatar.best(forWidth: 88)?.url)
    }

    private var isBlocked: Bool { library.isBlocked(channelId: page?.channelId ?? channelId) }

    /// Con cuenta, la suscripción de YouTube; sin cuenta, la de esta Mac (sus videos llegan por RSS a Suscripciones).
    @ViewBuilder
    private var subscribeButton: some View {
        if accounts.isSignedIn {
            Group {
                if subscribed == true {
                    Button("Suscrito", systemImage: "checkmark") { toggleSubscription() }
                        .buttonStyle(.glass)
                } else {
                    Button("Suscribirse") { toggleSubscription() }
                        .buttonStyle(.glassProminent)
                }
            }
            .disabled(subscribed == nil)
            .help(subscribed == true ? "Cancelar la suscripción" : "Suscribirse con tu cuenta")
            .task(id: TaskKey(tab: .home, reload: model.reloadToken)) { await loadSubscription() }
        } else if groups.isSubscribed(channel.id) {
            Button("Suscrito en esta Mac", systemImage: "checkmark") { model.toggleLocalSubscription(channel) }
                .buttonStyle(.glass)
                .disabled(!ChannelGroupImport.isChannelId(channel.id))
                .help("Dejar de seguirlo en esta Mac")
        } else {
            Button("Suscribirse") { model.toggleLocalSubscription(channel) }
                .buttonStyle(.glassProminent)
                .disabled(!ChannelGroupImport.isChannelId(channel.id))
                .help("Sin cuenta: se guarda en esta Mac y sus videos nuevos llegan a Suscripciones por RSS")
        }
    }

    private var groupMenu: some View {
        Menu {
            GroupMembershipItems(channel: channel)
        } label: {
            // Solo texto: el botón de menú de macOS pega el ícono al título.
            Text(groups.groups(containing: channel.id).isEmpty ? "Agregar a un grupo" : "En \(groupCountText)")
        }
        .menuStyle(.button)
        .buttonStyle(.glass)
        .menuIndicator(.hidden)
        .disabled(!ChannelGroupImport.isChannelId(channel.id))
        .help("Agregar el canal a uno de tus grupos")
    }

    private var groupCountText: String {
        let count = groups.groups(containing: channel.id).count
        return count == 1 ? (groups.groups(containing: channel.id).first?.title ?? String(localized: "1 grupo")) : String(localized: "\(count) grupos")
    }

    private var moreMenu: some View {
        Menu {
            if isBlocked {
                Button("Desbloquear canal", systemImage: "checkmark.circle") { model.unblockChannel(id: channel.id) }
            } else {
                Button("Bloquear canal", systemImage: "nosign") { model.blockChannel(id: channel.id, name: channel.displayName) }
            }
            if let url = URL(string: "https://www.youtube.com/channel/\(channel.id)") {
                Divider()
                ShareLink(item: url, subject: Text(channel.displayName)) {
                    Label("Compartir…", systemImage: "square.and.arrow.up")
                }
                Button("Copiar enlace", systemImage: "link") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(url.absoluteString, forType: .string)
                }
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 15, weight: .semibold))
                .frame(width: 28, height: 28)
                .accessibilityLabel("Más opciones del canal")
        }
        .menuStyle(.button)
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        .menuIndicator(.hidden)
        .help("Bloquear, compartir o copiar el enlace del canal")
    }

    private func loadSubscription() async {
        guard let state = try? await model.service.subscriptionState(channelId: channelId) else { return }
        subscribed = state.isSubscribed
        subscribeParams = state.params
    }

    /// Optimista: cambia de inmediato y vuelve si YouTube no lo acepta.
    private func toggleSubscription() {
        guard let current = subscribed else { return }
        let id = page?.channelId ?? channelId
        subscribed = !current
        let params = subscribeParams
        let name = page?.title ?? fallbackTitle ?? String(localized: "el canal")
        Task {
            do {
                if current {
                    try await model.service.unsubscribe(channelId: id)
                } else {
                    try await model.service.subscribe(channelId: id, params: params)
                }
                model.show(banner: current ? String(localized: "Cancelaste la suscripción a \(name)") : String(localized: "Te suscribiste a \(name)"))
            } catch {
                subscribed = current
                model.show(banner: String(localized: "YouTube no aceptó el cambio: \(AccountModel.describe(error))"))
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        if page != nil, isBlocked {
            ContentUnavailableView {
                Label("Canal bloqueado", systemImage: "nosign")
            } description: {
                Text("Sus videos no aparecen en ningún feed, en la búsqueda ni en los sugeridos.")
            } actions: {
                Button("Desbloquear") { model.unblockChannel(id: channel.id) }
                    .buttonStyle(.glass)
            }
            .frame(maxWidth: .infinity, minHeight: 260)
        } else if page != nil {
            if rows.isEmpty {
                ContentUnavailableView("Esta pestaña está vacía", systemImage: "rectangle.on.rectangle.slash")
                    .frame(minHeight: 240)
            }
            ForEach(rows.indices, id: \.self) { index in
                CardSection(title: rows[index].title, items: rows[index].items, section: index, grid: grid,
                            shortsAsGrid: tab == .shorts)
                if index == rows.count - 1, rows[index].continuation != nil || page?.content.continuation != nil {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                        .padding()
                        .onAppear { Task { await loadMore() } }
                }
            }
        } else if let failure {
            LoadStateView(state: .failed(failure)) { Task { await load() } }
        } else {
            LoadStateView(state: .loading)
        }
    }

    /// Las filas de la pestaña sin lo oculto (un canal bloqueado muestra el aviso en su lugar).
    private var rows: [MediaGroup] {
        guard let page, !isBlocked else { return [] }
        return page.content.groups.compactMap { group in
            var group = group
            group.items = library.visible(group.items)
            return group.items.isEmpty ? nil : group
        }
    }

    private func columns(for items: [MediaItem]) -> Int {
        guard items.allSatisfy(\.isShort) else { return GridMetrics.columns(for: width) }
        return tab == .shorts ? GridMetrics.columns(for: width, minimum: GridMetrics.shortWidth) : items.count
    }

    private func load() async {
        failure = nil
        do {
            let loaded = try await model.service.channel(channelId, tab: tab)
            withAnimation(Motion.animation(.smooth)) { page = loaded }
            if let name = loaded.title {
                // Spotlight: el canal abierto (fase 4).
                model.spotlight.index(channel: loaded.channelId, name: name, avatar: loaded.avatar,
                                      detail: loaded.subscriberCountText ?? loaded.handle)
                // Nombre y foto para los grupos y suscripciones de esta Mac en que esté (los importados solo traen el id).
                groups.update(channel: GroupChannel(id: loaded.channelId, title: name, avatarURL: loaded.avatar.best(forWidth: 88)?.url))
            }
            if let selected = loaded.selectedTab, selected != tab, tab == .home { tab = selected }
            if !model.searchFieldFocused {
                try? await Task.sleep(for: .milliseconds(100))
                model.focusContent()
            }
        } catch where error.isCancellation {
        } catch {
            failure = AccountModel.describe(error)
        }
    }

    private func loadMore() async {
        guard !loadingMore, var current = page else { return }
        loadingMore = true
        defer { loadingMore = false }
        do {
            if let index = current.content.groups.lastIndex(where: { $0.continuation != nil }) {
                let more = try await model.service.continueGroup(current.content.groups[index])
                current.content.groups[index].items += more.items
                current.content.groups[index].continuation = more.items.isEmpty ? nil : more.continuation
            } else if let continuation = current.content.continuation {
                let more = try await model.service.continuePage(continuation)
                current.content.groups += more.groups
                current.content.continuation = more.groups.isEmpty ? nil : more.continuation
            }
        } catch {
            if let index = current.content.groups.lastIndex(where: { $0.continuation != nil }) {
                current.content.groups[index].continuation = nil
            } else {
                current.content.continuation = nil
            }
        }
        page = current
    }
}

/// De dónde salen Historial y Playlists cuando hay sesión.
enum LibraryScope: String, CaseIterable, Identifiable {
    case youtube, mac
    var id: String { rawValue }
    var title: String { self == .youtube ? "YouTube" : String(localized: "Esta Mac") }
}

/// Selector YouTube / Esta Mac junto al título.
struct LibraryScopePicker: View {
    @Binding var scope: LibraryScope

    var body: some View {
        Picker("Origen", selection: $scope) {
            ForEach(LibraryScope.allCases) { Text($0.title).tag($0) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
    }
}

/// Historial: con sesión, el de la cuenta de YouTube (FEhistory, agrupado por día); siempre, el de esta Mac.
struct HistoryView: View {
    @Environment(AccountModel.self) private var accounts
    @AppStorage("historyScope") private var scope = LibraryScope.youtube

    var body: some View {
        if accounts.isSignedIn && scope == .youtube {
            BrowseView(source: .history, accessory: AnyView(LibraryScopePicker(scope: $scope)))
        } else {
            LocalHistoryView(scope: accounts.isSignedIn ? $scope : nil)
        }
    }
}

/// Historial local: lo reproducido en esta Mac, con su progreso.
struct LocalHistoryView: View {
    var scope: Binding<LibraryScope>?
    @Environment(AppModel.self) private var model
    @Environment(LocalLibrary.self) private var library
    @ViewState private var width: CGFloat = 1100
    @ViewState private var confirmClear = false
    @ViewState private var grid = GridFocus()
    @FocusState private var gridFocused: Bool

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                HStack(alignment: .firstTextBaseline) {
                    PageHeader(title: String(localized: "Historial"), subtitle: scope == nil
                               ? String(localized: "Lo que has visto en esta Mac. Inicia sesión para ver también el historial de tu cuenta de YouTube.")
                               : String(localized: "Lo que has visto en esta Mac."))
                    if !library.history.isEmpty {
                        Button("Borrar historial…", role: .destructive) { confirmClear = true }
                    }
                    if let scope { LibraryScopePicker(scope: scope) }
                }
                if library.history.isEmpty {
                    ContentUnavailableView("Todavía no has visto nada", systemImage: "clock",
                                           description: Text("Los videos que reproduzcas aparecerán aquí con su progreso."))
                        .frame(minHeight: 300)
                } else {
                    CardSection(title: nil, items: library.history.map(\.item), section: 0, grid: grid,
                                progress: { library.progress(for: $0.videoId) })
                }
            }
            .padding(.horizontal, GridMetrics.pagePadding)
            .padding(.top, 8)
            .padding(.bottom, 36)
            .onGeometryChange(for: CGFloat.self) { $0.size.width - GridMetrics.pagePadding * 2 } action: { width = $0 }
        }
        .scrollEdgeEffectStyle(.soft, for: .top)
        .modifier(GridKeyboardNavigation(sections: [(library.history.map(\.item), GridMetrics.columns(for: width))], grid: grid, isFocused: $gridFocused) { model.open($0) })
        .confirmationDialog("¿Borrar el historial de esta Mac?", isPresented: $confirmClear) {
            Button("Borrar historial", role: .destructive) { library.clearHistory() }
        }
    }
}

/// Playlists: con sesión, las de la cuenta (FEplaylist_aggregation: propias, guardadas, Ver más tarde y Me gusta);
/// siempre, "Ver más tarde" de esta Mac.
struct PlaylistsView: View {
    @Environment(AccountModel.self) private var accounts
    @AppStorage("playlistsScope") private var scope = LibraryScope.youtube

    var body: some View {
        if accounts.isSignedIn && scope == .youtube {
            BrowseView(source: .library, accessory: AnyView(LibraryScopePicker(scope: $scope)))
        } else {
            LocalPlaylistsView(scope: accounts.isSignedIn ? $scope : nil)
        }
    }
}

/// "Ver más tarde" de esta Mac.
struct LocalPlaylistsView: View {
    var scope: Binding<LibraryScope>?
    @Environment(AppModel.self) private var model
    @Environment(LocalLibrary.self) private var library
    @ViewState private var width: CGFloat = 1100
    @ViewState private var grid = GridFocus()
    @FocusState private var gridFocused: Bool

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                HStack(alignment: .firstTextBaseline) {
                    PageHeader(title: String(localized: "Playlists"))
                    if let scope { LibraryScopePicker(scope: scope) }
                }
                CardSection(title: String(localized: "Ver más tarde · en esta Mac"), items: library.watchLater.map(\.item), section: 0, grid: grid)
                if library.watchLater.isEmpty {
                    Text("Usa «Ver más tarde» en el banner o en el menú de un video para guardarlo aquí.")
                        .foregroundStyle(.secondary)
                }
                if scope == nil {
                    SignInNotice(what: String(localized: "Tus playlists de YouTube"), symbol: "list.and.film")
                }
            }
            .padding(.horizontal, GridMetrics.pagePadding)
            .padding(.top, 8)
            .padding(.bottom, 36)
            .onGeometryChange(for: CGFloat.self) { $0.size.width - GridMetrics.pagePadding * 2 } action: { width = $0 }
        }
        .scrollEdgeEffectStyle(.soft, for: .top)
        .modifier(GridKeyboardNavigation(sections: [(library.watchLater.map(\.item), GridMetrics.columns(for: width))], grid: grid, isFocused: $gridFocused) { model.open($0) })
    }
}

/// Suscripciones: con cuenta, los videos nuevos de los canales a los que está suscrita (YouTube) o los de esta Mac; sin
/// cuenta, los de esta Mac por RSS (fase 5a, como las suscripciones sin cuenta de SmartTube). Con cuenta, desde la
/// fase 7, arriba van los canales suscritos (la columna de canales de SmartTube): uno elegido muestra solo sus videos.
struct SubscriptionsView: View {
    @Environment(AppModel.self) private var model
    @Environment(AccountModel.self) private var accounts
    @AppStorage("subscriptionsScope") private var scope = LibraryScope.youtube
    @ViewState private var channels: [SubscribedChannel] = []
    @ViewState private var selected: SubscribedChannel?
    /// El id del canal elegido, si la pestaña no lo trae: el de sus videos.
    @ViewState private var channelIdFromVideos: String?

    private var channelId: String? { selected?.channelId ?? channelIdFromVideos }

    var body: some View {
        if accounts.isSignedIn && scope == .youtube {
            BrowseView(source: selected.map { .subscribedChannel($0) } ?? .subscriptions,
                       accessory: AnyView(accessory),
                       strip: channels.isEmpty ? nil : AnyView(SubscribedChannelStrip(channels: channels, selected: $selected)),
                       onLoad: loaded)
                // Otro canal es otra página: se vuelve a pedir y el desplazamiento empieza arriba.
                .id(selected?.id ?? "")
                .onChange(of: accounts.selected?.id) { channels = []; selected = nil }
        } else {
            ChannelFeedView(source: .subscriptions, accessory: accounts.isSignedIn ? AnyView(LibraryScopePicker(scope: $scope)) : nil)
        }
    }

    private var accessory: some View {
        HStack(spacing: 10) {
            if let selected, let channelId {
                Button("Abrir el canal", systemImage: "person.crop.square") {
                    model.navigator.go(.channel(id: channelId, title: selected.title))
                }
                .buttonStyle(.glass)
                .help("Ver la página de \(selected.title)")
            }
            LibraryScopePicker(scope: $scope)
        }
        .fixedSize()
    }

    private func loaded(_ page: BrowsePage) {
        if let list = page.subscribedChannels {
            channels = list
            // Si el canal elegido ya no está (dejó de seguirlo), vuelve a «Todos».
            if let current = selected, !list.contains(where: { $0.id == current.id }) { selected = nil }
        }
        // El id que más se repite entre sus videos (en la pestaña de un canal deberían ser todos el mismo).
        let ids = page.groups.flatMap(\.items).compactMap(\.channelId).filter { $0.hasPrefix("UC") }
        channelIdFromVideos = selected == nil ? nil : Dictionary(grouping: ids, by: { $0 }).max { $0.value.count < $1.value.count }?.key
    }
}

/// Los canales suscritos de la cuenta, en el orden de YouTube (primero los que tienen videos nuevos, con un punto), y
/// «Todos» al principio. Uno elegido filtra Suscripciones a ese canal, como la columna de canales de SmartTube.
struct SubscribedChannelStrip: View {
    let channels: [SubscribedChannel]
    @Binding var selected: SubscribedChannel?
    @Environment(AppModel.self) private var model

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 10) {
                chip(title: String(localized: "Todos"), isSelected: selected == nil, help: String(localized: "Los videos nuevos de todas tus suscripciones")) {
                    Image(systemName: "square.grid.2x2")
                        .font(.system(size: 12, weight: .semibold))
                        .frame(width: 26, height: 26)
                } action: {
                    selected = nil
                }
                ForEach(channels) { channel in
                    chip(title: channel.title, isSelected: selected?.id == channel.id, hasNew: channel.hasNewContent,
                         help: String(localized: "Ver solo los videos de \(channel.title)")) {
                        ChannelAvatar(channel: GroupChannel(id: channel.id, title: channel.title,
                                                            avatarURL: channel.thumbnails.best(forWidth: 52)?.url), size: 26)
                    } action: {
                        selected = channel
                    }
                    .contextMenu {
                        Button("Ver solo sus videos", systemImage: "line.3.horizontal.decrease") { selected = channel }
                        if let id = channel.channelId {
                            Button("Abrir el canal", systemImage: "person.crop.square") {
                                model.navigator.go(.channel(id: id, title: channel.title))
                            }
                        }
                    }
                }
            }
            .padding(.vertical, 2)
        }
        .scrollIndicators(.never)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Canales de tus suscripciones")
    }

    private func chip<Icon: View>(title: String, isSelected: Bool, hasNew: Bool = false, help: String,
                                  @ViewBuilder icon: () -> Icon, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                icon()
                Text(title)
                    .font(.system(size: 13, weight: isSelected ? .semibold : .medium))
                    .lineLimit(1)
                if hasNew {
                    Circle()
                        .fill(.tint)
                        .frame(width: 6, height: 6)
                        .accessibilityHidden(true)
                }
            }
            .padding(.leading, 4)
            .padding(.trailing, 12)
            .padding(.vertical, 4)
            .background(isSelected ? AnyShapeStyle(.tint.opacity(0.28)) : AnyShapeStyle(.quaternary.opacity(0.6)), in: .capsule)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(hasNew ? String(localized: "\(title), con videos nuevos") : title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// Aviso de sección que requiere cuenta (nunca una sección vacía sin explicación).
struct SignInNotice: View {
    let what: String
    let symbol: String
    @Environment(AccountModel.self) private var accounts

    var body: some View {
        ContentUnavailableView {
            Label("\(what) requieren iniciar sesión", systemImage: symbol)
        } description: {
            Text("Inicia sesión con un código, como en la app de YouTube para TV. Mientras tanto, el historial y «Ver más tarde» se guardan en esta Mac.")
        } actions: {
            Button("Iniciar sesión con un código…") { accounts.beginSignIn() }
                .buttonStyle(.glassProminent)
        }
        .frame(maxWidth: .infinity, minHeight: 280)
    }
}
