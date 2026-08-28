import SwiftUI
import AppKit

/// Wraps MessageBubble with hover/selection/range affordances.
/// Only installs a tap recognizer when `onTap` is non-nil — otherwise
/// SwiftUI's text selection (inside MessageBubble) is preserved.
struct MessageRow: View {
    let message: ChatMessage
    let contactName: String
    let isTappable: Bool
    let isJumpHighlight: Bool
    let isInRange: Bool
    let isRangeAnchor: Bool
    let onTap: (() -> Void)?

    @State private var isHovering = false

    var body: some View {
        MessageBubble(message: message, contactName: contactName)
            .background(rowBackground)
            .contentShape(Rectangle())
            .modifier(TapModifier(enabled: isTappable && onTap != nil, action: { onTap?() }))
            .onHover { hovering in
                isHovering = hovering
                guard isTappable else { return }
                if hovering {
                    NSCursor.pointingHand.set()
                } else {
                    NSCursor.arrow.set()
                }
            }
    }

    @ViewBuilder
    private var rowBackground: some View {
        if isJumpHighlight {
            RoundedRectangle(cornerRadius: 10)
                .fill(Color.yellow.opacity(0.35))
                .padding(.horizontal, 8)
                .animation(.easeInOut(duration: 0.4), value: isJumpHighlight)
        } else if isRangeAnchor {
            RoundedRectangle(cornerRadius: 10)
                .fill(Color.accentColor.opacity(0.28))
                .padding(.horizontal, 8)
        } else if isInRange {
            RoundedRectangle(cornerRadius: 10)
                .fill(Color.accentColor.opacity(0.12))
                .padding(.horizontal, 8)
        } else if isTappable && isHovering {
            RoundedRectangle(cornerRadius: 10)
                .fill(Color.accentColor.opacity(0.08))
                .padding(.horizontal, 8)
        }
    }
}

private struct TapModifier: ViewModifier {
    let enabled: Bool
    let action: () -> Void

    func body(content: Content) -> some View {
        if enabled {
            content.onTapGesture { action() }
        } else {
            content
        }
    }
}
