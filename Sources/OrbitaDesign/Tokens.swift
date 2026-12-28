import SwiftUI

/// Tokens do "Observatório orbital" (`docs/DESIGN.md`). Cores, fontes e tamanhos saem daqui,
/// nunca de valores soltos nas telas. App só em tema escuro na v1.
public enum Tokens {
    public enum Colors {
        // Fundos
        public static let bg = Color(hex: 0x04070C)
        public static let bgChrome = Color(hex: 0x060A10)
        public static let bgSidebar = Color(hex: 0x05090E)
        public static let surfaceRaised = Color(hex: 0x0A1017)
        public static let surfaceSelected = Color(hex: 0x0E1822)
        public static let segmentActive = Color(hex: 0x15212D)

        // Bordas
        public static let borderSubtle = Color(hex: 0x121B25)
        public static let border = Color(hex: 0x1E2A37)
        public static let borderStrong = Color(hex: 0x2A3A4C)
        public static let borderDashed = Color(hex: 0x3A4A5C)

        // Texto
        public static let textPrimary = Color(hex: 0xE6EDF3)
        public static let textSecondary = Color(hex: 0xC9D4E0)
        public static let textTertiary = Color(hex: 0xA9B6C6)
        public static let textMuted = Color(hex: 0x8796A8)

        // Ação e estado
        public static let accent = Color(hex: 0x5FD4E6)
        public static let onAccent = Color(hex: 0x031317)
        public static let attention = Color(hex: 0xF2B04C)
        public static let onAttention = Color(hex: 0x1B1203)
        public static let attentionBorder = Color(hex: 0x5C4518)
        public static let danger = Color(hex: 0xFF9B8A)
        public static let dangerBorder = Color(hex: 0x4A2A2A)

        public static let success = Color(hex: 0x7CE3A6)
        /// Aviso discreto em texto corrido ("Conexão não oficial…").
        public static let warningText = Color(hex: 0xC9A766)
        /// Fundo do cartão tracejado âmbar (regra proposta).
        public static let attentionCard = Color(hex: 0x120F09)
        public static let lumeTitle = Color(hex: 0xFFD27A)

        // Listas e cartões
        public static let rowDivider = Color(hex: 0x101821)
        public static let cardBorder = Color(hex: 0x16212C)
        public static let correctionBorder = Color(hex: 0x1B3442)
        public static let correctionBg = Color(hex: 0x07121A)
        public static let projectChipText = Color(hex: 0xC9B8FF)
        public static let codeTagBorder = Color(hex: 0x2A4A55)
        public static let codeTagText = Color(hex: 0x8FE3EF)
        /// Editor do prompt para Claude Code (`PromptEditor`).
        /// O fundo das linhas do diff de código: a que entra, em ciano escuro; a que sai, em vermelho escuro.
        public static let diffAddedBg = Color(hex: 0x06171B)
        public static let diffRemovedBg = Color(hex: 0x1A0D0D)
        public static let promptBg = Color(hex: 0x050B10)
        public static let promptBorder = Color(hex: 0x1B3442)
        /// Marcador ⟨…⟩ de lacuna dentro do prompt e divisória entre lacunas.
        public static let gapMarkerBg = Color(hex: 0x2A2010)

        // A estrela
        public static let lumeGlow = Color(red: 1, green: 190 / 255, blue: 90 / 255)
        public static let lumeGlowFar = Color(red: 1, green: 170 / 255, blue: 60 / 255)

        // O céu da tela Céu
        /// A poeira de estrelas do fundo.
        public static let starDust = Color(hex: 0x6B7B8E)
        /// A linha entre dois planetas que dividem uma conversa.
        public static let link = Color(hex: 0x5B6B7E)
        /// Os dois discos em volta da estrela.
        public static let corona = Color(hex: 0xFFB547)
        /// A nebulosa violeta no canto do céu.
        public static let nebula = Color(red: 120 / 255, green: 90 / 255, blue: 220 / 255)
    }

    /// Gradientes das esferas: luz, cor da órbita e sombra.
    public enum Spheres {
        public static let cyan: [Color] = [Color(hex: 0xDFFBFF), Color(hex: 0x5FD4E6), Color(hex: 0x0E5866)]
        public static let violet: [Color] = [Color(hex: 0xEEE6FF), Color(hex: 0xB49BFF), Color(hex: 0x4B3596)]
        public static let green: [Color] = [Color(hex: 0xE6FFF0), Color(hex: 0x7CE3A6), Color(hex: 0x1D6B45)]
        public static let amber: [Color] = [Color(hex: 0xFFF4E0), Color(hex: 0xF2B04C), Color(hex: 0x7A3D0A)]
        public static let star: [Color] = [Color(hex: 0xFFF6DC), Color(hex: 0xFFD27A), Color(hex: 0xF29B38)]
    }

    public enum Fonts {
        /// Nome da família mono, para o `NSTextView` do prompt.
        public static let mono = "JetBrains Mono"
        static let grotesk = "Space Grotesk"
        /// Tamanho do texto do prompt (mono 12/19).
        public static let promptSize: CGFloat = 12

        /// Marca "Órbita" no cabeçalho.
        public static let brand = Font.custom(grotesk, fixedSize: 16).weight(.bold)
        /// Título de uma tela.
        public static let launchTitle = Font.custom(grotesk, fixedSize: 18).weight(.semibold)
        /// Nome do agente no topo da conversa dele.
        public static let inspectorName = Font.custom(grotesk, fixedSize: 21).weight(.semibold)
        /// Nome do planeta na tela de configuração.
        public static let configName = Font.custom(grotesk, fixedSize: 26).weight(.semibold)
        /// A porcentagem de cada limite do Claude Code.
        public static let planPercent = Font.custom(grotesk, fixedSize: 22).weight(.semibold)
        /// Texto dos botões preenchidos.
        public static let button = Font.system(size: 13, weight: .semibold)
        /// Ícones (SF Symbols).
        public static let iconNav = Font.system(size: 13)
        public static let iconSearch = Font.system(size: 12, weight: .medium)
        public static let iconArrow = Font.system(size: 11, weight: .semibold)
        public static let iconClose = Font.system(size: 10, weight: .bold)
        public static let iconBar = Font.system(size: 14)
        public static let body = Font.system(size: 13)
        public static let bodyMedium = Font.system(size: 13, weight: .medium)
        public static let bodySemibold = Font.system(size: 13, weight: .semibold)
        public static let bodyLarge = Font.system(size: 14)
        public static let caption = Font.system(size: 12)
        public static let captionMedium = Font.system(size: 12, weight: .medium)
        public static let captionSemibold = Font.system(size: 12, weight: .semibold)
        public static let badge = Font.system(size: 11, weight: .semibold)
        /// Segunda linha das listas, metadados.
        public static let small = Font.system(size: 11)
        public static let bodyLargeMedium = Font.system(size: 14, weight: .medium)
        public static let bodyLargeSemibold = Font.system(size: 14, weight: .semibold)
        /// Labels de seção e estados ("● EM ÓRBITA"). Sempre em CAIXA ALTA.
        public static let hudLabel = Font.custom(mono, fixedSize: 10)
        /// Horários, atalhos, contadores.
        public static let mono11 = Font.custom(mono, fixedSize: 11)
        public static let mono12 = Font.custom(mono, fixedSize: 12)
        /// O código de pareamento do celular, nos Ajustes.
        public static let pairingCode = Font.custom(mono, fixedSize: 22).weight(.medium)
        /// O símbolo de uma órbita, dentro da estrela dela.
        public static func orbitSymbol(star diameter: CGFloat) -> Font {
            .system(size: diameter * Size.orbitSymbolRatio, weight: .semibold)
        }
    }

    /// Espaçamento entre letras dos labels mono, em pontos (a 10 pt de corpo).
    public enum Tracking {
        /// 0.12em: labels de seção.
        public static let section: CGFloat = 1.2
        /// 0.10em: legenda e fontes.
        public static let legend: CGFloat = 1.0
        /// 0.08em: linha de estado do cabeçalho.
        public static let status: CGFloat = 0.88
        /// 0.05em: etiquetas.
        public static let tag: CGFloat = 0.5
        /// 0.01em: marca "Órbita".
        public static let brand: CGFloat = 0.16
    }

    /// Entrelinha do texto das falas (14 pt com 1,5 a 1,55 de altura).
    public static let chatLineSpacing: CGFloat = 5

    /// Grade de 4 pt.
    public enum Space {
        /// Abaixo da grade, só para colar um sinal ao número ("42%").
        public static let s1: CGFloat = 1
        public static let s2: CGFloat = 2
        public static let s3: CGFloat = 3
        public static let s4: CGFloat = 4
        public static let s6: CGFloat = 6
        public static let s8: CGFloat = 8
        public static let s10: CGFloat = 10
        public static let s12: CGFloat = 12
        public static let s14: CGFloat = 14
        public static let s16: CGFloat = 16
        public static let s18: CGFloat = 18
        public static let s20: CGFloat = 20
        public static let s24: CGFloat = 24
        public static let s32: CGFloat = 32
    }

    public enum Radius {
        public static let tag: CGFloat = 4
        public static let small: CGFloat = 6
        public static let control: CGFloat = 8
        public static let card: CGFloat = 10
        public static let panel: CGFloat = 12
        /// Segmento e marcador de ritmo da barra de um limite do Claude Code.
        public static let planSegment: CGFloat = 1.5
        public static let planPace: CGFloat = 1
    }

    public enum Size {
        public static let windowMin = CGSize(width: 1280, height: 800)
        public static let windowDefault = CGSize(width: 1440, height: 900)
        public static let header: CGFloat = 52
        /// 220 de conteúdo mais 12 de respiro de cada lado, como no desenho.
        public static let sidebar: CGFloat = 244
        public static let sidebarPadding: CGFloat = 12
        public static let inspector: CGFloat = 340
        public static let navItem: CGFloat = 36
        public static let buttonBar: CGFloat = 32
        public static let button: CGFloat = 36
        public static let chip: CGFloat = 28
        public static let segmentCompact: CGFloat = 26
        public static let segment: CGFloat = 30
        public static let toggle = CGSize(width: 44, height: 26)
        public static let toggleKnob: CGFloat = 20
        public static let badge = CGSize(width: 20, height: 18)
        /// Altura da linha do nome de um astro no grafo.
        public static let planetNameLine: CGFloat = 16
        public static let readingColumn: CGFloat = 640
        public static let commandBar: CGFloat = 52
        /// Painel da barra de menus: largura fixa, altura pelo conteúdo.
        public static let menuBarPanel: CGFloat = 320
        public static let menuBarRow: CGFloat = 28
        public static let menuBarIcon: CGFloat = 18
        /// A estrela do ícone, em fração do lado: o raio do disco e o da coroa.
        public static let menuBarDiscRatio: CGFloat = 0.26
        public static let menuBarCoronaRatio: CGFloat = 0.42
        /// Com leitura do Claude Code: o disco menor e o anel de uso no lugar da coroa.
        public static let menuBarRingDiscRatio: CGFloat = 0.22
        public static let menuBarRingRatio: CGFloat = 0.39
        /// A linha de limite do Claude Code: a altura da barra (e do marcador de ritmo), a do
        /// segmento, a largura do marcador, o botão de atualizar, o ponto de "Atualizado há" e o
        /// cabeçalho da seção.
        public static let planMeter: CGFloat = 16
        public static let planSegment: CGFloat = 8
        public static let planPace: CGFloat = 1.5
        public static let planRefresh: CGFloat = 24
        public static let planDot: CGFloat = 6
        public static let planHeader: CGFloat = 20
        /// O painel ⌥Espaço abre com o topo a esta fração da altura útil da tela, contada de cima.
        public static let commandPanelDrop: CGFloat = 0.22
        /// Painel de comando (⌥Espaço e ⌘K): largura fixa, altura pelas linhas.
        public static let commandPalette: CGFloat = 640
        public static let commandRow: CGFloat = 40
        public static let commandFooter: CGFloat = 32
        /// Coluna do assunto de cada linha ("IR PARA", "AGENTE").
        public static let commandKind: CGFloat = 60
        /// Distância do ⌘K até o topo da janela.
        public static let commandPaletteTop: CGFloat = 96

        // Ficha, listas e campos
        public static let planetConfig: CGFloat = 52
        /// Altura de uma linha do prompt (mono 12/19).
        public static let promptLine: CGFloat = 19
        /// Interruptor pequeno dentro do botão "Começar em modo plano".
        public static let miniToggle = CGSize(width: 28, height: 16)
        public static let miniToggleKnob: CGFloat = 12
        /// Campo de busca das listas.
        public static let field: CGFloat = 34
        public static let fieldSmall: CGFloat = 30
        public static let avatar: CGFloat = 36
        public static let avatarSmall: CGFloat = 24
        public static let settingRow: CGFloat = 52
        public static let codeTag: CGFloat = 18
        public static let choiceChip: CGFloat = 30
        public static let statusDot: CGFloat = 10
        public static let qrCode: CGFloat = 196
        public static let popover: CGFloat = 320
        public static let popoverList: CGFloat = 280
        /// Balão de ajuda (`OrbitaTip`): a largura máxima, com o respiro; o texto quebra dentro dela.
        public static let tip: CGFloat = 300
        /// Menu suspenso (`OrbitaMenu`): nunca mais estreito que o gatilho nem que o mínimo, nem mais
        /// largo que o máximo; mais alto que o máximo (ou que a tela), a lista rola.
        public static let menuMinWidth: CGFloat = 200
        public static let menuMaxWidth: CGFloat = 420
        public static let menuMaxHeight: CGFloat = 400
        /// Linha de uma opção do menu (com detalhe, cresce) e a coluna da marca da opção escolhida.
        public static let menuRow: CGFloat = 30
        public static let menuCheck: CGFloat = 14

        public static let planetGraph: CGFloat = 28
        public static let planetGraphSelected: CGFloat = 36
        public static let lumeGraph: CGFloat = 48
        public static let lumeAvatar: CGFloat = 28
        public static let lumeBar: CGFloat = 18
        public static let searchField: CGFloat = 260
        /// Posição dos botões de janela dentro do cabeçalho.
        public static let trafficLightsLeading: CGFloat = 15
        public static let trafficLightsPitch: CGFloat = 20
        /// Onde começa a marca, depois dos botões de janela.
        public static let brandLeading: CGFloat = 96

        public static let reply: CGFloat = 32
        // Conversas, demandas e ficha
        /// A coluna de leitura de uma conversa: as falas não passam disto numa janela larga.
        public static let conversationColumn: CGFloat = 760
        /// A coluna das conversas diretas, na aba Conversa da página do agente. Com a barra lateral,
        /// a janela mínima ainda cabe a coluna de leitura inteira.
        public static let directList: CGFloat = 212
        /// O quadro de demandas e a lista de propostas: a coluna e as colunas de cada linha.
        public static let boardColumn: CGFloat = 860
        public static let demandOrigin: CGFloat = 150
        /// A coluna de quem trabalha na demanda: as esferas e os nomes, em até duas linhas.
        public static let demandAssignee: CGFloat = 190
        public static let demandState: CGFloat = 130
        /// Quanto uma esfera cobre a vizinha na pilha de participantes.
        public static let participantOverlap: CGFloat = 8
        /// A coluna da ficha do agente e dos Ajustes.
        public static let fichaColumn: CGFloat = 820
        /// O painel Revisar PR, numa folha por cima da janela (que tem pelo menos 1280 × 800).
        public static let reviewSheet = CGSize(width: 880, height: 720)
        /// A altura mínima do editor do contexto e a da memória e do manual.
        public static let contextEditor: CGFloat = 260
        public static let memoryEditor: CGFloat = 140
        /// A bolinha de cor da ficha.
        public static let colorSwatch: CGFloat = 22

        // Céu
        /// Os dois discos em volta da estrela.
        public static let coronaOuter: CGFloat = 92
        public static let coronaInner: CGFloat = 68
        /// A área de clique de um planeta e a largura da de uma linha.
        public static let planetHit: CGFloat = 44
        public static let linkHit: CGFloat = 14
        /// A ponta da seta do sinal, junto de quem foi chamado.
        public static let signalArrow: CGFloat = 7
        /// A amostra de linha na legenda.
        public static let legendSample: CGFloat = 26

        // Órbitas (os ambientes)
        /// O emblema no seletor da barra lateral, no menu dele e na barra de menus.
        public static let orbitEmblem: CGFloat = 30
        public static let orbitEmblemSmall: CGFloat = 22
        /// O seletor, no alto da barra lateral.
        public static let orbitSwitcher: CGFloat = 52
        /// A tela Órbitas: a largura mínima de um cartão, a coluna de todos e a altura do sistema desenhado.
        public static let orbitCard: CGFloat = 300
        public static let orbitColumn: CGFloat = 1080
        public static let orbitMiniature: CGFloat = 156
        /// A estrela e o planeta do sistema desenhado, e quanto da estrela o símbolo ocupa.
        public static let orbitStar: CGFloat = 40
        public static let orbitPlanet: CGFloat = 13
        public static let orbitSymbolRatio: CGFloat = 0.46
        /// A folha de criar e editar, com a prévia à esquerda.
        public static let orbitSheet = CGSize(width: 720, height: 568)
        public static let orbitPreview: CGFloat = 272
        public static let orbitPurposeField: CGFloat = 52
        /// O botão de um símbolo.
        public static let orbitChoice: CGFloat = 34
    }

    /// Traços.
    public enum Stroke {
        public static let hairline: CGFloat = 1
        /// A coroa da estrela no ícone da barra de menus.
        public static let menuBarCorona: CGFloat = 1.2
        /// O anel de uso do Claude Code no ícone da barra de menus.
        public static let menuBarRing: CGFloat = 2
        public static let beam: CGFloat = 1.6
        /// O sinal entre dois planetas: o tracejado que corre, quanto ele anda a cada ciclo e o
        /// halo por baixo dele e da ligação escolhida.
        public static let beamDash: [CGFloat] = [6, 14]
        public static let beamTravel: CGFloat = 40
        public static let beamHalo: CGFloat = 6
        /// Anel de foco do teclado nos controles próprios (controle segmentado).
        public static let focus: CGFloat = 1.5
    }

    /// Opacidades com nome.
    public enum Opacity {
        /// Controle que aparece mas ainda não funciona ou está desligado.
        public static let disabled: Double = 0.55
        /// A coroa da estrela no ícone da barra de menus, mais fraca que o disco.
        public static let menuBarCorona: Double = 0.55
        /// O trilho do anel de uso, sob o arco.
        public static let menuBarRingTrack: Double = 0.3
        /// O segmento aceso só em parte começa nesta opacidade e chega a 1 quando cheio.
        public static let planSegmentFloor: Double = 0.3
        /// Véu sobre a janela com o ⌘K aberto.
        public static let scrim: Double = 0.5
        /// Fundo de item selecionado: a cor de destaque a 12%.
        public static let selectedFill: Double = 0.12
        /// A borda da cápsula do expediente ligado: a cor de destaque a 45%.
        public static let shiftBorder: Double = 0.45
        /// Céu: os brilhos do fundo, os discos da estrela, a linha entre dois planetas (a mais
        /// fraca é a que não toca o planeta escolhido) e o halo do sinal e da ligação escolhida.
        public static let halo: Double = 0.10
        public static let coronaOuter: Double = 0.10
        public static let coronaInner: Double = 0.16
        public static let link: Double = 0.7
        public static let linkDimmed: Double = 0.3
        public static let beamHalo: Double = 0.18
        /// Órbitas: o brilho da cor da órbita atrás do sistema dela, os anéis e a borda da aberta.
        public static let orbitGlow: Double = 0.16
        public static let orbitRing: Double = 0.32
        public static let orbitBorder: Double = 0.55
    }

    /// Brilho em volta das esferas: raio do desfoque e opacidade da cor.
    public enum Glow {
        public static let planet: (radius: CGFloat, opacity: Double) = (8, 0.45)
        public static let planetSelected: (radius: CGFloat, opacity: Double) = (9, 0.55)
        public static let lumeNear: (radius: CGFloat, opacity: Double) = (12, 0.7)
        public static let lumeFar: (radius: CGFloat, opacity: Double) = (30, 0.35)
        public static let lumeSmall: (radius: CGFloat, opacity: Double) = (7, 0.55)
        /// Céu: até onde vão o brilho quente do Lume e a nebulosa, em fração da área.
        public static let lumeHalo: CGFloat = 0.2
        public static let nebulaHalo: CGFloat = 0.42
        /// Órbitas: até onde vai o brilho atrás do sistema de um cartão, em fração dele.
        public static let orbitHalo: CGFloat = 0.5
        /// Os segmentos acesos da barra de um limite: `0 0 3px` a 55%.
        public static let planSegment: (radius: CGFloat, opacity: Double) = (1.5, 0.55)
        /// Sombra do aviso flutuante: `0 10px 30px rgba(0,0,0,.5)`.
        public static let toast: (radius: CGFloat, y: CGFloat, opacity: Double) = (15, 10, 0.5)
    }

    /// Durações das animações, em segundos. Com Reduce Motion nada disso roda.
    public enum Motion {
        /// Deslize do botão do interruptor.
        public static let toggle: Double = 0.15
        /// "◌ gerando prompt…": a opacidade vai e volta entre os dois valores.
        public static let shimmer: Double = 1.4
        public static let shimmerLow: Double = 0.25
        public static let shimmerHigh: Double = 0.7
        /// Balão de ajuda: o mouse parado tanto tempo sobre o alvo o abre; saindo de um balão,
        /// o próximo abre sem espera dentro da folga. Balão e menu aparecem num esmaecer curto.
        public static let tipDelay: Double = 0.6
        public static let tipGrace: Double = 0.5
        public static let floatingFade: Double = 0.12
        /// O sinal entre dois planetas: um ciclo do tracejado.
        public static let beam: Double = 1.6
    }
}

extension Color {
    /// Cor sRGB a partir de `0xRRGGBB`.
    public init(hex: UInt32, opacity: Double = 1) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: opacity
        )
    }
}
