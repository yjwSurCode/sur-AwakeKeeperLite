import AppKit
import SwiftUI

/// The menu bar glyph: an empty cup while idle, a cup with coffee in it while a mode is on.
struct MenuBarIcon: View {
    let isActive: Bool

    var body: some View {
        Image(nsImage: Self.image(isActive: isActive))
    }

    private static let symbolSize: CGFloat = 16
    private static let outlineSymbol = "cup.and.saucer"
    private static let filledSymbol = "cup.and.saucer.fill"
    /// The coffee: an ellipse sized and placed to fill the cup's opening in the 16 pt outline symbol.
    private static let coffeeSize = CGSize(width: 12.264, height: 4.1168)
    private static let coffeeOffset = CGSize(width: -0.04, height: -4.4)
    /// Rendered at 3x so the template stays crisp on every display the menu bar appears on.
    private static let renderScale: CGFloat = 3

    /// Drawn once. The menu bar only changes the percentage text after that.
    private static let idleImage = render(isActive: false)
    private static let activeImage = render(isActive: true)

    static func image(isActive: Bool) -> NSImage {
        isActive ? activeImage : idleImage
    }

    private static func render(isActive: Bool) -> NSImage {
        let renderer = ImageRenderer(content: glyph(isActive: isActive))
        renderer.scale = renderScale
        if let image = renderer.nsImage {
            image.isTemplate = true
            return image
        }

        let fallback = NSImage(
            systemSymbolName: isActive ? filledSymbol : outlineSymbol,
            accessibilityDescription: AppInfo.displayName
        ) ?? NSImage()
        fallback.isTemplate = true
        return fallback
    }

    private static func glyph(isActive: Bool) -> some View {
        ZStack {
            Image(systemName: outlineSymbol)
                .font(.system(size: symbolSize))
                .foregroundStyle(Color.black)
            if isActive {
                Ellipse()
                    .fill(Color.black)
                    .frame(width: coffeeSize.width, height: coffeeSize.height)
                    .offset(coffeeOffset)
            }
        }
    }
}
