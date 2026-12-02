import AVKit
import CoreImage
import CoreImage.CIFilterBuiltins
import SwiftUI

struct CatalogueShelves: View {
    let service: Kinopub
    @State private var detail: KinopubItem?
    @State private var reload = 0

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 34) {
            ForEach(service.connected ? service.shelves : []) { shelf in
                rail(shelf.title, items: shelf.items) { item in
                    tile(item.title, poster: item.poster) { detail = item }
                }
            }
            if service.connected && service.isLoading {
                ProgressView("Загрузка Кинопаба").padding(.leading, 85)
            } else if service.connected && service.catalogError {
                Button("Повторить загрузку Кинопаба", systemImage: "arrow.clockwise") { reload += 1 }
                    .buttonStyle(.glass).padding(.leading, 85)
            }
        }
        .padding(.vertical, 34)
        .task(id: "\(service.connected):\(reload)") {
            if service.connected { await service.loadCatalog() }
        }
        .fullScreenCover(item: $detail) { item in
            KinopubDetails(service: service, title: item)
        }
    }

    private func rail<Item: Identifiable, Card: View>(_ title: String, items: [Item],
                                                       @ViewBuilder card: @escaping (Item) -> Card) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title).font(.title2).accessibilityAddTraits(.isHeader)
                .padding(.horizontal, 85)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 30) { ForEach(items, content: card) }
                    .padding(.horizontal, 85).padding(.vertical, 16)
            }
            .scrollClipDisabled().scrollIndicators(.hidden)
        }.focusSection()
    }

    private func tile(_ title: String, poster: URL?, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 10) {
                Poster(url: poster).frame(width: 204, height: 306)
                    .clipShape(.rect(cornerRadius: 12, style: .continuous))
                Text(title).font(.caption).lineLimit(1).frame(width: 204, alignment: .leading)
            }
        }.buttonStyle(.card)
    }
}

private struct Poster: View {
    let url: URL?
    var body: some View {
        GeometryReader { size in
            ZStack {
                Color(white: 0.12)
                RemoteImage(url: url) {
                    Image(systemName: "film").foregroundStyle(.secondary)
                }
            }.frame(width: size.size.width, height: size.size.height).clipped()
        }.accessibilityHidden(true)
    }
}

private struct KinopubDetails: View {
    let service: Kinopub
    let title: KinopubItem
    @Environment(\.dismiss) private var dismiss
    @State private var detail: KinopubItem?
    @State private var loading = true
    @State private var message: String?
    @State private var reload = 0
    @State private var session: Playback?
    @State private var requested: Selection?

    private struct Playback: Identifiable { let id = UUID(); let url: URL }
    private struct Selection: Identifiable {
        let id = UUID()
        let video: KinopubVideo
        let season: Int?
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 23) {
                Text(title.title).font(.largeTitle)
                if let plot = title.plot { Text(plot).frame(maxWidth: 1100, alignment: .leading) }
                if let film = detail?.videos?.first {
                    Button("Воспроизвести", systemImage: "play.fill") {
                        requested = Selection(video: film, season: nil)
                    }.buttonStyle(.glassProminent).disabled(loading)
                }
                ForEach(detail?.seasons ?? [], id: \.number) { season in
                    VStack(alignment: .leading, spacing: 12) {
                        Text(season.title ?? "Сезон \(season.number)").font(.title3)
                        ForEach(Array(season.episodes.enumerated()), id: \.offset) { index, video in
                            Button {
                                requested = Selection(video: video, season: season.number)
                            } label: {
                                Label(video.title ?? "Эпизод \(video.number ?? index + 1)", systemImage: "play.fill")
                            }
                            .buttonStyle(.glass).disabled(loading)
                        }
                    }.focusSection()
                }
                if loading { ProgressView() }
                if let message {
                    Text(message).foregroundStyle(.secondary)
                    if detail == nil { Button("Повторить") { reload += 1 }.buttonStyle(.glass) }
                }
                Button("Закрыть") { dismiss() }.buttonStyle(.glass)
            }
            .padding(85)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .task(id: reload) {
            loading = true
            message = nil
            do { detail = try await service.item(id: title.id) }
            catch { if !Task.isCancelled { message = (error as? Kinopub.Failure ?? .unavailable).localizedDescription } }
            loading = false
        }
        .task(id: requested?.id) {
            guard let request = requested else { return }
            loading = true
            message = nil
            do {
                let url = try await service.source(for: request.video, itemID: title.id, season: request.season)
                try Task.checkCancellation()
                session = Playback(url: url)
            } catch {
                if !Task.isCancelled { message = (error as? Kinopub.Failure ?? .unavailable).localizedDescription }
            }
            loading = false
        }
        .fullScreenCover(item: $session) { item in TrailerPlayer(url: item.url).ignoresSafeArea() }
    }
}
