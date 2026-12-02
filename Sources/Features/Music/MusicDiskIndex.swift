import Foundation
import Observation
import SwiftUI

/// Small grey glyph placed before the subtitle: the album is on the media server.
struct MusicDiskGlyph: View {
    var body: some View {
        Image(systemName: "arrow.down.circle.fill")
            .font(.system(size: 20, weight: .semibold))
            .foregroundStyle(.secondary)
            .accessibilityLabel(L("On disk"))
    }
}

/// Albums already stored on the connected media server (Jellyfin / Plex).
/// Cards read it to show the small on-disk glyph before the subtitle.
@MainActor @Observable final class MusicDiskIndex {
    static let shared = MusicDiskIndex()
    private(set) var albumKeys: Set<String> = []
    private(set) var albumCount = 0
    private(set) var loaded = false

    func update(_ disk: MusicServerLibrary) {
        let keys = Set(disk.albums.map(MusicUnifiedIndex.key))
        if keys != albumKeys { albumKeys = keys }
        albumCount = disk.albums.count
        loaded = true
    }

    func contains(_ item: MusicItem) -> Bool {
        if MusicServerLibrary.isDisk(item) { return true }
        switch item.kind {
        case .album, .single: return !albumKeys.isEmpty && albumKeys.contains(MusicUnifiedIndex.key(item))
        default: return false
        }
    }
}
