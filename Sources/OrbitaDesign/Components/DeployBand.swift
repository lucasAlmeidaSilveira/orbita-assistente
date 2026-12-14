import SwiftUI
import OrbitaCore

/// A faixa do deploy na conversa da demanda: um cartão por PR que teve merge pelo Órbita e ainda
/// roda no GitHub, com um selo por workflow ou status. Some quando o deploy termina (o fim fica no
/// aviso da conversa). O clique abre o que falhou ou o que roda.
public struct DeployBand: View {
    private let title: String
    private let lines: [CompanyPresentation.DeployLine]
    private let open: (String) -> Void

    /// Quantos selos cabem na linha antes do "+N".
    public static let runLimit = 4

    /// `open` recebe o endereço da linha clicada.
    public init(_ requests: [PullRequestRef], open: @escaping (String) -> Void) {
        title = CompanyPresentation.deployTitle(requests)
        lines = requests.map(CompanyPresentation.deployLine)
        self.open = open
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s6) {
            HUDLabel(title, color: Tokens.Colors.attention, tracking: Tokens.Tracking.legend)
                .accessibilityAddTraits(.isHeader)
            ForEach(lines) { row($0) }
        }
    }

    private func row(_ line: CompanyPresentation.DeployLine) -> some View {
        Button { open(line.link) } label: {
            HStack(spacing: Tokens.Space.s12) {
                VStack(alignment: .leading, spacing: Tokens.Space.s6) {
                    HStack(spacing: Tokens.Space.s8) {
                        Text(line.place)
                            .font(Tokens.Fonts.bodyMedium)
                            .foregroundStyle(Tokens.Colors.textPrimary)
                            .lineLimit(1)
                        BoardTag(line.tag).fixedSize()
                        Text(line.detail)
                            .font(Tokens.Fonts.small)
                            .foregroundStyle(Tokens.Colors.textTertiary)
                            .lineLimit(1)
                    }
                    if !line.runs.isEmpty {
                        HStack(spacing: Tokens.Space.s6) {
                            ForEach(Array(line.runs.prefix(Self.runLimit).enumerated()), id: \.offset) { _, run in
                                BoardTag(run.text, tone: run.tone).fixedSize()
                            }
                            if line.runs.count > Self.runLimit {
                                HUDLabel("+\(line.runs.count - Self.runLimit)")
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: Tokens.Space.s4) {
                    Text("Ver no GitHub").font(Tokens.Fonts.captionSemibold)
                    Image(systemName: "chevron.right").font(Tokens.Fonts.iconClose)
                }
                .foregroundStyle(Tokens.Colors.textSecondary)
                .fixedSize()
            }
            .padding(.horizontal, Tokens.Space.s12)
            .padding(.vertical, Tokens.Space.s8)
            .background(Tokens.Colors.surfaceRaised, in: RoundedRectangle(cornerRadius: Tokens.Radius.control))
            .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.control).strokeBorder(Tokens.Colors.cardBorder, lineWidth: Tokens.Stroke.hairline))
            .contentShape(RoundedRectangle(cornerRadius: Tokens.Radius.control))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(line.spoken)
        .accessibilityHint("Abre no navegador")
        .accessibilityAddTraits(.isButton)
    }
}

#if DEBUG
struct DeployBand_Previews: PreviewProvider {
    static var previews: some View {
        let start = Date().addingTimeInterval(-90)
        let running = PullRequestRef(
            url: "https://github.com/dono/3print/pull/12", number: 12, state: .merged, branch: "feat/publicar-a-pagina-de-precos", repository: "3print",
            deploy: .init(commit: String(repeating: "a", count: 40), startedAt: start, state: .running, runs: [
                .init(name: "Deploy", kind: .workflow, state: .running, url: "https://github.com/dono/3print/actions/runs/1"),
                .init(name: "Vercel", kind: .status, state: .passed, url: "https://vercel.com/dono/3print/abc"),
            ])
        )
        let waiting = PullRequestRef(
            url: "https://github.com/dono/site/pull/4", number: 4, state: .merged, branch: "feat/publicar-a-pagina-de-precos", repository: "site",
            deploy: .init(commit: String(repeating: "b", count: 40), startedAt: start)
        )
        VStack(alignment: .leading, spacing: Tokens.Space.s24) {
            DeployBand([running]) { _ in }
            DeployBand([running, waiting]) { _ in }
        }
        .padding(Tokens.Space.s24)
        .frame(width: Tokens.Size.conversationColumn)
        .background(Tokens.Colors.bg)
        .preferredColorScheme(.dark)
        .previewDisplayName("Empresa · deploy depois do merge")
    }
}
#endif
