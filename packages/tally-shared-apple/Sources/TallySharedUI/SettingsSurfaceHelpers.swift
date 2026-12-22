import SwiftUI

public struct WorkbenchSurface: View {
    public let palette: PrismPalette
    public var sidebar: Bool

    public init(palette: PrismPalette, sidebar: Bool = false) {
        self.palette = palette
        self.sidebar = sidebar
    }

    public var body: some View {
        sidebar ? palette.homeSidebar : palette.homeBackground
    }
}

public struct SettingsCardGroup<Content: View>: View {
    public let title: String
    public let subtitle: String?
    public let palette: PrismPalette
    @ViewBuilder public let content: () -> Content

    public init(
        title: String,
        subtitle: String? = nil,
        palette: PrismPalette,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.title = title
        self.subtitle = subtitle
        self.palette = palette
        self.content = content
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(palette.homeInk)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.homeMuted)
                }
            }
            .padding(.horizontal, 2)

            VStack(alignment: .leading, spacing: 0) {
                content()
            }
            .background(palette.homeSurface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(palette.homeBorder, lineWidth: 0.6)
            )
        }
    }
}

public struct SettingsIconRow<Trailing: View>: View {
    public let symbol: String
    public let title: String
    public let subtitle: String?
    public let palette: PrismPalette
    @ViewBuilder public let trailing: () -> Trailing

    public init(
        symbol: String,
        title: String,
        subtitle: String? = nil,
        palette: PrismPalette,
        @ViewBuilder trailing: @escaping () -> Trailing
    ) {
        self.symbol = symbol
        self.title = title
        self.subtitle = subtitle
        self.palette = palette
        self.trailing = trailing
    }

    public var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(palette.homeMuted)
                .frame(width: 20, height: 20)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(palette.homeInk)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.homeMuted)
                }
            }

            Spacer(minLength: 10)

            trailing()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10.5)
    }
}

public struct SettingsRowDivider: View {
    public let palette: PrismPalette

    public init(palette: PrismPalette) {
        self.palette = palette
    }

    public var body: some View {
        Rectangle()
            .fill(palette.homeBorder)
            .frame(height: 0.5)
            .padding(.leading, 46)
    }
}

public struct RevealableAPIKeyField: View {
    public let placeholder: String
    @Binding public var text: String
    public let palette: PrismPalette
    public var onCommit: (() -> Void)?

    @State private var isRevealed: Bool = false

    public init(
        placeholder: String,
        text: Binding<String>,
        palette: PrismPalette,
        onCommit: (() -> Void)? = nil
    ) {
        self.placeholder = placeholder
        self._text = text
        self.palette = palette
        self.onCommit = onCommit
    }

    public var body: some View {
        HStack(spacing: 6) {
            Group {
                if isRevealed {
                    TextField(placeholder, text: $text)
                } else {
                    SecureField(placeholder, text: $text)
                }
            }
            .textFieldStyle(.plain)
            .font(.system(size: 12.5, design: .monospaced))
            .onSubmit {
                onCommit?()
            }

            Button {
                isRevealed.toggle()
            } label: {
                Image(systemName: isRevealed ? "eye.slash" : "eye")
                    .font(.system(size: 13))
                    .foregroundStyle(palette.homeMuted)
                    .frame(width: 24, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(isRevealed ? "隐藏 API Key" : "显示 API Key")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(palette.homeBackground, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(palette.homeBorder, lineWidth: 0.75)
        )
    }
}
