import SwiftUI

/// Tokens do "Observatório orbital" (`docs/DESIGN.md`). Cores, fontes e tamanhos saem daqui,
/// nunca de valores soltos nas telas. App só em tema escuro na v1.
public enum Tokens {
    public enum Colors {
        // Fundos
        public static let bg = Color(hex: 0x04070C)
        public static let bgChrome = Color(hex: 0x060A10)
        public static let bgSidebar = Color(hex: 0x05090E)
        public static let surface = Color(hex: 0x070C12)
        public static let surfaceRaised = Color(hex: 0x0A1017)
        public static let surfaceSelected = Color(hex: 0x0E1822)
        public static let segmentActive = Color(hex: 0x15212D)
        public static let commandBar = Color(hex: 0x0A1017, opacity: 0.92)

        // Bordas
        public static let borderSubtle = Color(hex: 0x121B25)
        public static let border = Color(hex: 0x1E2A37)
        public static let borderStrong = Color(hex: 0x2A3A4C)
        public static let borderDashed = Color(hex: 0x3A4A5C)
        public static let windowBorder = Color(hex: 0x1A2430)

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
        public static let attentionBg = Color(hex: 0x15110A)
        public static let attentionBorder = Color(hex: 0x5C4518)
        public static let danger = Color(hex: 0xFF9B8A)
        public static let dangerBorder = Color(hex: 0x4A2A2A)

        public static let success = Color(hex: 0x7CE3A6)
        public static let onSuccess = Color(hex: 0x06170D)
        /// Aviso discreto em texto corrido ("Conexão não oficial…").
        public static let warningText = Color(hex: 0xC9A766)
        /// Fundo do cartão tracejado âmbar (regra proposta).
        public static let attentionCard = Color(hex: 0x120F09)
        public static let lumeTitle = Color(hex: 0xFFD27A)

        // Listas e cartões das telas de configuração, tarefas e log
        public static let rowDivider = Color(hex: 0x101821)
        public static let cardBorder = Color(hex: 0x16212C)
        public static let rowSelected = Color(hex: 0x0B1820)
        public static let contextHighlight = Color(hex: 0x10202B)
        public static let correctionBorder = Color(hex: 0x1B3442)
        public static let correctionBg = Color(hex: 0x07121A)
        public static let projectBorder = Color(hex: 0x2A2350)
        public static let projectBg = Color(hex: 0x0B0A16)
        public static let projectChipBorder = Color(hex: 0x3D3366)
        public static let projectChipText = Color(hex: 0xC9B8FF)
        public static let codeTagBorder = Color(hex: 0x2A4A55)
        public static let codeTagText = Color(hex: 0x8FE3EF)
        /// Editor do prompt para Claude Code (`PromptEditor`).
        public static let promptBg = Color(hex: 0x050B10)
        public static let promptBorder = Color(hex: 0x1B3442)
        /// Marcador ⟨…⟩ de lacuna dentro do prompt e divisória entre lacunas.
        public static let gapMarkerBg = Color(hex: 0x2A2010)

        // Etiquetas de veredito
        public static let tagQuiet = Color(hex: 0x16212C)
        public static let tagNotice = Color(hex: 0x8FE3EF)
        public static let tagAskBg = Color(hex: 0x2A2010)
        public static let tagCorrectedBg = Color(hex: 0x1E1838)
        /// Borda da etiqueta "deduzido" no manifesto em formação (`Lancar1`).
        public static let inferredBorder = Color(hex: 0x4B3F7A)

        /// Avatares de contato, em rodízio.
        public static let avatars: [Color] = [Color(hex: 0x5FD4E6), Color(hex: 0x7CE3A6), Color(hex: 0xB49BFF), Color(hex: 0xFFD27A)]

        // Órbitas
        public static let orbitComunicacao = Color(hex: 0x5FD4E6)
        public static let orbitProjetos = Color(hex: 0xB49BFF)
        public static let orbitMaquina = Color(hex: 0x7CE3A6)

        // Céu
        public static let starDust = Color(hex: 0x6B7B8E)
        public static let sourceStar = Color(hex: 0xE6EDF3)
        public static let pausedLine = Color(hex: 0x5B6B7E)
        public static let moon = Color(hex: 0xBFEFF6)
        public static let lumeLabel = Color(hex: 0xFFE2A8)
        public static let lumeGlow = Color(red: 1, green: 190 / 255, blue: 90 / 255)
        public static let lumeGlowFar = Color(red: 1, green: 170 / 255, blue: 60 / 255)
        public static let corona = Color(hex: 0xFFB547)
        public static let nebula = Color(red: 120 / 255, green: 90 / 255, blue: 220 / 255)
        public static let eclipseBorder = Color(hex: 0x6B7B8E)

        // Ligações no Sistema
        /// Balão do arraste de ligar.
        public static let hintBg = Color(hex: 0x07121A, opacity: 0.96)
    }

    /// Gradientes das esferas: luz, cor da órbita e sombra.
    public enum Spheres {
        public static let cyan: [Color] = [Color(hex: 0xDFFBFF), Color(hex: 0x5FD4E6), Color(hex: 0x0E5866)]
        public static let violet: [Color] = [Color(hex: 0xEEE6FF), Color(hex: 0xB49BFF), Color(hex: 0x4B3596)]
        public static let green: [Color] = [Color(hex: 0xE6FFF0), Color(hex: 0x7CE3A6), Color(hex: 0x1D6B45)]
        public static let amber: [Color] = [Color(hex: 0xFFF4E0), Color(hex: 0xF2B04C), Color(hex: 0x7A3D0A)]
        public static let eclipse: [Color] = [Color(hex: 0x2A3644), Color(hex: 0x0A1017)]
        public static let star: [Color] = [Color(hex: 0xFFF6DC), Color(hex: 0xFFD27A), Color(hex: 0xF29B38)]
    }

    public enum Fonts {
        static let grotesk = "Space Grotesk"
        /// Nome da família mono, para o `NSTextView` do prompt.
        public static let mono = "JetBrains Mono"
        /// Tamanho do texto do prompt (mono 12/19).
        public static let promptSize: CGFloat = 12

        /// Título de tela e nome do agente no inspetor.
        public static func display(_ size: CGFloat = 22) -> Font {
            .custom(grotesk, fixedSize: size).weight(.semibold)
        }
        /// Marca "Órbita" no cabeçalho.
        public static let brand = Font.custom(grotesk, fixedSize: 16).weight(.bold)
        /// Títulos de seção.
        public static func title(_ size: CGFloat = 16) -> Font {
            .custom(grotesk, fixedSize: size).weight(.semibold)
        }
        /// Nome do planeta no grafo: 14 pt no selecionado e no pedido de aprovação, 13 pt nos demais.
        public static func planetName(isProminent: Bool = false) -> Font {
            .custom(grotesk, fixedSize: isProminent ? 14 : 13).weight(.semibold)
        }
        /// "Lançar agente" no cabeçalho do Lançar e o nome do planeta no painel do Ajustar.
        public static let launchTitle = Font.custom(grotesk, fixedSize: 18).weight(.semibold)
        public static let launchPlanetName = Font.custom(grotesk, fixedSize: 20).weight(.semibold)
        /// Nome do agente no topo do inspetor.
        public static let inspectorName = Font.custom(grotesk, fixedSize: 21).weight(.semibold)
        /// Nome do planeta na tela de configuração.
        public static let configName = Font.custom(grotesk, fixedSize: 26).weight(.semibold)
        /// Título dos cartões de seção e da prévia ao vivo.
        public static let sectionTitle = Font.custom(grotesk, fixedSize: 17).weight(.semibold)
        /// Número grande do widget de métrica.
        public static let widgetValue = Font.custom(grotesk, fixedSize: 28).weight(.semibold)
        /// A porcentagem de cada limite do Claude Code (fase 7).
        public static let planPercent = Font.custom(grotesk, fixedSize: 22).weight(.semibold)
        /// Texto dos botões preenchidos.
        public static let button = Font.system(size: 13, weight: .semibold)
        /// Ícones (SF Symbols).
        public static let iconNav = Font.system(size: 13)
        public static let iconSearch = Font.system(size: 12, weight: .medium)
        public static let iconArrow = Font.system(size: 11, weight: .semibold)
        public static let iconClose = Font.system(size: 10, weight: .bold)
        public static let iconBar = Font.system(size: 14)
        /// O cadeado da frase de privacidade de uma fonte.
        public static let iconLock = Font.system(size: 10, weight: .medium)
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
        public static let smallMedium = Font.system(size: 11, weight: .medium)
        public static let bodyLargeMedium = Font.system(size: 14, weight: .medium)
        public static let bodyLargeSemibold = Font.system(size: 14, weight: .semibold)
        public static let avatar = Font.system(size: 13, weight: .semibold)
        public static let avatarSmall = Font.system(size: 11, weight: .semibold)
        /// Labels de seção e estados ("● EM ÓRBITA"). Sempre em CAIXA ALTA.
        public static let hudLabel = Font.custom(mono, fixedSize: 10)
        /// Nomes das órbitas sobre os anéis.
        public static let ringLabel = Font.custom(mono, fixedSize: 9)
        /// Horários, atalhos, contadores.
        public static let mono11 = Font.custom(mono, fixedSize: 11)
        public static let mono12 = Font.custom(mono, fixedSize: 12)
    }

    /// Espaçamento entre letras dos labels mono, em pontos (a 10 pt de corpo).
    public enum Tracking {
        /// 0.12em: labels de seção.
        public static let section: CGFloat = 1.2
        /// 0.10em: legenda e fontes.
        public static let legend: CGFloat = 1.0
        /// 0.08em: linha de estado do cabeçalho.
        public static let status: CGFloat = 0.88
        /// 0.06em: estado dos planetas no grafo.
        public static let planet: CGFloat = 0.6
        /// 0.05em: etiquetas de veredito.
        public static let tag: CGFloat = 0.5
        /// Rótulo da trajetória (0,04 em de 10 pt).
        public static let label: CGFloat = 0.4
        /// Nomes das órbitas nos anéis.
        public static let ring: CGFloat = 1.5
        /// 0.01em: marca "Órbita".
        public static let brand: CGFloat = 0.16
    }

    /// Grade de 4 pt.
    /// Entrelinha do texto do Lume e do balão (14 pt com 1,5 a 1,55 de altura).
    public static let chatLineSpacing: CGFloat = 5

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
        /// Cartões de seção das telas de configuração.
        public static let section: CGFloat = 14
        public static let checkbox: CGFloat = 5
        /// Balão da mensagem do usuário: cantos de 16 e a ponta (embaixo à direita) de 4.
        public static let bubble: CGFloat = 16
        public static let bubbleTail: CGFloat = 4
        /// Segmento e marcador de ritmo da barra de um limite do Claude Code.
        public static let planSegment: CGFloat = 1.5
        public static let planPace: CGFloat = 1
    }

    public enum Size {
        public static let windowMin = CGSize(width: 1280, height: 800)
        public static let windowDefault = CGSize(width: 1440, height: 900)
        public static let header: CGFloat = 52
        /// 220 de conteúdo mais 12 de respiro de cada lado, como no `.dc.html`.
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
        /// Caixa do ícone nos itens de navegação.
        public static let navIcon: CGFloat = 16
        public static let badge = CGSize(width: 20, height: 18)
        /// Altura da linha do nome de um astro no grafo.
        public static let planetNameLine: CGFloat = 16
        /// Largura máxima de um aviso sobre o grafo e de uma coluna de leitura.
        public static let banner: CGFloat = 420
        public static let readingColumn: CGFloat = 640
        /// Coluna da tela Modelos: cabe o planeta, o modelo, o esforço e o consumo numa linha.
        public static let modelsColumn: CGFloat = 760
        public static let commandBar: CGFloat = 52
        public static let approvalCard: CGFloat = 320
        /// Painel da barra de menus (fase 6): largura fixa, altura pelo conteúdo.
        public static let menuBarPanel: CGFloat = 320
        public static let menuBarRow: CGFloat = 28
        public static let menuBarSphere: CGFloat = 12
        public static let menuBarIcon: CGFloat = 18
        /// A estrela do ícone, em fração do lado: o raio do disco e o da coroa.
        public static let menuBarDiscRatio: CGFloat = 0.26
        public static let menuBarCoronaRatio: CGFloat = 0.42
        /// Com leitura do Claude Code (fase 7): o disco menor e o anel de uso no lugar da coroa.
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
        /// A estrela de uma fonte no título do cartão de Fontes (no quadro de `sourceStar`): o anel
        /// fraco e o disco.
        public static let sourceGlyphRing: CGFloat = 14
        public static let sourceGlyphDisc: CGFloat = 6
        /// Cada preferência de uma fonte em Fontes ("Atualizar a cada", "O anel da barra segue").
        public static let sourcePreference: CGFloat = 52
        /// O painel ⌥Espaço abre com o topo a esta fração da altura útil da tela, contada de cima.
        public static let commandPanelDrop: CGFloat = 0.22
        /// A menor área em que o Órbitas ainda cabe (janela mínima, com o inspetor aberto): só nas prévias.
        public static let orbitsMin = CGSize(width: 700, height: 748)
        /// A tela de Modelos numa janela estreita: só nas prévias.
        public static let modelsPreview = CGSize(width: 900, height: 760)
        /// Coluna da tela "Aguardando você".
        public static let approvalsColumn: CGFloat = 760
        /// Coluna da tela Planetas (fase 9): a esfera, o texto do planeta e os dois botões numa linha.
        public static let planetsColumn: CGFloat = 760
        /// O editor das instruções no cartão Função do editor do planeta (fase 9).
        public static let instructionsEditor: CGFloat = 320
        /// O campo do cron e o dos segundos em "Quando age".
        public static let cronField: CGFloat = 220
        public static let secondsField: CGFloat = 96
        /// Painel de comando (⌥Espaço e ⌘K): largura fixa, altura pelas linhas.
        public static let commandPalette: CGFloat = 640
        public static let commandRow: CGFloat = 40
        public static let commandFooter: CGFloat = 32
        /// Linha "TECLADO · …" que aparece com o foco no grafo.
        public static let keyboardHint: CGFloat = 24
        /// Coluna do assunto de cada linha ("IR PARA", "AGENTE").
        public static let commandKind: CGFloat = 60
        /// Distância do ⌘K até o topo da janela.
        public static let commandPaletteTop: CGFloat = 96

        // Configuração do agente, tarefas e log
        public static let planetConfig: CGFloat = 52
        public static let planetDetail: CGFloat = 32
        public static let previewAside: CGFloat = 400
        public static let logAside: CGFloat = 480
        public static let taskList: CGFloat = 340
        /// Coluna das lacunas e do contexto, ao lado do prompt.
        public static let gapAside: CGFloat = 280
        /// Altura de uma linha do prompt (mono 12/19).
        public static let promptLine: CGFloat = 19
        /// Interruptor pequeno dentro do botão "Começar em modo plano".
        public static let miniToggle = CGSize(width: 28, height: 16)
        public static let miniToggleKnob: CGFloat = 12
        public static let buttonFinal: CGFloat = 40
        public static let promptMarker: CGFloat = 18
        public static let contextCheck: CGFloat = 13
        /// Campo de busca das listas.
        public static let field: CGFloat = 34
        public static let fieldSmall: CGFloat = 30
        public static let avatar: CGFloat = 36
        public static let avatarSmall: CGFloat = 24
        public static let contactRow: CGFloat = 56
        public static let ruleRow: CGFloat = 40
        public static let settingRow: CGFloat = 52
        public static let ruleField: CGFloat = 44
        public static let iconButton: CGFloat = 28
        public static let projectCard: CGFloat = 120
        public static let verdictTag = CGSize(width: 84, height: 20)
        public static let codeTag: CGFloat = 18
        public static let pill: CGFloat = 24
        public static let choiceChip: CGFloat = 30
        /// Cartão "Lume sugere": a estrela e os botões.
        public static let suggestionStar: CGFloat = 22
        public static let suggestionButton: CGFloat = 30
        public static let logRow: CGFloat = 54
        public static let logTime: CGFloat = 44
        public static let logAgent: CGFloat = 104
        public static let logVerdict: CGFloat = 92
        public static let logConfidence: CGFloat = 64
        public static let logSearch: CGFloat = 220
        public static let checkbox: CGFloat = 16
        public static let stepLine: CGFloat = 24
        public static let stepIcon: CGFloat = 14
        public static let ruleEditor: CGFloat = 54
        public static let statusDot: CGFloat = 10
        public static let changeDot: CGFloat = 6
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
        public static let sectionTab: CGFloat = 38
        public static let tabUnderline: CGFloat = 2
        public static let filterDivider: CGFloat = 20

        public static let planetList: CGFloat = 14
        public static let planetGraph: CGFloat = 28
        public static let planetGraphSelected: CGFloat = 36
        public static let planetHeader: CGFloat = 48
        public static let lumeGraph: CGFloat = 48
        public static let lumeAvatar: CGFloat = 28
        public static let lumeBar: CGFloat = 18
        public static let reticle: CGFloat = 92
        public static let dot: CGFloat = 8
        public static let moon: CGFloat = 8
        /// Distância das luas ao centro do planeta selecionado.
        public static let moonOrbit: CGFloat = 34.4
        public static let coronaOuter: CGFloat = 92
        public static let coronaInner: CGFloat = 68
        public static let sourceStar: CGFloat = 18

        /// Esfera das linhas de Planetas e de Modelos.
        public static let rowSphere: CGFloat = 26

        // Ligações no Sistema
        /// Faixa em volta de uma ligação no céu onde o clique a pega.
        public static let linkHit: CGFloat = 12
        /// Anel do planeta que aceita a ligação durante o arraste (o quadro do botão do planeta).
        public static let linkRing: CGFloat = 44
        /// Até onde, do centro de um planeta, soltar o arraste cai nele.
        public static let linkDropReach: CGFloat = 30
        /// Widgets (CONTRACTS 6): altura do gráfico de linha e da barra da métrica com limite.
        public static let widgetChart: CGFloat = 88
        public static let widgetBar: CGFloat = 6
        /// Esferas do cabeçalho do inspetor da trajetória.
        public static let trajectoryHeaderSphere: CGFloat = 24
        public static let trajectoryArrow = CGSize(width: 40, height: 10)
        /// Menu da condição no inspetor da trajetória.
        public static let conditionField: CGFloat = 34
        public static let flare = CGSize(width: 72, height: 18)
        public static let searchField: CGFloat = 260
        /// Posição dos botões de janela dentro do cabeçalho.
        public static let trafficLightsLeading: CGFloat = 15
        public static let trafficLightsPitch: CGFloat = 20
        /// Onde começa a marca, depois dos botões de janela.
        public static let brandLeading: CGFloat = 96

        // Lançar
        public static let launchHeader: CGFloat = 64
        public static let launchAside: CGFloat = 440
        public static let manifestRow: CGFloat = 40
        public static let manifestLabel: CGFloat = 96
        public static let bubble: CGFloat = 520
        public static let answerChip: CGFloat = 34
        public static let reply: CGFloat = 32
        public static let stepDot: CGFloat = 10
        public static let stepLink: CGFloat = 28
        public static let protoplanet = CGSize(width: 220, height: 120)
        /// O painel da conversa com o Lume, por cima da tela; a altura encolhe com a janela.
        public static let lumePanel = CGSize(width: 560, height: 640)
        // Empresa (`docs/EMPRESA.md`)
        /// A coluna de leitura de uma conversa: as falas não passam disto numa janela larga.
        public static let conversationColumn: CGFloat = 760
        /// O quadro de demandas e a lista de propostas: a coluna e as colunas de cada linha.
        public static let boardColumn: CGFloat = 860
        public static let demandOrigin: CGFloat = 150
        public static let demandAssignee: CGFloat = 130
        public static let demandState: CGFloat = 130
        /// Quanto uma esfera cobre a vizinha na pilha de participantes.
        public static let participantOverlap: CGFloat = 8
        /// A coluna da ficha do agente e dos Ajustes.
        public static let fichaColumn: CGFloat = 820
        /// A altura mínima do editor do contexto e a da memória e do manual.
        public static let contextEditor: CGFloat = 260
        public static let memoryEditor: CGFloat = 140
        /// O campo de escrever de uma conversa cresce até esta altura.
        public static let composerMax: CGFloat = 140
        /// A bolinha de cor da ficha.
        public static let colorSwatch: CGFloat = 22
        public static let protoplanetCore: CGFloat = 14
        public static let protoplanetHalo: CGFloat = 28
        public static let launchPlanet: CGFloat = 32
        public static let checkIcon: CGFloat = 14
        public static let skeleton = CGSize(width: 120, height: 10)
        public static let jsonSheet = CGSize(width: 620, height: 560)
        public static let fieldEditor: CGFloat = 300
    }

    /// Traços do grafo.
    public enum Stroke {
        public static let hairline: CGFloat = 1
        /// A coroa da estrela no ícone da barra de menus.
        public static let menuBarCorona: CGFloat = 1.2
        /// O anel de uso do Claude Code no ícone da barra de menus.
        public static let menuBarRing: CGFloat = 2
        public static let reticle: CGFloat = 1.4
        public static let beam: CGFloat = 1.6
        public static let beamDash: [CGFloat] = [6, 14]
        /// Um ciclo do feixe percorre 40 pt, como o `stroke-dashoffset` do design.
        public static let beamTravel: CGFloat = 40
        public static let sourceDash: [CGFloat] = [2, 4]
        public static let cardDash: [CGFloat] = [4, 3]
        public static let checkbox: CGFloat = 1.5
        /// Anel de foco do teclado nos controles próprios (controle segmentado).
        public static let focus: CGFloat = 1.5
        /// Anel do passo atual do andamento.
        public static let stepCurrent: CGFloat = 2

        // Ligações no Sistema
        /// A ligação selecionada: o feixe mais grosso e o halo largo por baixo dele.
        public static let beamSelected: CGFloat = 2.2
        public static let beamHalo: CGFloat = 6
        /// Linha que acompanha o cursor enquanto se arrasta para ligar.
        public static let linkDragDash: [CGFloat] = [2, 5]
        /// Anel do planeta que aceita a ligação; o que está sob o cursor fica mais grosso.
        public static let linkRing: CGFloat = 1.5
        public static let linkRingHovered: CGFloat = 2
    }

    /// Opacidades com nome: o que está apagado e as linhas do céu.
    public enum Opacity {
        /// Controle que aparece mas ainda não funciona (fases seguintes) ou está desligado.
        public static let disabled: Double = 0.55
        /// A coroa da estrela no ícone da barra de menus, mais fraca que o disco.
        public static let menuBarCorona: Double = 0.55
        /// O trilho do anel de uso, sob o arco.
        public static let menuBarRingTrack: Double = 0.3
        /// O segmento aceso só em parte começa nesta opacidade e chega a 1 quando cheio.
        public static let planSegmentFloor: Double = 0.3
        /// A estrela de uma fonte em Fontes: o anel conectado e, desconectada, o anel e o disco.
        public static let sourceGlyphRing: Double = 0.3
        public static let sourceGlyphRingOff: Double = 0.2
        public static let sourceGlyphDiscOff: Double = 0.55
        /// Véu sobre a janela com o ⌘K aberto.
        public static let scrim: Double = 0.5
        /// Fundo de item selecionado: a cor de destaque a 12%.
        public static let selectedFill: Double = 0.12
        /// A borda da cápsula do expediente ligado: a cor de destaque a 45%.
        public static let shiftBorder: Double = 0.45
        public static let ringComunicacao: Double = 0.35
        public static let ringProjetos: Double = 0.28
        public static let ringMaquina: Double = 0.22
        public static let ringLabel: Double = 0.8
        public static let sourceLine: Double = 0.45
        public static let pausedSourceLine: Double = 0.5
        public static let pausedBeam: Double = 0.6
        /// Centro dos dois brilhos do fundo.
        public static let halo: Double = 0.10
        public static let coronaOuter: Double = 0.10
        public static let coronaInner: Double = 0.16
        /// Núcleo e halo do protoplaneta (`Lancar1`).
        public static let protoplanetCore: Double = 0.7
        public static let protoplanetHalo: Double = 0.08
        /// Fundo do aviso com Desfazer (`Lancar3`).
        public static let toast: Double = 0.95
        /// Luz quente do Lume no alto da conversa (`radial-gradient … rgba(255,190,90,.06)`).
        public static let lumeWash: Double = 0.06

        // Ligações no Sistema
        /// Halo da ligação selecionada.
        public static let beamHalo: Double = 0.18
        /// Anel dos planetas que aceitam a ligação, menos o que está sob o cursor.
        public static let linkRing: Double = 0.55
    }

    /// Brilho em volta das esferas: raio do desfoque e opacidade da cor.
    public enum Glow {
        public static let planet: (radius: CGFloat, opacity: Double) = (8, 0.45)
        public static let planetSelected: (radius: CGFloat, opacity: Double) = (9, 0.55)
        public static let lumeNear: (radius: CGFloat, opacity: Double) = (12, 0.7)
        public static let lumeFar: (radius: CGFloat, opacity: Double) = (30, 0.35)
        public static let lumeSmall: (radius: CGFloat, opacity: Double) = (7, 0.55)
        /// Passo atual do andamento da tarefa.
        public static let step: (radius: CGFloat, opacity: Double) = (5, 0.5)
        /// Os segmentos acesos da barra de um limite: `0 0 3px` a 55%.
        public static let planSegment: (radius: CGFloat, opacity: Double) = (1.5, 0.55)
        /// Sombra do aviso flutuante: `0 10px 30px rgba(0,0,0,.5)`.
        public static let toast: (radius: CGFloat, y: CGFloat, opacity: Double) = (15, 10, 0.5)
        /// Brilho do anel do planeta sob o cursor no arraste de ligar.
        public static let linkRing: CGFloat = 5
        /// Alcance dos dois brilhos do fundo, em fração da área (28% e 35% do canto mais distante no CSS).
        public static let lumeHalo: CGFloat = 0.2
        public static let nebulaHalo: CGFloat = 0.42
    }

    /// Durações das animações, em segundos. Com Reduce Motion nada disso roda.
    public enum Motion {
        public static let reticle: Double = 18
        public static let corona: Double = 4
        public static let beam: Double = 1.6
        public static let flare: Double = 1.8
        public static let flareTilt: Double = -12
        public static let flareRest: Double = 0.35
        public static let coronaRest: Double = 0.55
        public static let coronaPeak: Double = 0.9
        public static let coronaSwell: CGFloat = 1.06
        /// Deslize do botão do interruptor.
        public static let toggle: Double = 0.15
        /// "◌ gerando prompt…": a opacidade vai e volta entre os dois valores.
        public static let shimmer: Double = 1.4
        public static let shimmerLow: Double = 0.25
        public static let shimmerHigh: Double = 0.7
        /// Disco do protoplaneta girando (`Lancar1`, animação `drift`).
        public static let disk: Double = 30
        /// Entrada do planeta recém-lançado (uma vez só).
        public static let arrival: Double = 0.8
        public static let arrivalScale: CGFloat = 0.3
        /// Balão de ajuda: o mouse parado tanto tempo sobre o alvo o abre; saindo de um balão,
        /// o próximo abre sem espera dentro da folga. Balão e menu aparecem num esmaecer curto.
        public static let tipDelay: Double = 0.6
        public static let tipGrace: Double = 0.5
        public static let floatingFade: Double = 0.12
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
