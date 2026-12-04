import SwiftUI

/// Shared measurements for tile rows.
enum TileMetrics {
    static let cornerRadius: CGFloat = 12
    static let iconSize: CGFloat = 24
    static let iconSpacing: CGFloat = 10
    static let horizontalPadding: CGFloat = 12
    static let verticalPadding: CGFloat = 9
    /// Distance from a row's leading content edge to its text.
    static let textIndent = iconSize + iconSpacing
    /// Distance from the tile's leading edge to row text.
    static let textInset = horizontalPadding + textIndent

    static var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
    }
}

extension View {
    /// The standard inset between a tile's edge and a row's content.
    func tileRowPadding() -> some View {
        padding(.horizontal, TileMetrics.horizontalPadding)
            .padding(.vertical, TileMetrics.verticalPadding)
    }
}

/// A rounded, Control Center-style container that stacks its rows vertically.
struct ControlTile<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        VStack(spacing: 0) {
            content
        }
        .background(.quaternary.opacity(0.45), in: TileMetrics.shape)
        .overlay {
            TileMetrics.shape.strokeBorder(Color.white.opacity(0.06), lineWidth: 1)
        }
    }
}

/// A hairline between rows, inset so it starts where the row text starts.
struct TileDivider: View {
    var leadingInset: CGFloat = TileMetrics.textInset

    var body: some View {
        Rectangle()
            .fill(Color.white.opacity(0.07))
            .frame(height: 1)
            .padding(.leading, leadingInset)
    }
}

/// The leading part of a tile row: a round icon badge followed by a title and optional subtitle.
struct ControlRowLabel: View {
    let symbolName: String
    let title: String
    var subtitle: String?
    var isHighlighted = false

    var body: some View {
        HStack(spacing: TileMetrics.iconSpacing) {
            Image(systemName: symbolName)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(isHighlighted ? Color.white : Color.secondary)
                .frame(width: TileMetrics.iconSize, height: TileMetrics.iconSize)
                .background(isHighlighted ? Color.accentColor : Color.secondary.opacity(0.18), in: Circle())

            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 13, weight: .medium))
                if let subtitle {
                    Text(subtitle)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

/// A tile row with a switch for one sleep-blocking mode.
struct SleepModeRow: View {
    let mode: SleepBlockMode
    @Binding var isOn: Bool

    var body: some View {
        HStack(spacing: TileMetrics.iconSpacing) {
            ControlRowLabel(
                symbolName: mode.symbolName,
                title: mode.title,
                subtitle: mode.subtitle,
                isHighlighted: isOn
            )
            Spacer(minLength: 8)
            Toggle(mode.title, isOn: $isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
        }
        .tileRowPadding()
    }
}

/// A small red message shown under the control whose last action failed.
struct InlineErrorText: View {
    let message: String

    var body: some View {
        Text(message)
            .font(.system(size: 10))
            .foregroundStyle(Color.red)
            .fixedSize(horizontal: false, vertical: true)
    }
}
