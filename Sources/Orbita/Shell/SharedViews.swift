import SwiftUI
import OrbitaDesign

/// Linha fina de separação, na cor de borda sutil.
struct Hairline: View {
    enum Axis { case horizontal, vertical }
    let axis: Axis

    var body: some View {
        Rectangle()
            .fill(Tokens.Colors.borderSubtle)
            .frame(width: axis == .vertical ? Tokens.Stroke.hairline : nil, height: axis == .horizontal ? Tokens.Stroke.hairline : nil)
            .accessibilityHidden(true)
    }
}

struct RowDivider: View {
    var body: some View {
        Rectangle().fill(Tokens.Colors.rowDivider).frame(height: Tokens.Stroke.hairline).accessibilityHidden(true)
    }
}

struct SearchField: View {
    @Binding var text: String
    let prompt: String
    var height: CGFloat = Tokens.Size.buttonBar
    var font = Tokens.Fonts.body

    var body: some View {
        HStack(spacing: Tokens.Space.s8) {
            Image(systemName: "magnifyingglass").font(Tokens.Fonts.iconSearch).foregroundStyle(Tokens.Colors.textMuted)
            PromptField(prompt, text: $text, prompt: prompt, font: font)
        }
        .padding(.horizontal, Tokens.Space.s12)
        .frame(height: height)
        .background(Tokens.Colors.surfaceRaised, in: RoundedRectangle(cornerRadius: Tokens.Radius.control))
        .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.control).strokeBorder(Tokens.Colors.border, lineWidth: Tokens.Stroke.hairline))
    }
}

/// Botão pequeno de menu: "Tudo ⌄", "7 dias ⌄".
/// O gatilho pequeno de um `OrbitaMenu`: o valor e a seta; aberto, a borda e a seta acendem em ciano.
struct MenuLabel: View {
    let title: String
    var isOpen = false

    var body: some View {
        HStack(spacing: Tokens.Space.s6) {
            Text(title).font(Tokens.Fonts.caption).lineLimit(1)
            Image(systemName: "chevron.down")
                .font(Tokens.Fonts.iconClose)
                .foregroundStyle(isOpen ? Tokens.Colors.accent : Tokens.Colors.textSecondary)
        }
        .foregroundStyle(Tokens.Colors.textSecondary)
        .padding(.horizontal, Tokens.Space.s10)
        .frame(height: Tokens.Size.chip)
        .background(Tokens.Colors.surfaceRaised, in: RoundedRectangle(cornerRadius: Tokens.Radius.small))
        .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.small).strokeBorder(isOpen ? Tokens.Colors.accent : Tokens.Colors.border, lineWidth: Tokens.Stroke.hairline))
        .contentShape(RoundedRectangle(cornerRadius: Tokens.Radius.small))
    }
}

struct SettingRow<Control: View>: View {
    let title: String
    let detail: String
    @ViewBuilder var control: Control

    var body: some View {
        HStack(spacing: Tokens.Space.s14) {
            VStack(alignment: .leading, spacing: Tokens.Space.s2) {
                Text(title).font(Tokens.Fonts.bodyLarge)
                Text(detail).font(Tokens.Fonts.caption).foregroundStyle(Tokens.Colors.textMuted)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            control
        }
        .frame(minHeight: Tokens.Size.settingRow)
        .overlay(alignment: .top) { RowDivider() }
    }
}
