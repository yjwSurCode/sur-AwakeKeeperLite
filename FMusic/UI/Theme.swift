import SwiftUI
import UIKit

/// 设计令牌：品牌色来自 App 图标（薰衣草底 + 像素香蕉黄）。
enum Theme {
    // MARK: 颜色

    /// 香蕉黄：按钮填充、进度条、当前播放
    static let accent = Color(light: 0xF9B607, dark: 0xF9B607)
    /// 深琥珀：浅色模式下用于图标/文字，保证对比度
    static let accentInk = Color(light: 0xB37500, dark: 0xF9B607)
    /// 浅香蕉：柔和背景
    static let accentSoft = Color(light: 0xFFF1C2, dark: 0x3B2E08)
    /// 墨色：主文字
    static let ink = Color(light: 0x1B1A22, dark: 0xF5F2FA)
    /// 页面背景
    static let background = Color(light: 0xF6F3F9, dark: 0x141218)
    /// 卡片
    static let card = Color(light: 0xFFFFFF, dark: 0x1F1C26)
    /// 卡片上的次级填充
    static let fill = Color(light: 0xEFEBF4, dark: 0x2A2634)
    /// 分隔线
    static let separator = Color(light: 0xE6E1EC, dark: 0x302B3A)
    static let success = Color(light: 0x2E9E5B, dark: 0x4CC97B)
    static let danger = Color(light: 0xD4453E, dark: 0xF06A63)
    static let favorite = Color(light: 0xE5484D, dark: 0xF2686C)

    // MARK: 字体

    static func display(_ size: CGFloat, _ weight: Font.Weight = .bold) -> Font {
        .system(size: size, weight: weight, design: .rounded)
    }

    static func mono(_ size: CGFloat, _ weight: Font.Weight = .medium) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
    }

    // MARK: 尺寸

    static let cardRadius: CGFloat = 18
    static let controlRadius: CGFloat = 14
    static let pagePadding: CGFloat = 20
}

extension Color {
    init(light: UInt32, dark: UInt32) {
        self.init(uiColor: UIColor { trait in
            UIColor(hex: trait.userInterfaceStyle == .dark ? dark : light)
        })
    }
}

extension UIColor {
    convenience init(hex: UInt32) {
        self.init(
            red: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: 1
        )
    }
}

// MARK: - 通用修饰

struct CardStyle: ViewModifier {
    var padding: CGFloat = 14
    var radius: CGFloat = Theme.cardRadius

    func body(content: Content) -> some View {
        content
            .padding(padding)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(Theme.separator.opacity(0.7), lineWidth: 0.5)
            )
            .shadow(color: Theme.ink.opacity(0.04), radius: 10, y: 4)
    }
}

extension View {
    func card(padding: CGFloat = 14, radius: CGFloat = Theme.cardRadius) -> some View {
        modifier(CardStyle(padding: padding, radius: radius))
    }

    /// 页面统一背景
    func pageBackground() -> some View {
        background(Theme.background.ignoresSafeArea())
    }
}

/// 页面顶部大标题
struct PageTitle: View {
    let title: String
    var subtitle: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(Theme.display(32)).foregroundStyle(Theme.ink)
            if let subtitle {
                Text(subtitle).font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// 小节标题
struct SectionLabel: View {
    let text: String
    var trailing: String?

    var body: some View {
        HStack {
            Text(text)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
                .textCase(.uppercase)
                .kerning(0.6)
            Spacer()
            if let trailing {
                Text(trailing).font(.footnote).foregroundStyle(.tertiary)
            }
        }
    }
}

/// 主按钮：香蕉黄填充 + 墨色文字
struct PrimaryButtonStyle: ButtonStyle {
    var compact = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(compact ? .subheadline.weight(.semibold) : .body.weight(.semibold))
            .foregroundStyle(Color(light: 0x1B1A22, dark: 0x1B1A22))
            .padding(.horizontal, compact ? 14 : 18)
            .padding(.vertical, compact ? 8 : 13)
            .frame(maxWidth: compact ? nil : .infinity)
            .background(
                Theme.accent.opacity(configuration.isPressed ? 0.75 : 1),
                in: RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous)
            )
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// 次按钮：浅填充
struct SecondaryButtonStyle: ButtonStyle {
    var compact = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(compact ? .subheadline.weight(.semibold) : .body.weight(.semibold))
            .foregroundStyle(Theme.ink)
            .padding(.horizontal, compact ? 14 : 18)
            .padding(.vertical, compact ? 8 : 13)
            .background(
                Theme.fill.opacity(configuration.isPressed ? 0.6 : 1),
                in: RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous)
            )
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// 圆形图标按钮
struct IconButtonStyle: ButtonStyle {
    var size: CGFloat = 40
    var filled = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: size * 0.42, weight: .semibold))
            .foregroundStyle(filled ? Color(light: 0x1B1A22, dark: 0x1B1A22) : Theme.ink)
            .frame(width: size, height: size)
            .background(filled ? Theme.accent : Theme.fill, in: Circle())
            .opacity(configuration.isPressed ? 0.7 : 1)
            .scaleEffect(configuration.isPressed ? 0.94 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// 音质 / 格式小标签
struct Chip: View {
    let text: String
    var tint: Color = Theme.accentInk
    var background: Color = Theme.accentSoft

    var body: some View {
        Text(text)
            .font(.caption2.weight(.bold))
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(background, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .foregroundStyle(tint)
    }
}

/// 空状态
struct EmptyState: View {
    let icon: String
    let title: String
    let message: String
    var actionTitle: String?
    var action: (() -> Void)?

    var body: some View {
        VStack(spacing: 14) {
            ZStack {
                Circle().fill(Theme.accentSoft).frame(width: 96, height: 96)
                Image(systemName: icon)
                    .font(.system(size: 38, weight: .medium))
                    .foregroundStyle(Theme.accentInk)
            }
            Text(title).font(Theme.display(20, .semibold)).foregroundStyle(Theme.ink)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .buttonStyle(PrimaryButtonStyle(compact: true))
                    .padding(.top, 4)
            }
        }
        .padding(.horizontal, 36)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// 封面模糊背景（播放器 / 详情页头部）
struct BlurredCoverBackdrop: View {
    let url: String
    var intensity: CGFloat = 60

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                Theme.background
                if let u = URL(string: url), !url.isEmpty {
                    AsyncImage(url: u) { phase in
                        if case .success(let image) = phase {
                            image.resizable().scaledToFill()
                        }
                    }
                    .frame(width: proxy.size.width, height: proxy.size.height)
                    .blur(radius: intensity)
                    .saturation(1.2)
                    .opacity(0.55)
                }
                LinearGradient(
                    colors: [Theme.background.opacity(0), Theme.background.opacity(0.6), Theme.background],
                    startPoint: .top, endPoint: .bottom
                )
            }
            .clipped()
        }
        .ignoresSafeArea()
    }
}
