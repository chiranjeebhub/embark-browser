import SwiftUI

extension View {
    /// A drop shadow for a rounded card that holds a live page, or content that redraws often.
    ///
    /// `.shadow` on the card itself makes Core Animation work out the shadow from the card's
    /// pixels, offscreen, every time the page draws a frame (scrolling, video, animations).
    /// This shadow comes from the card's shape instead, drawn once behind it and only outside
    /// it, so it costs nothing while the page draws and still works under see-through content
    /// like the new tab page.
    func cardShadow(cornerRadius: CGFloat, style: RoundedCornerStyle? = nil, color: Color, radius: CGFloat,
                    x: CGFloat = 0, y: CGFloat = 0) -> some View {
        // Without a style, the same corners as `.clipShape(.rect(cornerRadius:))`.
        let shape = style.map { RoundedRectangle(cornerRadius: cornerRadius, style: $0) } ?? RoundedRectangle(cornerRadius: cornerRadius)
        return background {
            let reach = radius * 2 + max(abs(x), abs(y))
            shape
                .fill(.black)
                .shadow(color: color, radius: radius, x: x, y: y)
                .mask {
                    Rectangle()
                        .padding(-reach)
                        .overlay { shape.blendMode(.destinationOut) }
                        .compositingGroup()
                }
                .allowsHitTesting(false)
        }
    }
}
