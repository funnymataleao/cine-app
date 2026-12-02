import Foundation
import TVServices

final class TopShelfProvider: TVTopShelfContentProvider {
    override func loadTopShelfContent(completionHandler: @escaping ((any TVTopShelfContent)?) -> Void) {
        guard let snapshot = TopShelfSnapshot.load() else {
            completionHandler(nil)
            return
        }
        let items: [TVTopShelfSectionedItem] = snapshot.items.compactMap { record in
            guard let url = record.link, record.posterURL.scheme == "https" else { return nil }
            let item = TVTopShelfSectionedItem(identifier: record.id)
            item.imageShape = .poster
            item.title = record.name
            item.setImageURL(record.posterURL, for: .screenScale1x)
            item.setImageURL(record.posterURL, for: .screenScale2x)
            item.displayAction = TVTopShelfAction(url: url)
            return item
        }
        guard !items.isEmpty else { completionHandler(nil); return }
        let section = TVTopShelfItemCollection(items: items)
        section.title = snapshot.title
        completionHandler(TVTopShelfSectionedContent(sections: [section]))
    }
}
