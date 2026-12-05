# Design — Observatório orbital

Identidade: um observatório escuro em que os agentes são planetas e o Lume é a estrela. O tema fica na camada de presença (as esferas como avatares, o brilho do Lume, os rótulos em mono); o trabalho acontece em conversas e cartões legíveis. Todo estado tem texto além da cor.

Referências: `design/empresa.png` e `design/limites.png`, com as versões que abrem no navegador em `design/standalone/`. Este arquivo descreve o app como ele é; onde o desenho diverge, vale este arquivo (ver "Diferenças do desenho").

## Tokens

Ficam em `OrbitaDesign`, no `enum Tokens`. Cor, fonte, espaço, raio e tamanho vêm sempre de lá, nunca de valor solto na View: um teste lê o código das telas e falha se aparecer. O app só tem tema escuro.

### Cores

| Token | Hex | Uso |
| --- | --- | --- |
| `bg` | `#04070C` | Fundo das áreas principais |
| `bgChrome` | `#060A10` | Cabeçalho e painéis |
| `bgSidebar` | `#05090E` | Barra lateral |
| `surfaceRaised` | `#0A1017` | Campos, chips, linhas, cartões |
| `surfaceSelected` | `#0E1822` | Item selecionado |
| `borderSubtle` / `border` / `borderStrong` | `#121B25` / `#1E2A37` / `#2A3A4C` | Divisórias; campos e controles; botões secundários e chips |
| `textPrimary` | `#E6EDF3` | Texto principal |
| `textSecondary` | `#C9D4E0` | Texto de apoio forte |
| `textTertiary` | `#A9B6C6` | Descrições |
| `textMuted` | `#8796A8` | Rótulos mono, horários (contraste ≥ 4.5:1 sobre `bg`) |
| `accent` | `#5FD4E6` | Ciano: ativo, seleção, ação primária, `@menção` (texto sobre ele: `onAccent`, `#031317`) |
| `attention` | `#F2B04C` | Âmbar: "pede você", proposta esperando (texto sobre ele: `onAttention`, `#1B1203`) |
| `attentionCard` / `attentionBorder` | `#120F09` / `#5C4518` | Cartão de proposta que espera |
| `danger` / `dangerBorder` | `#FF9B8A` / `#4A2A2A` | Falha |
| `success` | `#7CE3A6` | Conectado |
| `lumeTitle` | `#FFD27A` | O nome do Lume |
| `promptBg` / `promptBorder` | `#050B10` / `#1B3442` | Editor de texto longo (contexto, memória, manual) |

Esferas dos planetas (`Tokens.Spheres`): gradiente radial com ponto de luz em 35%/30%. Ciano `#DFFBFF → #5FD4E6 → #0E5866`; violeta `#EEE6FF → #B49BFF → #4B3596`; verde `#E6FFF0 → #7CE3A6 → #1D6B45`; âmbar `#FFF4E0 → #F2B04C → #7A3D0A`. A estrela do Lume: `#FFF6DC → #FFD27A → #F29B38`, com dois brilhos. A cor do planeta é a da ficha (`PlanetColor`).

### Tipografia

| Estilo | Fonte | Tamanho / peso | Uso |
| --- | --- | --- | --- |
| `brand` | Space Grotesk | 16 / 700 | A marca no cabeçalho |
| `launchTitle`, `inspectorName`, `configName` | Space Grotesk | 18, 21, 26 / 600 | Títulos de seção, de tela e o nome na ficha |
| `planPercent` | Space Grotesk | 22 / 600 | A porcentagem de cada limite do plano, com o sinal menor na mesma linha de base |
| `body`, `bodyLarge` | SF Pro (sistema) | 13, 14 / 400–600 | Texto corrido, campos, botões, falas (14, com entrelinha de 5) |
| `caption`, `small`, `badge` | SF Pro | 12, 11 | Metadados e selos |
| `hudLabel` | JetBrains Mono | 10, CAIXA ALTA, espaçamento de `Tokens.Tracking` | Rótulos de seção e estados ("● TRABALHANDO") |
| `mono11`, `mono12` | JetBrains Mono | 11, 12 | Horários, referências (`d4`), atalhos, editor de texto longo |

Space Grotesk e JetBrains Mono vão embutidas no pacote (licença OFL).

### Espaço, raios e tamanhos

- Grade de 4 pt; espaçamentos: 4, 6, 8, 10, 12, 14, 16, 18, 20, 24, 32. Abaixo da grade, só para ajuste fino: 1, 2 e 3.
- Raios: 4 (tags), 6 (botões pequenos), 8 (botões, campos), 10 (cartões), 12 (painéis).
- Janela mínima 1280×800, padrão 1440×900. Cabeçalho 52. Barra lateral 244 (220 de conteúdo mais 12 de cada lado).
- Colunas de leitura: conversa 760, quadro de demandas 860, ficha 820.
- Botões: 32 (barra), 36 (padrão). Campo 34. Chip 28. Toggle 44×26; o interruptor pequeno, 28×16. Avatar 36 (24 nas listas).
- Painel de comando: 640 de largura, linhas de 40, a 96 do topo da janela.
- Painel da barra de menus: 320 de largura, linhas de 28.
- Limites do plano: barra de 16 pt de altura, com segmentos de 8 pt e raio 1.5; os acesos com brilho de 1.5 pt a 55%; marcador de ritmo de 1.5 × 16.
- Ícone da barra de menus com leitura: o disco a 22% do quadro e o anel de uso a 39%, com traço de 2 pt sobre um trilho a 30%.
- Balão de ajuda até 300 de largura; menu suspenso de 200 a 420 de largura e até 400 de altura, linhas de 30.

## Componentes

Em `Sources/OrbitaDesign/Components/`. Todos têm prévia com dados fictícios.

| Componente | O que é |
| --- | --- |
| `PlanetSphere`, `LumeStar`, `OrbitaGlyph` | A esfera do agente, a estrela do Lume e a marca |
| `SpeakerAvatar`, `ConversationRow`, `ConversationNotice` | Quem fala, a fala (com `@Nome` em ciano) e o aviso do Órbita |
| `ProposalCardView` | O cartão de proposta, em todos os tipos e estados |
| `TeamMemberRow` | A linha de um agente na barra lateral: esfera, nome, cargo e estado |
| `ShiftSwitch` | A cápsula do expediente |
| `DemandRow`, `BoardTag`, `ParticipantStack` | A linha de uma demanda, os selos e os avatares empilhados |
| `PlanMeter`, `PlanLimitRow`, `PlanUsageReadout`, `PlanUsageDisconnectedRow` | Os limites do plano |
| `HUDLabel`, `Chip`, `ChoiceChip`, `SegmentedControl`, `OrbitaToggle`, `MiniToggle`, `PromptField`, `FieldCard`, `ReplyButton` | Controles |
| `PromptEditor` | Editor de texto longo, um `NSTextView` de verdade |
| `OrbitaMenu`, `OrbitaTipView`, `OrbitaFloating` | Menu suspenso, balão de ajuda e a camada flutuante dos dois |
| `QRCodeView` | O QR do WhatsApp |

Os textos de estado e de cartão saem de `CompanyPresentation`, para a tela, o VoiceOver e os testes dizerem a mesma coisa.

## Estados

Sempre símbolo, texto e cor.

| O quê | Estados |
| --- | --- |
| Agente | `○ EM ESPERA` · `● TRABALHANDO` · `◐ N GUARDADAS` (expediente desligado) · `◐ PEDE VOCÊ` (proposta dele esperando, ou demanda dele em "pede você") · `✕ FALHOU` |
| Demanda | `○ NOVA` · `○ NA FILA` · `● EM ANDAMENTO` · `◐ PEDE VOCÊ` · `● CONCLUÍDA` · `✕ DESCARTADA` |
| Proposta | `◐ ESPERA VOCÊ` · `● APROVADA` · `○ RECUSADA` · `○ VOCÊ COMENTOU` · `○ NÃO VALE MAIS` · `✕ NÃO DEU` |
| PR | `◐ PR #12 · ABERTO` (âmbar) · `● PR #12 · ACEITO` (ciano) · `○ PR #12 · FECHADO` (apagado) |
| Conversa de equipe | `◐ PAUSADA`, quando a trava segurou |
| Expediente | `EXPEDIENTE LIGADO` · `EXPEDIENTE DESLIGADO · N GUARDADAS` |

## Telas

A janela tem o cabeçalho, a barra lateral e a tela escolhida.

- **Cabeçalho.** A marca, a cápsula do expediente (a cápsula inteira liga e desliga, com o interruptor pequeno dentro) e o campo "Buscar ou comandar", que abre o ⌘K.
- **Barra lateral.** O Lume; EQUIPE, com cada agente (cargo e estado); Demandas, com quantas estão abertas; Propostas, com o selo âmbar do que espera você; CONVERSAS, só as de equipe, com `◐ PAUSADA` na que a trava segurou e um `+` que abre a Nova conversa; Ajustes.
- **Lume e conversa direta.** As falas numa coluna de leitura, com os cartões de proposta no meio delas, e o campo embaixo. "Limpar conversa…" apaga o histórico com o Lume, com confirmação. Na empresa vazia, o Lume convida a criar o primeiro agente.
- **Agente.** Duas abas: Conversa e Ficha.
- **Ficha.** Nome, cargo, modelo e cor; o contexto e a memória em editores de texto longo; as habilidades em chips, com o que cada uma dá embaixo. Com Código, o cartão Repositórios (nome curto, caminho, Tirar e "Adicionar pasta…"). Com Ler WhatsApp, o cartão "Escuta no WhatsApp" (as conversas, Tirar e "Adicionar conversa…", que busca no bridge enquanto você escreve); sem o WhatsApp conectado, ele manda conectar em Ajustes. O cartão Rotina tem a chave e três menus (dias, hora e minuto, de 5 em 5); o horário que o Lume pôs e não cabe nos menus aparece como está. Tirar uma habilidade tira do rascunho o que dependia dela. Tudo vale ao Salvar; "Apagar <agente>…" pede confirmação.
- **Conversa de equipe e de demanda.** O cabeçalho traz o tema e os participantes. Na de demanda, a referência, quem abriu e três selos que são menus: prioridade, responsável e estado ("pede você" é do responsável, e só aparece no menu quando é o estado atual); com PR, o selo dele, com "Abrir no GitHub" e "Conferir agora". A demanda que nasceu no WhatsApp mostra o pedido (onde, quem, quando e as palavras, com "Ver tudo" no texto longo). Ao escrever `@` no campo aparecem os nomes que casam. Quem "está escrevendo" é quem está num turno por causa daquela conversa. Pausada, a conversa mostra o Continuar. Com o expediente desligado, o campo avisa que a equipe guarda e responde quando ele ligar.
- **Nova conversa.** Tema, primeira mensagem e um chip `@Nome` por agente. Exige chamar alguém.
- **Demandas.** A lista por prioridade, com responsável, estado e a segunda linha ("d4 · aberta 09:12", "· PR #12 aberto", "do WhatsApp (<conversa>)"); as concluídas e descartadas recolhidas embaixo. O clique abre a conversa da demanda. A Nova demanda pede título, descrição, prioridade e responsável. A demanda muda no cabeçalho da conversa dela, não no quadro.
- **Propostas.** As que esperam em cima e as respondidas embaixo (as últimas 100). Embaixo de cada cartão, a conversa em que ela nasceu, que o clique abre.
- **Cartão de proposta.** O tipo em mono ("PROPOSTA · ALTERAÇÃO DE CÓDIGO"), quem propôs, o título, o corpo e Aprovar, Recusar e Comentar (que abre um campo no próprio cartão). A de contexto tem "Ver a diferença": o texto novo com o que entra em ciano e o que sai riscado, palavra por palavra. Na decisão, a pergunta é o título. A de código tem a grade (repositório com a branch, o que muda, como testa, rede), "Ver o plano" e a linha "Aprovado, <agente> trabalha na branch, faz commit e abre o PR. O merge é seu." A de agente diz a rotina em palavras.
- **Ajustes.** Cartões: Claude Code (o estado, a versão, "Entrar no Claude Code", "Verificar de novo" e, com outra credencial, "Usar assim mesmo"), Limites do plano (conectar, a leitura, de quanto em quanto lê, o que o anel segue, a porcentagem na barra, desconectar), WhatsApp (o QR, o número sem mostrar inteiro, Conectar e Desconectar, que pede confirmação porque apaga a sessão e as mensagens lidas; o aviso de conexão não oficial; quem escuta quantas conversas; "Nunca ler", com a busca para acrescentar; o prazo de retenção; a transcrição de áudios), o manual da empresa, o consumo de hoje e Abrir ao iniciar sessão.
- **Painel de comando.** No ⌘K, por cima da janela, e no ⌥Espaço, flutuando sobre qualquer app. Um campo e a lista de comandos, com o tipo de cada um à esquerda. Aprovar e recusar ficam no fim da lista, para o Enter depois do nome de um agente abrir a conversa e não responder a uma proposta. O que não casa vira "Pedir ao Lume".
- **Barra de menus.** O ícone é o anel de uso do plano (com a porcentagem, se ligada) e "◐ N" com as propostas que esperam. O painel: o estado, a chave do expediente, a linha das propostas (abre a tela), os limites do plano (ou a linha que leva aos Ajustes para conectar), a linha do painel de comando (avisa se o atalho está em uso), Abrir, Abrir ao iniciar sessão e Encerrar.
- **Notificações.** "<quem> pede você", com Aprovar e Recusar; o clique no corpo abre Propostas. Conversa pausada: o clique abre a conversa.

### Diferenças do desenho (`design/empresa.png`)

- A origem de uma demanda é quem criou, e o cabeçalho diz "aberta por você" em vez de "aberta por Ceres · origem: você, no Lume".
- A segunda linha da demanda no quadro é "d4 · aberta 09:12".
- O selo "IO · EM ANDAMENTO" virou dois menus (responsável e estado).
- O título do cartão de código é o da demanda, e o cartão ganhou o "Ver o plano".
- O Lume é uma tela, não um painel por cima; a ficha é uma aba ao lado da conversa do agente.

## Movimento

Poucas coisas se mexem: o interruptor (0.15 s), o brilho de "está escrevendo" (shimmer, 1.4 s), o balão de ajuda (abre depois de 0.6 s parado; na hora, se outro fechou há menos de 0.5 s) e o esmaecer de balões e menus (0.12 s). Com Reduce Motion, ou com `--still`, nada disso roda: só as mudanças de estado. Animação em ciclo não usa `repeatForever` nem `TimelineView(.animation)`, que redesenham a cada quadro e gastam CPU com o app parado.

## Ícone do app

A marca do cabeçalho (`OrbitaGlyph`: anel `accent` de 20 × 9 inclinado -20°, sol de raio 4 e planeta de raio 1.6, num gabarito de 22) sobre um céu escuro, no gabarito de ícone do macOS: tela de 1024, corpo de 824 com cantos contínuos de 185.4 e nada fora dele (sem sombra, para o macOS 26 não pôr o ícone dentro de outro quadrado). Cada unidade da marca vale 30. O sol é pintado como o `LumeStar` (gradiente `star` e os dois brilhos) e o planeta como uma esfera ciano. O fundo vai de `surfaceRaised` a `bg` com borda de `borderStrong` a `borderSubtle`. A poeira do céu (pontos `#6B7B8E`) só existe no ícone, com as posições e as cores copiadas no script. Abaixo de 64 px saem a poeira e a borda, e o anel tem pelo menos 1 px. `Scripts/make-icon.swift` gera `Resources/AppIcon.icns` e o `build-app.sh` só copia o arquivo.

## Acessibilidade

- Contraste mínimo 4.5:1 para texto (3:1 a partir de 24 pt).
- Todo controle é `Button`, `Toggle` ou `TextField` real, com `accessibilityLabel` em botões só de ícone.
- O rótulo falado nunca leva os símbolos da tela (●, ◐, ·): o estado de um agente é lido como "trabalhando", e uma fala como "Io, 09:12: …".
- Títulos de seção são cabeçalhos para o VoiceOver. Cada linha de demanda e cada cartão de proposta é lido como uma frase.
- Barra de menus: o ícone diz o estado por extenso ("Órbita, sessão do Claude Code 42 por cento usada, …"), e cada linha de limite é lida como uma frase com o nome, a porcentagem, a severidade e quando reinicia. "Abrir ao iniciar sessão" é uma linha só, com o estado como valor.
- `OrbitaMenu`: com o menu aberto, ↑ ↓ andam pelas opções (pulando títulos e opções desligadas, e dando a volta), Enter ou Espaço escolhem, Esc ou Tab fecham; um clique fora só fecha. O foco não sai do gatilho. O VoiceOver ouve "Menu, 3 opções" ao abrir e cada opção ao andar.
- ⌘K busca e comanda; ⌥Espaço abre o painel de qualquer app. No ⌘K o Tab não sai do campo: o painel cobre a tela, e quem sai é o Esc. ↑ ↓ andam pelos comandos e Enter roda.
- Nos editores de texto longo o Tab passa para o campo seguinte (⌥Tab escreve a tabulação).
- Os demais botões seguem o macOS: entram na ordem do Tab com "Navegação por teclado" ligada nos Ajustes do Sistema. Sem ela, o ⌘K alcança as telas, os agentes, as conversas e as propostas.
