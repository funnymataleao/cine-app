import SwiftUI

struct Avatar: View {
    let index: Int
    let size: CGFloat

    static let count = 16

    static func imageName(for index: Int) -> String {
        String(format: "avatar-%02d", (0..<count).contains(index) ? index + 1 : 1)
    }

    var body: some View {
        Image(Self.imageName(for: index))
            .resizable()
            .scaledToFill()
            .frame(width: size, height: size)
            .clipShape(Circle())
            .accessibilityHidden(true)
    }
}
