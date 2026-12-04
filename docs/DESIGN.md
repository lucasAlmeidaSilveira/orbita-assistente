# Design — Observatório orbital

Identidade: um observatório escuro em que os agentes são planetas orbitando o Lume (estrela). O HUD futurista fica na camada de presença (orbe, órbitas, labels mono); o trabalho acontece em cards legíveis. Todo estado tem texto além da cor.

Referências: as imagens em `design/*.png`, as versões que abrem no navegador em `design/standalone/` e as fontes com os valores exatos em `design/source/*.dc.html`. Na dúvida entre este arquivo e o HTML, vale o HTML.

## Tokens

Implementar em `OrbitaDesign` como `enum Tokens` (cores num asset catalog ou como `Color` estáticas). App só em tema escuro na v1.

### Cores

| Token | Hex | Uso |
| --- | --- | --- |
| `bg` | `#04070C` | Fundo do canvas e das áreas principais |
| `bgChrome` | `#060A10` | Barra de título, sidebar, inspetor |
| `surface` | `#070C12` | Cards de seção, nós de fonte e saída |
| `surfaceRaised` | `#0A1017` | Campos, chips, linhas, cards internos |
| `surfaceSelected` | `#0B1820` / `#0E1822` | Item selecionado (lista, nav) |
| `borderSubtle` | `#121B25` | Divisórias |
| `border` | `#1E2A37` | Bordas de campos e controles |
| `borderStrong` | `#2A3A4C` | Bordas de botões secundários e chips |
| `textPrimary` | `#E6EDF3` | Texto principal |
| `textSecondary` | `#C9D4E0` | Texto de apoio forte |
| `textTertiary` | `#A9B6C6` | Descrições |
| `textMuted` | `#8796A8` | Labels mono, horários (contraste ≥ 4.5:1 sobre `bg`) |
| `accent` | `#5FD4E6` | Ciano: ativo, seleção, ação primária (texto sobre ele: `#031317`) |
| `attention` | `#F2B04C` | Âmbar: "pede você", urgência (texto sobre ele: `#1B1203`) |
| `attentionBg` / `attentionBorder` | `#15110A` / `#5C4518` | Cards de aprovação e lacunas |
| `orbitComunicacao` | `#5FD4E6` | Planetas e anel da órbita Comunicação |
| `orbitProjetos` | `#B49BFF` | Órbita Projetos; chips de projeto (`#C9B8FF` texto, `#3D3366` borda) |
| `orbitMaquina` | `#7CE3A6` | Órbita Máquina |
| `inferred` | `#C9B8FF` sobre borda `#4B3F7A` | Badge "deduzido" |
| `danger` | `#FF9B8A` sobre borda `#4A2A2A` | Remover |
| `star` | gradiente radial `#FFF6DC → #FFD27A → #F29B38` | Lume (com brilho `rgba(255,190,90,.55)`) |

Esferas dos planetas: gradiente radial com ponto de luz em 35%/30%. Ciano `#DFFBFF → #5FD4E6 → #0E5866`; violeta `#EEE6FF → #B49BFF → #4B3596`; verde `#E6FFF0 → #7CE3A6 → #1D6B45`; âmbar `#FFF4E0 → #F2B04C → #7A3D0A`; eclipse `#2A3644 → #0A1017` com borda `#6B7B8E`. A cor do planeta segue a órbita; agentes de urgência (Draugr) usam âmbar.

### Tipografia

| Estilo | Fonte | Tamanho / peso | Uso |
| --- | --- | --- | --- |
| `display` | Space Grotesk | 21–26 / 600 | Título de tela (ex.: "Proxima", "Tarefas") |
| `title` | Space Grotesk | 16–18 / 600 | Títulos de seção e de inspetor |
| `planetName` | Space Grotesk | 13–14 / 600 | Nome do planeta no grafo |
| `body` | SF Pro (sistema) | 13–14 / 400–500 | Texto corrido, campos, botões |
| `caption` | SF Pro | 11–12 / 400 | Metadados |
| `hudLabel` | JetBrains Mono | 10 / 400–500, espaçamento 0.12em, CAIXA ALTA | Labels de seção, estados ("● EM ÓRBITA") |
| `mono` | JetBrains Mono | 11–12 | Horários, prompt, atalhos |
| `planPercent` | Space Grotesk | 22 / 600 | Porcentagem de cada limite do Claude Code, com o sinal menor na mesma linha de base (fase 7) |

Space Grotesk e JetBrains Mono embutidas no bundle (licença OFL).

### Espaço, raios e tamanhos

- Grade de 4 pt; espaçamentos usados: 4, 6, 8, 10, 12, 14, 16, 18, 20, 24, 32. Abaixo da grade, só para ajuste fino: 2 e 3 (entrelinha, e um texto logo abaixo do outro) e 1 (o sinal colado ao número em "42%", `Space.s1`).
- Raios: 4 (tags), 6 (botões pequenos), 8 (botões, campos), 10–12 (cards), 14–16 (chips pill = altura/2).
- Janela mínima 1280×800. Sidebar 220 de conteúdo (244 com o respiro de 12 de cada lado, como no `.dc.html`). Inspetor 340 (detalhe de decisão: 480; manifesto: 440).
- Botões: 32 (barra), 36 (padrão), 40 (ação final). Toggle 44×26 (como no `Orbital.dc.html`). Chips 28–34 de altura.
- Limites do Claude Code (fase 7):
  - barra de 16 pt de altura, com 40 segmentos de 8 pt e raio 1.5;
  - os segmentos acesos com brilho de 1.5 pt a 55%, e o aceso só em parte começando em 30% de opacidade;
  - marcador de ritmo de 1.5 × 16, com raio 1;
  - botão de atualizar de 24, ponto de "Atualizado há" de 6 e cabeçalho da seção de 20.
- Ícone da barra com leitura (fase 7): o disco a 22% do quadro e o anel de uso a 39%, com traço de 2 pt sobre um trilho a 30%.
- Fontes (fase 7):
  - estrela da fonte com anel de 14 (a 30%) e disco de 6;
  - desconectada, a estrela fica mais apagada: anel a 20% e disco a 55%;
  - cada preferência numa linha de 52.

## Componentes

| Componente | Descrição |
| --- | --- |
| `PlanetView` | Esfera com gradiente da órbita. Tamanhos 14 (lista), 24–28 (cards, inspetor), 30–36 (grafo), 48 (cabeçalho). Brilho suave ao redor quando ativo. No Órbitas, o texto do planeta é só o nome; fora de órbita, embaixo dele vem só o estado ("◐ PEDE VOCÊ", "○ ECLIPSE", "✕ FALHANDO", "✕ ORÇAMENTO ESGOTADO", `StateLabel.orbitsText`). Em órbita é o normal, que a legenda explica, e fica sem linha (o planeta recém-lançado também: a esfera nova brilha). A função e o modelo ficam no inspetor, no balão do mouse (o resumo) e no rótulo falado. O texto fica à direita, ou à esquerda perto da borda ou do Lume, e embaixo da mira no selecionado (em cima, se embaixo cobrir uma esfera, o Lume ou o nome de um anel); se cruzar outro texto, uma esfera, o Lume ou o nome de um anel, vai para o outro lado, embaixo ou em cima (`OrbitLayout.labelSides`, com o tamanho medido por `PlanetLabelMetrics`). |
| `LumeStar` | Estrela central (48 no grafo, 18–28 em avatares) com coroa pulsando. |
| `OrbitRings` | Elipses concêntricas (rx/ry ≈ 2.1) com traço 1 pt na cor da órbita a 22–35% de opacidade e o nome da órbita em `hudLabel` no topo de cada anel. |
| `Reticle` | Mira de HUD (quatro cantos) ao redor do planeta selecionado; gira em 18 s. |
| `StateLabel` | Símbolo + texto em `hudLabel` na cor do estado. Nunca só cor. |
| `Trajectory` | Linha tracejada (6/10–14) animada no sentido do fluxo; selecionada: 2.2 pt + halo de 6 pt a 18%. Pausada: tracejado 3/5 cinza. Rótulo em pílula mono no meio ("urgência · 2"). |
| `Port` | Círculo de 10 pt com borda de 2 pt na cor da trajetória; entrada compatível acende durante o arraste. |
| `AgentCard` (Fluxo) | 200×64, esfera 26, nome + função, estado + modelo em mono. Pausado: borda tracejada. |
| `ManifestFieldRow` | Label mono 96 pt · valor · estado: `definido` (check ciano), `deduzido` (badge violeta), `sua resposta` (ponto âmbar), `deduzindo…` (barra shimmer). |
| `LumeMessage` | Avatar estrela 28 + label "LUME" em `#FFD27A` + texto 14/1.55. Perguntas em cards com chips de resposta. |
| `UserBubble` | Alinhada à direita, fundo `#10202B`, borda `#1B3442`, cantos 16/16/4/16. |
| `ChoiceChip` | Pill; selecionado: borda `accent`, fundo `accent` a 12%, check. |
| Correção no log | "CORRIGIR · O QUE DEVERIA TER ACONTECIDO?" com um `ChoiceChip` por opção. Decisão sobre mensagem: "Virar tarefa", "Ignorar", "Pedir minha confirmação", "Estava certo". Decisão do Kepler que pôs a tarefa num projeto: "Projeto errado" (abre o menu "Projeto certo", com a Caixa geral e os projetos, menos o lugar em que a tarefa já está, e "Aplicar correção" só liga depois da escolha) e "Estava certo". Decisão do Kepler que descartou a tarefa: "Não era duplicata" e "Estava certo". Nas demais decisões sobre tarefa, só "Estava certo", com uma linha que diz onde aquilo se resolve. O título do detalhe fala de tarefa nas decisões do Kepler ("Kepler descartou uma tarefa repetida"). A regra proposta ("Lume propõe uma regra nova") é pedida quando você escolhe a correção; digitar o motivo não pede nada. Com o motivo diferente do que foi junto no último pedido, aparece embaixo o botão secundário "Propor regra com o motivo". Trocar a opção ou o projeto certo tira da tela a proposta anterior até a nova chegar. |
| `Segmented` | Fundo `surfaceRaised`, item ativo `#15212D`. É uma parada de foco só: ← → levam o anel de foco (borda `accent` de 1.5 pt) de um segmento ao outro sem mudar o valor, Espaço ou Enter confirmam. |
| `VerdictTag` | Mono 10, raio 4, largura mínima 84: TAREFA (ciano), IGNORADA (cinza), URGENTE (âmbar), ATENÇÃO (`#8FE3EF`), PEDE VOCÊ (âmbar sobre `#2A2010`), ALERTA (verde), CORRIGIDA (violeta). |
| `ApprovalCard` | Fundo `attentionBg`, borda `attentionBorder`, label mono âmbar, botão Aprovar âmbar + Recusar. Com `notice` (mesclar descarta um prompt), o título fica numa linha e o aviso vai embaixo, em âmbar 11 pt. 320 pt no Sistema; no painel da barra de menus ocupa a largura do painel. |
| `GapCard` | Fundo `attentionCard`, borda `attentionBorder`, label mono âmbar "LACUNAS · 1 DE 2 RESOLVIDA", uma pergunta por bloco com `ChoiceChip`s e o campo "Outra resposta…"; divisória `#2A2010`. Marcadores ⟨…⟩ âmbar sobre `#2A2010` dentro do prompt. |
| `PromptEditor` | `NSTextView` editável: mono 12/19, fundo `#050B10`, borda `#1B3442`, títulos `#` em ciano, o nome do projeto depois de "Projeto " em violeta (`projectChipText`), lacunas ⟨…⟩ em âmbar sobre fundo, sem quebrar a linha no meio. ⌘C sem seleção copia o prompt inteiro. |
| `PromptVersionMenu` | No cabeçalho do prompt, "editável · v3" em 11 pt `textMuted` vira um menu (com a seta `chevron.down`) quando há versão anterior guardada. O menu abre com o título "Versão atual: v3" e uma linha por versão anterior, da mais nova para a mais antiga: "Restaurar v2 · ontem 18:40" ("sem data" nas de antes de o histórico existir). Restaurar cria uma versão nova com o texto antigo, e o que estava no editor é gravado antes. Com a tarefa concluída, ou sem versão anterior, fica o texto de sempre, sem menu. VoiceOver: "Versões do prompt, versão 3, editável; 2 anteriores guardadas". |
| `Shimmer` | "◌ gerando prompt…": opacidade de 0.25 a 0.7 em 1.4 s, numa camada do Core Animation; parado (0.7) com Reduce Motion. |
| `CommandBar` | Barra inferior 52 pt com estrela, campo "Pergunte ou peça qualquer coisa ao Lume…", microfone (`MicButton`); Enter abre a conversa com o Lume com o texto como primeira mensagem. |
| `LumeActionCardView` | Uma mudança proposta pelo Lume na conversa: fundo `surfaceRaised`, borda `cardBorder` (`dangerBorder` quando é destrutiva), raio 12. Estado em mono ("◐ ESPERA VOCÊ" em `attention`, "● FEITO" em `success`, "○ RECUSADO" apagado, "✕ NÃO DEU" em `danger` com o motivo embaixo; no cartão de abrir, "↗ IR PARA" em `accent` e "● ABERTO"), o título 13 pt médio e o que acontece em 12 pt (em `danger` se destrutiva). Pendente, "Confirmar" (principal, ou `danger` se destrutiva) e "Recusar", de 32 pt; o cartão de abrir tem só o botão com o título. Enquanto o Helper executa, "◌ fazendo…" e os botões desligados. VoiceOver: "Confirmar: Pausar Kepler". |
| `LumeNote` | O que o app escreve na conversa sem ser fala do Lume ("✓ Draugr entrou em órbita."): 12 pt `textTertiary`, alinhado ao texto das falas. |
| `MicButton` | O microfone da barra do Lume, do Lançar e do painel de comando: círculo de 36 pt com borda `borderStrong` e o ícone `mic` em `textSecondary`. Um clique liga o ditado no campo ao lado; ouvindo, o ícone vira `mic.fill` e a borda fica `accent`, com "● OUVINDO" em mono à esquerda (o estado em texto, sem animação). O que se fala entra depois do que já estava escrito. Desliga no segundo clique, no Enter, quando o campo sai da tela e sozinho depois de 60 s; ligar em outro campo desliga o primeiro. Se não der para começar (permissão negada, sem reconhecimento local, sem microfone), o ícone vira `mic.slash` em `attention` e um balão de 280 pt diz o motivo e o caminho nos Ajustes do Sistema; no painel de comando o motivo vai no rodapé, porque um balão tiraria o foco do painel e o fecharia. VoiceOver: "Ditar" e "Parar o ditado". |
| `LaunchStepper` | Descrever · Ajustar · Lançar: ponto de 10 pt (atual com anel ciano, feito cheio), ligações de 28 pt. |
| `Protoplanet` | Disco de poeira 220×120 girando em 30 s (camada do Core Animation, parado com Reduce Motion), núcleo e halo; "PROTOPLANETA DRAUGR · 5 DE 9 DEFINIDOS". |
| `ManifestCard` | Caixa das linhas do manifesto, linhas de 40 pt com divisórias. |
| `QuestionCard` | Pergunta do Lume com 2 a 4 `ChoiceChip`s; "Confirmar respostas" manda as escolhas numa mensagem só. |
| `ListenSuggestionCard` | "Lume sugere", no fim de "Quem escutar": fundo `attentionCard`, borda tracejada `attentionBorder`, raio 12, estrela de 22 pt, "Lume sugere:" em `#FFD27A` semibold e o texto 13 pt: "Carlos está no projeto Loja e vocês conversaram esta semana. Escutar também?" ("vocês conversaram" porque a hora da última mensagem da conversa pode ser a de uma mensagem sua). Botão âmbar de 30 pt "Escutar Carlos" (primeiro nome; o VoiceOver ouve o nome inteiro) e o botão de texto "Agora não". Uma sugestão por vez; "Agora não", ou desligar a escuta da pessoa, guarda a sugestão dela por 7 dias. O texto do design ("mandou 3 pedidos com prazo") pediria ler conversa não escutada: o cartão só usa o projeto e a hora da última mensagem. |
| `NameOptionButton` | Opção de nome do planeta: nome, sentido e o domínio da fonte; escolher aplica nome, sentido e fonte sem chamar o Lume. |
| `ReplyButton` | Resposta rápida em pílula de 32 pt ("Trocar modelo"). |
| `WidgetRenderer` | Desenha um `WidgetSpec` (CONTRACTS 6). Cada folha é um cartão (fundo `correctionBg`, borda `promptBorder`): título à esquerda e os trechos finais em caixa alta à direita em mono ("TESTE · 7 DIAS"). Métrica: número em Space Grotesk 28 e, com limite, barra de 6 pt (âmbar no limite ou acima). Linha: Swift Charts, 88 pt, eixo só à direita. Lista: etiqueta conhecida vira `VerdictTag`, as outras ficam neutras; linha ignorada ou com falha fica apagada. Tarefa: círculo, título, projeto e prazo. Pilha: cartões a 10 pt. No Lançar é a "INTERFACE GERADA", com a esfera do planeta novo antes do título; sem mensagens, a lista diz onde não achou. |
| `PermissionList` | "PERMISSÕES": o que pode (check ciano) e o que não pode (✕ cinza). |
| `NewPlanetSphere` | Esfera âmbar do planeta recém-lançado, com brilho; aparece no Lançar, no grafo e no inspetor até a primeira decisão. |
| `UndoToast` | "Draugr entrou em órbita · escutando Grupo Produção" + Desfazer, no alto do grafo, por 30 s. |
| `UsageBar` | Barra do consumo do dia: 6 pt de altura, 120 de largura em Modelos. Ciano até 80% do limite, âmbar daí em diante, `danger` e cheia quando o dia acabou. Fica sempre ao lado do texto ("34.200 de 200.000 tokens hoje · ≈ US$ 0,09 · 41 chamadas"), que é quem diz os números; o VoiceOver lê o texto e pula a barra. |
| `KeyboardHint` | Pílula mono de 24 pt, em `accent`, que aparece só enquanto o grafo tem o foco do teclado: "TECLADO · ← → NA ÓRBITA · ↑ ↓ ENTRE ÓRBITAS · ↵ INSPETOR · ESPAÇO PAUSA" no Órbitas (embaixo da legenda) e "TECLADO · SETAS ESCOLHEM · ↵ INSPETOR · ESPAÇO PAUSA · L LIGAR · T TRAJETÓRIAS · ⌫ REMOVER" no Fluxo (em cima da barra do Lume). |
| `MenuBarGlyph` | Ícone da barra de menus: a estrela do Lume; com leitura do Claude Code (fase 7), o disco menor e o anel de uso do limite escolhido no lugar da coroa, com a porcentagem opcional ao lado. |
| `PlanMeter` | Barra de um limite do Claude Code: 40 segmentos acesos até a fração usada (o último só em parte, mais fraco) e o marcador de quanto da janela já passou. Ciano (`accent`), âmbar a partir de 70% e `danger` a partir de 90%. Um `Canvas` só. |
| `PlanLimitRow` | Linha de limite: nome e severidade ("△ ELEVADO", "▲ CRÍTICO"), detalhe, porcentagem em `planPercent`, a `PlanMeter`, o tempo até reiniciar e a hora em `textTertiary`. Antes da primeira leitura, a mesma altura, sem brilho correndo. |
| `PlanUsageReadout` | Seção Claude Code do painel da barra e de Fontes: cabeçalho com o plano ("MAX") e o botão de atualizar, uma `PlanLimitRow` por limite e a hora da leitura, ou o erro com o título e o que fazer. Desconectada, o painel mostra a `PlanUsageDisconnectedRow`, que leva a Fontes. |
| `ClaudeCodeSourceCard` / `WhatsAppSourceCard` | Cartões de Fontes: a `SourceGlyph`, o nome (e o plano), o estado e o botão do canto. O do Claude Code tem os limites nas mesmas linhas do painel, "Atualizar agora", as preferências (intervalo, o que o anel segue, a porcentagem), quem recebe os limites e a frase "🔒 Só leitura…". O do WhatsApp tem só o estado e o botão que abre a conexão na configuração do agente. |
| `MiniToggle` | Interruptor pequeno (28 × 16) das linhas de menu, como "Abrir ao iniciar sessão" no rodapé do painel. Só mostra o estado: quem liga é a linha inteira, que diz o estado ao VoiceOver. |
| `LegacyAppNotice` | Aviso do Orbita antigo no alto de Fontes. Fundo `attentionBg`, borda `attentionBorder`, raio 12, padding 16. De cima para baixo: "◐ ORBITA ANTIGO" em `hudLabel` âmbar, o texto em `body`, e a oferta de abrir ao iniciar sessão (linha com borda `attentionBorder` e raio 10, com o toggle, ou "Aprovar nos Ajustes" se o macOS espera aprovação). Por último, o botão âmbar compacto "Encerrar e mover para o Lixo…" e "Agora não" em `textTertiary`. O motivo de uma falha vem embaixo, em `danger`. Depois de "Agora não", fica a `LegacyAppLine` no fim da tela (mesmo fundo, o label, uma frase e o botão). Depois do Lixo, o recado "● ORBITA ANTIGO NO LIXO" em `surface`. |
| `FlowLinkMenu` | "LIGAR DRAUGR A…": lista de 264 pt, linhas de 34, ao lado do cartão de origem, com os destinos compatíveis (esfera, nome e "leva tarefa"), o escolhido com fundo `segmentActive` e ↵ à direita, e o rodapé "↑↓ ESCOLHER · ↵ LIGAR · ESC FECHAR". Abre com a tecla L. |

## Estados de agente

| Estado | Visual | Texto |
| --- | --- | --- |
| Em órbita (ativo) | Planeta colorido com brilho | `● EM ÓRBITA` (ou função + modelo) |
| Pede você | Anel âmbar inclinado pulsando (erupção) | `◐ PEDE VOCÊ` |
| Eclipse (pausado) | Esfera escura, borda tracejada | `○ ECLIPSE` |
| Novo | Mira + trajetória de entrada âmbar | `● NOVO` |
| Falhando / orçamento | Esfera com contorno `danger` | `✕ FALHANDO` / `✕ ORÇAMENTO ESGOTADO`; no inspetor, a linha de baixo diz `VOLTA 00:00 · 37 SEM DECISÃO` e o cartão vermelho explica como voltar antes. No cabeçalho, quem parou pelo orçamento sai da conta de "em órbita": `… · 1 SEM ORÇAMENTO` |

## Movimento

Órbitas e mira: rotação lenta (18–24 s). Coroa do Lume: 4 s. Feixes: 1.6 s (âmbar na trajetória de um planeta novo). Erupção: 1.8 s. Shimmer: 1.4 s. Disco do protoplaneta: 30 s. Entrada do planeta novo: cresce uma vez em 0.8 s. Com Reduce Motion: tudo parado, só mudanças de estado (sem animação de posição).

## Telas

| Tela | Fonte | Pontos-chave |
| --- | --- | --- |
| Sistema · Órbitas | `Orbital.dc.html` | Lume no centro, 3 anéis, planetas por órbita, fontes como estrelas fixas, legenda de estados, seletor Órbitas/Fluxo, inspetor do planeta (autonomia, luas/saídas, raciocínio recente), barra do Lume, card de aprovação. No inspetor, o cartão Modelo (fase 9) diz o modelo e, numa segunda linha, o esforço ("Esforço baixo"), com a seta `chevron.down` no canto; ele abre o menu de Modelos (os modelos com quando usar e o preço, o aviso do acesso que não está pronto, e o esforço), que vale na hora, como a autonomia. O cartão Gatilho fica da mesma altura. |
| Sistema · Fluxo | `Fluxo.dc.html` | Faixas por órbita, colunas Fontes → Agentes → Saídas, trajetórias com rótulo, arrastar para conectar, inspetor da trajetória (carga, condição, entrega, eventos do dia). |
| Planetas | sem desenho (fase 9) | Coluna de 760 pt, como Modelos: título, uma frase e "+ Lançar agente" (secundário, abre o Lançar). Um cartão por órbita, de dentro para fora, com o ponto da cor e "COMUNICAÇÃO · 2" em `hudLabel`; a órbita vazia diz "Nenhum planeta nesta órbita.". Cada linha: esfera de 26 (sem o arco de "pede você"), nome em `bodySemibold` com "PREDEFINIDO" em `hudLabel` nos nativos, a linha de estado com a função (`StateLabel`), o resumo em `caption` `textTertiary` e "Gatilho: Nova tarefa · Modelo: Claude Sonnet, esforço baixo" em `textMuted`; à direita, Editar (secundário) e Apagar… (perigo), de 32 pt. Apagar abre a confirmação do sistema, com Cancelar no Esc: "Apagar Kepler?" e "As decisões continuam no log; as ligações saem e os pedidos em Aguardando você expiram. Não dá para desfazer."; num predefinido, mais "Kepler é um planeta predefinido: apagado, não volta." O VoiceOver ouve a linha numa frase. Sem Helper, o motivo no lugar da lista. |
| Lançar · 1 Descrever | `Lancar1.dc.html` | Conversa com o Lume, até 3 perguntas com chips, manifesto em formação com estados por campo, protoplaneta. |
| Lançar · 2 Ajustar | `Lancar2.dc.html` | Modelo escolhido com motivo, teste nos últimos 7 dias, interface gerada, sugestão de conexão, permissões (pode / não pode), "Lançar em órbita". |
| Lançar · 3 Em órbita | `Lancar3.dc.html` | Planeta novo entra no anel com trajetória, aviso com Desfazer, inspetor do novo agente. |
| Lume (a conversa) | sem desenho; segue o `Lancar1` e o painel de comando | Um painel por cima da tela em que se está, aberto pelo clique na estrela do Órbitas (o nó do Lume é botão: "Conversar com o Lume"), pelo Enter na barra do Lume e por "Pedir ao Lume" no ⌘K. Véu preto a 50% sobre a janela, que fica desligada (sem clique nem atalho) enquanto ele está aberto; o painel no centro, com 560 pt de largura e até 640 de altura (encolhe com a janela, com 32 pt de margem), fundo `bg` com o brilho do Lume no alto, borda `borderStrong`, raio 12 e a sombra do ⌘K. Cabeçalho de 52 pt: a estrela de 18, "Lume" em 13 semibold e o modelo da conversa em `textMuted`; à direita, "Nova conversa" e o ✕ de 32 pt ("Fechar a conversa com o Lume"). Esc, o ✕ e o clique fora fecham, e a conversa continua lá até "Nova conversa". Vazio, a estrela, "O que você quer saber ou mudar?", uma frase dizendo que nada muda sem Confirmar e três respostas prontas. As falas usam `UserBubble` e `LumeMessage`; embaixo da fala do Lume vêm os `LumeActionCardView`, as perguntas, os nomes, as respostas prontas e as conexões, como no Lançar. O agente novo aparece embaixo da última fala com rascunho: "AGENTE NOVO · RASCUNHO" em `accent` e o estado à direita ("FALTA RESPONDER", "FALTA CORRIGIR", "FALTA TESTAR" em `attention`, "PRONTO PARA LANÇAR" em `success`), o `ManifestCard` com os 9 campos (só leitura: "Para mudar um campo, peça ao Lume."), os problemas em `danger`, a interface gerada depois do teste, "Testar no histórico" e "Lançar em órbita ⌘↵". Um cartão "Abrir" fecha o painel e leva à tela. Embaixo, o campo de 52 pt "Pergunte ou peça qualquer coisa", com microfone e enviar. Se o Helper reinicia, o aviso âmbar oferece começar de novo. |
| Editor do planeta (o do Proxima) | `Proxima.dc.html`; o resto sem desenho (fase 9) | Abre para todo planeta, predefinido também, por cima da tela de onde veio ("‹ Sistema" ou "‹ Planetas"). Cabeçalho do Proxima, com "PREDEFINIDO" em `hudLabel` ao lado do nome dos nativos. Abas Planeta · [Conexão · Quem escutar · Projetos] · Função · [Privacidade] · Log de decisões; as do WhatsApp só com a fonte ligada no rascunho, e a linha rola de lado quando não cabe. **Planeta**: Nome e Função lado a lado, Resumo e Sentido do nome (`LabeledField`), a frase de que renomear não muda o histórico; Órbita (`Segmented`); "Quando age" (`Segmented` Evento · Agenda · Intervalo · Manual, com os eventos em `ChoiceChip`, o cron com a leitura "Sexta 18:00", os segundos, ou "Nada dispara este planeta sozinho."); "Recebe de" (WhatsApp, Claude Code), "Produz" (Tarefa, Alerta, Resumo, Prompt de código, cada uma dizendo a permissão que liga junto) e "Pode ler" (Ler mensagens, presa com o WhatsApp; Ler o repositório), em linhas com caixa e o que a opção faz; Autonomia (`Segmented`) ao lado do cartão Modelo (o menu do inspetor, valendo ao salvar); as ligações gravadas e onde mudá-las. Depois as seções do WhatsApp, como no desenho. **Função**: o cartão Instruções ("ORIGINAL" ou "SUAS INSTRUÇÕES" em âmbar, "390 de 4.000 caracteres", "Restaurar original" secundário, o `PromptEditor` de 320 pt e, em `textTertiary` com `</>`, a regra que o código aplica pela forma do manifesto); o cartão de regras, "O que vira tarefa" (Criar tarefa quando) em quem cria tarefa de mensagem e "Regras" (Fazer quando) nos outros, com a sensibilidade. Depois Privacidade e, no fim, o cartão "Apagar Kepler" com borda `dangerBorder`, o que sai e o que fica e o botão de perigo "Apagar Kepler…", que abre a mesma confirmação de Planetas. **À direita**: com a fonte WhatsApp, a prévia ao vivo; sem ela, "O que muda ao salvar" (uma linha por campo, as ligações em `attention` e "Antes de salvar, resolva" em `danger`). O rodapé tem "N alterações" ou "Tudo salvo", Descartar e Salvar; com a prévia ao lado, diz também as ligações que mudam e os problemas, e o Salvar fica desligado enquanto houver problema. A prévia não chama o modelo sozinha (fase 6): com mensagens sem prévia, a coluna mostra "◌ 12 de 20 mensagens sem prévia" em `attention` e o botão secundário "Atualizar prévia" ("Atualizando…" enquanto roda); o rodapé soma "· 12 sem prévia". |
| Log de decisões | `Log.dc.html` | Linha do tempo com filtros, detalhe com contexto, raciocínio passo a passo, correção que vira regra e reprocessamento. |
| Modelos | sem desenho (fases 5, 6 e 8) | Coluna de 760 pt. Um cartão por provedor, com a chave. O da Anthropic tem, embaixo do nome, o `Segmented` compacto "Chave de API · Claude Code" (fase 8); o selo do canto segue o acesso escolhido ("● Chave no Keychain", "● Claude Code conectado", "◐ Sem login", "◐ Login vencido", "◐ Claude Code não instalado", "◐ Outra credencial", "● Outra credencial aceita", "◐ Verificando o Claude Code"), na cor da órbita Máquina quando pronto e em âmbar quando falta algo. Com o Claude Code, o campo da chave dá lugar ao painel: o estado em texto (`body` forte), a versão e até quando vale o login (`caption`, apagado), o que o estado quer dizer e o que fazer, o erro da última chamada em `danger` ("✕ Limite do plano do Claude Code até 19:07"), os botões ("Entrar no Claude Code", principal sem login ou com ele vencido; "Usar assim mesmo", com outro método de login; "Verificar de novo", principal quando o `claude` não está no Mac) e, sempre, o aviso de que as chamadas contam no mesmo limite do seu uso do Claude Code. "Modelo de cada agente": o Lume, com o menu "Conversa: Claude Sonnet" (o modelo da conversa no painel do Lume, com os mesmos itens do menu dos agentes) e a linha "A conversa usa o modelo escolhido aqui. O Lançar usa sempre o Claude Fable.", e cada planeta, com o menu do modelo (nome, quando usar e preço por milhão), o menu do esforço (padrão do agente, baixo, médio, alto), a `UsageBar` com o consumo de hoje e o botão "Limites", que abre os dois limites num popover. O menu do modelo avisa quando o acesso escolhido não está pronto ("Falta a chave da Anthropic", "O Claude Code não está pronto"). Com o dia esgotado, a linha ganha "✕ Esgotado · volta 00:00 · 37 sem decisão. Para voltar antes, suba o limite." No alto da seção, o total do dia; embaixo, os preços de tabela e o aviso de que o custo é estimativa ou, pelo Claude Code, de que as chamadas contam no limite do plano e o custo é o que seria pela chave. |
| Tarefas | `Tarefa.dc.html` | Lista por projeto com marca `</> código`, detalhe com origem, andamento, prompt editável, lacunas, contexto usado, Copiar / Abrir no Claude Code / modo plano. |
| Aguardando você | sem desenho (fase 6) | Coluna de 760 pt, com título e uma frase. Um cartão por pedido, nas cores do `ApprovalCard`: esfera do agente (sem o arco: ali todos pedem), "◐ KEPLER PEDE" e a hora em mono, o título inteiro, o aviso do que sai junto, e os botões Ver no log, Recusar e Aprovar (âmbar). Sem pedido: "Nada esperando por você…"; sem Helper, o motivo. É para onde levam o "Ver todos" da barra de menus e a notificação de um pedido. |
| Painel da barra de menus | sem desenho (fase 6) | 320 pt de largura, altura pelo conteúdo, fundo `bgChrome`, seções separadas por linha fina. **Lume**: estrela 28, "● ONLINE" (ou "◌ CONECTANDO", "✕ HELPER FORA DO AR") e "3 em órbita · 1 em eclipse". **Agentes**: linhas de 28 pt com esfera de 12, nome e o estado em texto ("◐ PEDE VOCÊ"); quem pede você, falha ou parou pelo orçamento vem primeiro; até 10, depois "+ 2 agentes"; clicar abre a janela no planeta. **Aguardando você · N**: até 3 `ApprovalCard` e "Ver todos" em âmbar. **Rodapé**: Abrir Órbita, Painel de comando (⌥Espaço; "⌥Espaço em uso" em `attention` se o sistema recusar o atalho) e Encerrar (⌘Q). O ícone da barra é a estrela do Lume (disco e coroa) em imagem de modelo; com uma leitura do Claude Code, vira o anel do limite escolhido (fase 7, linha "Barra de menus · limites"), com a porcentagem ao lado se ligada. Os pedidos aparecem ao lado como "◐ 2" quando há algum. |
| Painel de comando | sem desenho (fase 6) | 640 pt de largura, fundo `surfaceRaised`, borda `borderStrong`, raio 12. Campo de 52 pt com a estrela do Lume (18) e "Buscar ou comandar…" em 14 pt. Até 8 linhas de 40 pt: o assunto em mono (IR PARA, AGENTE, PEDIDO em `attention`, TAREFA, LIGAR, LUME em `lumeTitle`) numa coluna de 60 pt, o título em 14 pt, o detalhe em 12 pt `textTertiary`. A linha escolhida tem fundo `surfaceSelected`, título em peso médio e "↵" à direita. Rodapé de 32 pt em `bgChrome`: "↑↓ escolher · ↵ executar · esc fechar" em mono, ou "✕ motivo" em `danger` quando um comando não deu certo; sem Helper, "✕ HELPER FORA DO AR" à direita. Com texto, a última linha é sempre "Pedir ao Lume: “…”". À direita do campo fica o microfone (`MicButton`): o que você dita vira o texto da busca. O ⌥Espaço abre isto numa janela flutuante, no terço de cima da tela do cursor; o ⌘K abre a mesma view dentro da janela, a 96 pt do topo, sobre um véu preto a 50%. |
| Barra de menus · limites | `limites.png` (`standalone/limites.html`, fase 7) | O anel no ícone: sem leitura, normal, 70% e 90%, com e sem a porcentagem, com pedidos. A seção Claude Code do painel fica entre o Lume e os agentes, nos estados normal, 70%, 90%, erro com e sem números, carregando e desconectado. "Abrir ao iniciar sessão" fica no rodapé, com o `MiniToggle`. |
| Fontes | `fontes.png` (`standalone/fontes.html`, fase 7) | Coluna de 760 pt com o cartão do Claude Code (conectado, com erro, desconectado) e o do WhatsApp. No alto, enquanto o Orbita antigo estiver instalado, fica o `LegacyAppNotice`. "Encerrar e mover para o Lixo…" abre a confirmação do sistema. |
| Notificações | do macOS (fase 6) | **Pedido**: título "Kepler pede", corpo com o título do pedido e, na linha de baixo, o aviso do que sai junto; botões Aprovar e Recusar; sem som; com o app na frente vai só para a Central, sem faixa. Clicar no corpo abre "Aguardando você". **Alerta urgente**: título "Draugr · urgente", corpo só com o título do alerta (nunca o corpo dele, que pode trazer a mensagem), com o som padrão. Clicar abre o log na decisão. Alerta de nível ATENÇÃO não notifica. |

## Ícone do app

A marca do cabeçalho (`OrbitaGlyph`: anel `accent` de 20 × 9 inclinado -20°, sol de raio 4 e planeta de raio 1.6, num gabarito de 22) sobre o céu do app, no gabarito de ícone do macOS: tela de 1024, corpo de 824 com cantos contínuos de 185.4 e nada fora dele (sem sombra, para o macOS 26 não pôr o ícone dentro de outro quadrado). Cada unidade da marca vale 30. O sol é pintado como o `LumeStar` (gradiente `star` e os dois brilhos) e o planeta como uma esfera ciano. O fundo vai de `surfaceRaised` a `bg` com borda de `borderStrong` a `borderSubtle`. A poeira do céu (`starDust`) tem 4× o raio do app. Abaixo de 64 px saem a poeira e a borda, e o anel tem pelo menos 1 px. `Scripts/make-icon.swift` gera `Resources/AppIcon.icns` e o `build-app.sh` só copia o arquivo.

## Acessibilidade

- Contraste mínimo 4.5:1 para texto (3:1 a partir de 24 pt).
- Todo controle é `Button`/`Toggle`/`TextField` real, com `accessibilityLabel` em botões só de ícone.
- Planetas e cartões do Fluxo têm rótulo VoiceOver completo: "Proxima, escuta WhatsApp, em órbita"; com os estados da fase 6, "…, orçamento esgotado, volta à meia-noite" e "…, em órbita, novo". O rótulo falado nunca leva os símbolos da tela (●, ◐, ·).
- No Fluxo, cada cartão e a fonte têm uma ação do VoiceOver por destino compatível ("Ligar a Kepler"): é o caminho sem arrastar.
- Títulos de seção são cabeçalhos para o VoiceOver. Cada linha do log e cada tarefa é lida como uma frase: "Proxima criou uma tarefa às 14:32. “Consegue…?”. Tarefa criada: … Confiança alta." e "Corrigir o frete, tarefa de código, prompt pronto, urgente, Ana, amanhã".
- Barra de menus (fase 7): o ícone diz o estado por extenso ("Órbita, sessão do Claude Code 42 por cento usada, …"), e cada linha de limite é lida como uma frase com o nome, a porcentagem, a severidade e quando reinicia. "Abrir ao iniciar sessão" é uma linha só, com o estado como valor.
- ⌘K busca/comando, ⌥Espaço painel global. No ⌘K o Tab não sai do campo: o painel cobre a tela, e quem sai é o Esc.
- **Teclado no grafo.** O Órbitas e o Fluxo são, cada um, uma parada de foco, mesmo com "Navegação por teclado" desligada nos Ajustes do macOS. Ordem do Tab: barra do Lume → grafo → Órbitas | Fluxo → inspetor (Autonomia, ou Entrega com uma trajetória selecionada). A janela abre com o foco na barra do Lume. Com o foco no grafo aparece o `KeyboardHint`.
  - **Setas** escolhem. No Órbitas, ← → andam na mesma órbita (dando a volta) e ↑ ↓ trocam de órbita: ↑ para a de fora, ↓ para a de dentro, no planeta mais perto. No Fluxo vão para o cartão mais próximo naquela direção, e a área rola até ele se estiver fora da vista. Sem ninguém selecionado, a primeira seta (ou Enter) escolhe o primeiro.
  - **Enter** leva o foco ao inspetor; **Esc** no inspetor devolve ao grafo. **Espaço** pausa ou retoma o selecionado.
  - Só no Fluxo: **L** abre o `FlowLinkMenu` (sem destino possível, o balão "Não dá para ligar" diz por quê); **T** percorre as trajetórias do cartão selecionado, primeiro as que saem; **⌫** remove a trajetória selecionada e **⌘Z** desfaz enquanto o aviso "Trajetória removida" está na tela; **Esc** fecha o menu, o balão ou solta a trajetória.
  - Trocar de modo pelo seletor mantém o foco no seletor.
- No editor de prompt o Tab passa para o campo seguinte (⌥Tab escreve a tabulação). No manifesto em JSON o Tab escreve a tabulação; sai-se com Esc ou ⌘↩ (Aplicar).
- Os demais botões seguem o macOS: entram na ordem do Tab com "Navegação por teclado" ligada nos Ajustes. Sem ela, o ⌘K alcança as telas, os agentes, os pedidos, as tarefas e "Ligar".
