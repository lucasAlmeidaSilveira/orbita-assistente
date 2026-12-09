# Design — Observatório orbital

Identidade: um observatório escuro em que os agentes são planetas e o Lume é a estrela. O tema fica na camada de presença (as esferas como avatares, o brilho do Lume, os rótulos em mono); o trabalho acontece em conversas e cartões legíveis. Todo estado tem texto além da cor.

Referências: `design/empresa.png` e `design/limites.png`, com as versões que abrem no navegador em `design/standalone/`. Este arquivo descreve o app como ele é; onde o desenho diverge, vale este arquivo (ver "Diferenças do desenho"). A tela Órbitas não tem desenho: vale o que está escrito aqui.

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
| `promptBg` / `promptBorder` | `#050B10` / `#1B3442` | Editor de texto longo (contexto, memória, manual) e o fundo do diff de um arquivo |
| `diffAddedBg` / `diffRemovedBg` | `#06171B` / `#1A0D0D` | Revisar PR: o fundo da linha que entra (o texto em `codeTagText`) e da que sai (o texto em `danger`) |
| `starDust` | `#6B7B8E` | Órbitas: a poeira de estrelas do céu |
| `link` | `#5B6B7E` | Órbitas: a linha entre dois planetas que dividem uma conversa (a 70%; a 30% quando não toca o que está escolhido) |
| `corona` | `#FFB547` | Órbitas: os dois discos em volta do Lume (92 pt a 10% e 68 pt a 16%) |
| `nebula` | `rgb(120, 90, 220)` | Órbitas: a nebulosa no canto do céu, a 10% |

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
- Colunas de leitura: conversa 760, quadro de demandas 860, ficha 820. A lista das conversas diretas, na página do agente: 212.
- Botões: 32 (barra), 36 (padrão). Campo 34. Chip 28. Toggle 44×26; o interruptor pequeno, 28×16. Avatar 36 (24 nas listas).
- Painel de comando: 640 de largura, linhas de 40, a 96 do topo da janela.
- Revisar PR: folha de 880 × 720 por cima da janela.
- Painel da barra de menus: 320 de largura, linhas de 28.
- Limites do plano: barra de 16 pt de altura, com segmentos de 8 pt e raio 1.5; os acesos com brilho de 1.5 pt a 55%; marcador de ritmo de 1.5 × 16.
- Ícone da barra de menus com leitura: o disco a 22% do quadro e o anel de uso a 39%, com traço de 2 pt sobre um trilho a 30%.
- Balão de ajuda até 300 de largura; menu suspenso de 200 a 420 de largura e até 400 de altura, linhas de 30.
- Órbitas: o céu é desenhado em 856 × 848 (o que sobra de 1440 × 900 sem o cabeçalho, a barra lateral e o painel de 340) e escala de 0,6 a 1,4 com a área. Três anéis, com semieixos 150 × 70, 270 × 128 e 390 × 186. Esfera de 28 (36 a escolhida), com 44 de área de clique; o Lume, 48. A linha entre dois planetas tem 1 pt e 14 de área de clique. O sinal é um tracejado de 1,6 pt (6 aceso, 14 apagado) sobre um halo de 6 pt a 18%, com uma seta de 7 pt junto de quem responde.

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
| `AsksBand` | A faixa "Esperando você": na página de um agente, uma linha clicável por proposta sem resposta ou demanda em "pede você"; na conversa da demanda, uma por PR aberto |
| `DeployBand` | A faixa do deploy na conversa da demanda: um cartão por PR que teve merge pelo Órbita e ainda faz deploy, com um selo por workflow ou status e "Ver no GitHub ›" |
| `PullRequestReviewPanel`, `PullRequestFileDiff` | O painel Revisar PR (lendo, falhou, pronto, conflito, check falhando, rascunho, fazendo merge, já aceito) e o diff de um arquivo, que abre e fecha |
| `PlanMeter`, `PlanLimitRow`, `PlanUsageReadout`, `PlanUsageDisconnectedRow` | Os limites do plano |
| `HUDLabel`, `Chip`, `ChoiceChip`, `SegmentedControl`, `OrbitaToggle`, `MiniToggle`, `PromptField`, `FieldCard`, `ReplyButton` | Controles |
| `PromptEditor` | Editor de texto longo, um `NSTextView` de verdade |
| `OrbitaMenu`, `OrbitaTipView`, `OrbitaFloating` | Menu suspenso, balão de ajuda e a camada flutuante dos dois |
| `QRCodeView` | O QR do WhatsApp |
| `OrbitSky`, `SkyBackdrop`, `SkySignals`, `SkyCurve`, `OrbitLegend` | O céu das Órbitas: o fundo parado (poeira, anéis, discos do Lume e linhas), os sinais que correm, a curva de uma ligação e a legenda |

Os textos de estado e de cartão saem de `CompanyPresentation`, e os das Órbitas de `OrbitsPresentation`, para a tela, o VoiceOver e os testes dizerem a mesma coisa. A geometria das Órbitas (anéis, vagas, curvas e o lado de cada nome) é o `OrbitLayout`, sem SwiftUI.

## Estados

Sempre símbolo, texto e cor.

| O quê | Estados |
| --- | --- |
| Agente | `○ EM ESPERA` · `● TRABALHANDO` · `◐ N GUARDADAS` (expediente desligado) · `◐ PEDE VOCÊ` (proposta dele esperando, ou demanda dele em "pede você") · `✕ FALHOU` |
| Demanda | `○ NOVA` · `○ NA FILA` · `● EM ANDAMENTO` · `◐ PEDE VOCÊ` · `● CONCLUÍDA` · `✕ DESCARTADA` |
| Proposta | `◐ ESPERA VOCÊ` · `● APROVADA` · `○ RECUSADA` · `○ VOCÊ COMENTOU` · `○ NÃO VALE MAIS` · `✕ NÃO DEU` |
| PR | `◐ PR #12 · ABERTO` (âmbar) · `● PR #12 · ACEITO` (ciano) · `○ PR #12 · FECHADO` (apagado). Com mais de um (um por repositório): `◐ 3 PRS · 2 ABERTOS` enquanto algum está aberto, `● 3 PRS · ACEITOS` com todos aceitos, `○ 3 PRS · FECHADOS` no resto |
| Deploy | Na faixa, um selo por workflow ou status: `◌ CI · NA FILA` e `◐ DEPLOY · RODANDO` (âmbar), `● VERCEL · PASSOU` (ciano), `✕ MIGRATIONS · FALHOU` (vermelho), `○ … · CANCELADO` e `○ … · PULADO` (apagado). O título é `◐ DEPLOY RODANDO` ou, antes de aparecer qualquer coisa, `◌ ESPERANDO O DEPLOY`, com `(2)` quando há mais de um PR |
| Revisar PR | Checks: `● 3 CHECKS PASSARAM` (ciano), `◐ 2 CHECKS RODANDO` (âmbar), `✕ 1 CHECK FALHOU` (vermelho), `○ SEM CHECKS`. Conflito: `● SEM CONFLITOS`, `◐ CONFLITOS EM CÁLCULO`, `✕ CONFLITO COM MAIN`. E `◐ RASCUNHO`, `✕ PROTEÇÃO DA MAIN`; o PR que já não está aberto mostra só `● ACEITO` ou `○ FECHADO SEM MERGE`. No diff, a linha que entra e a que sai levam o `+` e o `−` na frente, além da cor |
| Conversa de equipe | `◐ PAUSADA`, quando a trava segurou |
| Expediente | `EXPEDIENTE LIGADO` · `EXPEDIENTE DESLIGADO · N GUARDADAS` |
| Órbitas | `● N SINAIS` na barra lateral, enquanto alguém responde a um colega · `● AGORA` na ligação com sinal · no painel, `● Ceres → Titã` com "Titã responde em “<conversa>”" |

No céu das Órbitas, o planeta em espera mostra só o nome: é a única exceção ao estado sempre escrito, e o painel ao lado diz o estado por extenso. Fora da espera, o estado vai embaixo do nome (`● TRABALHANDO`, `◐ PEDE VOCÊ`, `◐ N GUARDADAS`, `✕ FALHOU`).

## Telas

A janela tem o cabeçalho, a barra lateral e a tela escolhida.

- **Cabeçalho.** A marca, a cápsula do expediente (a cápsula inteira liga e desliga, com o interruptor pequeno dentro) e o campo "Buscar ou comandar", que abre o ⌘K.
- **Barra lateral.** O Lume; Órbitas, com `● N SINAIS` enquanto alguém responde a um colega; EQUIPE, com cada agente (cargo e estado); Demandas, com quantas estão abertas; Propostas, com o selo âmbar do que espera você; CONVERSAS, só as de equipe, com `◐ PAUSADA` na que a trava segurou e um `+` que abre a Nova conversa; Ajustes.
- **Lume e conversa direta.** As falas numa coluna de leitura, com os cartões de proposta no meio delas, e o campo embaixo. Quando o Lume pede algo a um agente, a conversa com ele ganha o aviso do pedido, mostra "<agente> está escrevendo…" enquanto o agente trabalha e recebe a resposta como fala do agente, com a esfera dele; o pedido aparece na Geral do agente como fala do Lume. "Limpar conversa…" apaga o histórico com o Lume, com confirmação; o Lume tem uma conversa só. Na empresa vazia, o Lume convida a criar o primeiro agente.
- **Imagens e arquivos na conversa.** No campo, o botão do clipe (`paperclip`, no mesmo círculo do microfone, à esquerda dele) abre o painel do macOS para escolher até 4 imagens e até 4 arquivos `.md`; colar uma imagem (ou um arquivo de imagem ou `.md`) e arrastar para o campo também anexam, e a borda do campo fica `accent` enquanto algo é arrastado por cima. As imagens anexadas aparecem em cima do texto, em miniaturas de 56 com o ✕ que tira; os arquivos, ao lado delas, numa etiqueta de 56 de altura e até 240 de largura (ícone `doc.text` em `accent`, o nome cortado no meio e, embaixo, "Markdown · 1.234 caracteres" em mono 11), também com o ✕. O enviar vale com imagem ou arquivo e sem texto. O que não entra (não abre como imagem, não é `.md`, arquivo vazio, não é texto ou passa de 100.000 caracteres, passou de quatro) diz por quê, em `danger`, em cima do campo, com o nome do arquivo. Na fala, as imagens vêm embaixo do texto, cada uma com o tamanho dela até 240 × 180, com a borda `border`; enquanto carrega, uma caixa "imagem…", e a que saiu do disco, "imagem apagada". O clique abre a imagem grande numa folha, que o Esc fecha. Os arquivos vêm embaixo das imagens, na mesma etiqueta do campo (sem o ✕, fundo `promptBg`); o clique abre uma folha com o nome e o tamanho em cima, o texto no editor de prompt só para ler (720 × 520, mono, com seleção e busca) e, embaixo, "Copiar o texto" e "Fechar" (Esc). As sugestões da conversa vazia vão sem o que está anexado no campo. Vale no Lume, na conversa direta e na de equipe; a Nova conversa e o painel de comando não anexam.
- **Órbitas.** O céu e, à direita, um painel de 340. No céu, o Lume no centro (o clique abre a conversa com ele, e "escrevendo…" aparece embaixo do nome enquanto ele responde) e a equipe em três anéis, na ordem de criação: os anéis enchem de dentro para fora (2, 3 e 4 planetas), cada um numa vaga fixa, e ninguém muda de lugar quando chega mais um; acima de nove, os que sobram se repartem na mesma proporção. Uma linha fina liga dois planetas que estão na mesma conversa de equipe, curvada para longe do Lume. Enquanto um agente responde ao chamado (`@`) de um colega, um tracejado ciano corre de quem chamou para ele, por cima da linha, com a seta na chegada; some quando a resposta sai. O nome fica embaixo da esfera, ou em cima quando ali cruza menos linhas. A legenda fica no alto, à esquerda. O clique num planeta ou numa linha escolhe: as ligações dele ficam em ciano e as outras apagam; o clique no céu vazio ou o Esc solta. O painel, sem escolha, traz o resumo ("4 planetas · 4 ligações · 1 sinal agora"), AGORA (cada sinal, e o clique abre a conversa) e LIGAÇÕES (cada par, com quantas conversas e a hora da última); com um planeta, o nome, o cargo, o estado, Conversar e Ficha, com quem ele divide conversa e as conversas de equipe dele; com uma ligação, as conversas dos dois. A tela sai toda do retrato que a janela já tem: abrir, escolher e voltar não pedem nada ao Helper nem ao modelo.
- **Agente.** Duas abas: Conversa e Ficha. Na Conversa, à esquerda, a lista das conversas diretas com o agente, e a conversa escolhida ao lado. Em cima, "+ Nova conversa"; depois a Geral ("Lume, WhatsApp e rotina" embaixo do nome, e o balão explica que é ela que recebe os pedidos do Lume, o WhatsApp e a rotina) e as de assunto, da que andou por último para a mais antiga, com a hora embaixo e o balão com o título inteiro; a de assunto sem título diz "Sem título". A página abre na conversa que andou por último. "Nova conversa" mostra o campo vazio ("Nova conversa com <agente>"): a conversa só nasce com a primeira mensagem, fica escolhida e ganha o título que o agente der na primeira resposta. Na linha escolhida ou sob o mouse aparece o ⋯ (`OrbitaMenu`), e o botão direito traz as mesmas ações: "Renomear…" abre um campo com o título atual (até 60 caracteres; vazio tira o título, e o agente dá outro na próxima resposta); "Excluir conversa…" pede confirmação ("As mensagens e as propostas desta conversa saem. O que você já aprovou continua valendo.") e a página volta para a conversa que andou por último. Na Geral, a ação é "Limpar conversa…", em vermelho também: as mensagens e as propostas sem resposta saem, e os pedidos do Lume, o WhatsApp e a rotina continuam chegando ali. Com o agente respondendo naquela conversa, excluir e limpar avisam para tentar de novo quando a resposta chegar. O cabeçalho diz o estado como a barra lateral (`◐ PEDE VOCÊ` incluído). Quando o agente espera você, embaixo do cabeçalho fica a faixa `◐ ESPERANDO VOCÊ (N)`, nas duas abas e mesmo com ele num turno: uma linha âmbar por proposta dele sem resposta e por demanda dele em "pede você" (a demanda que já tem proposta dele aparece só pela proposta). A linha traz o título (na decisão, a pergunta) e, embaixo, o selo (o tipo da proposta ou a referência da demanda) com o detalhe: na proposta, a demanda, a conversa e a hora; na demanda, por que parou ("PR #12 aberto · espera a sua revisão", "PRs #12 e #13 abertos · esperam a sua revisão", ou a última fala da conversa dela, se não for sua). O clique abre a conversa em que se responde ("Responder" para na fala que explica a proposta, com o cartão logo abaixo; "Abrir conversa" vai ao fim da conversa da demanda; na demanda com um PR aberto só, a ação é "Revisar PR", que abre a conversa dela com o painel Revisar PR por cima). Mostra três linhas; as outras abrem em "Mais N". Sai tudo do retrato: abrir a página não pede nada ao Helper.
- **Ficha.** Nome, cargo, modelo, esforço e cor (o menu Esforço traz Padrão, que é o do Claude Code, e Baixo, Médio, Alto, Muito alto e Máximo, cada um com uma linha do que muda; trocar o modelo mantém o esforço); o contexto e a memória em editores de texto longo; as habilidades em chips, com o que cada uma dá embaixo. Com Código, o cartão Repositórios (nome curto, caminho, Tirar e "Adicionar pasta…"). Com Banco de dados, o cartão "Bancos de dados" (nome curto, o caminho do `.env`, um menu com os hosts do arquivo, Tirar e "Adicionar .env…", que abre o seletor com os arquivos ocultos à vista); o arquivo com um host só já entra escolhido, e o com vários mostra "◐ Escolha o host" até você escolher. Com Rotas de API, o cartão "Rotas de API": um chip por API cadastrada (`painel · painel.loja-exemplo.com.br`; o balão são as notas); o agente chama qualquer rota das marcadas, e a legenda avisa que o que não é GET muda dados na hora e sem Aprovar, e que as APIs ficam de fora do turno com mensagens do WhatsApp; sem API cadastrada, o cartão manda cadastrar em Ajustes. Com Ler WhatsApp, o cartão "Escuta no WhatsApp" (as conversas, Tirar e "Adicionar conversa…", que busca no bridge enquanto você escreve); sem o WhatsApp conectado, ele manda conectar em Ajustes. O cartão Skills traz um chip por skill do skills.sh instalada (até 4 marcadas; o balão de cada chip é a descrição dela), a linha "+ N caracteres no prompt de todo turno" e, sem nenhuma instalada, manda instalar em Ajustes; a skill da ficha que deixou de estar instalada aparece como `◐ “nome” não está mais instalada`, com Tirar. O cartão Rotina tem a chave e três menus (dias, hora e minuto, de 5 em 5); o horário que o Lume pôs e não cabe nos menus aparece como está. Tirar uma habilidade tira do rascunho o que dependia dela. Tudo vale ao Salvar; "Apagar <agente>…" pede confirmação.
- **Conversa de equipe e de demanda.** O cabeçalho traz o tema e os participantes. Na de demanda, a referência, quem abriu e três selos que são menus: prioridade, responsável e estado ("pede você" é do responsável, e só aparece no menu quando é o estado atual); com PR, o selo dos PRs, que é um menu com, por PR (o título, o repositório e a branch no cabeçalho de cada um), "Revisar e fazer merge…" (em âmbar, só no aberto; com vários, "Revisar o PR #12…") e "Abrir no GitHub", e embaixo "Conferir agora". Com algum PR aberto, embaixo do cabeçalho fica a faixa `◐ ESPERANDO VOCÊ` (`AsksBand`), uma linha por PR aberto: o repositório, o selo `PR #12`, "orbita/io/d6 · espera a sua revisão" e "Revisar PR ›", que abre o painel. Depois do merge pelo Órbita, enquanto o deploy roda, fica a faixa do deploy (`DeployBand`), mesmo com a demanda já concluída: um cartão por PR, em `surfaceRaised` com a borda `cardBorder`, com o repositório, o selo `PR #12`, "merge às 14:28 · 1 de 2 terminou" (antes de aparecer algo, "esperando o GitHub mostrar o que roda"), embaixo os selos de cada workflow e status (até 4, depois "+N"), e "Ver no GitHub ›", que abre no navegador o que falhou, senão o que roda, senão o PR. Ela some quando o deploy termina; o fim fica no aviso da conversa (vermelho na falha) e no menu do selo dos PRs, que ganha, por PR com deploy, "Deploy rodando" (âmbar, com o resumo), "Deploy concluído" (com a hora), "Deploy falhou" (vermelho), "Deploy cancelado", "Sem deploy" ou "Deploy sem fim visto", que abre o mesmo link. Sai tudo do retrato. A demanda que nasceu no WhatsApp mostra o pedido (onde, quem, quando e as palavras, com "Ver tudo" no texto longo). Ao escrever `@` no campo aparecem os nomes que casam. Quem "está escrevendo" é quem está num turno por causa daquela conversa. Pausada, a conversa mostra o Continuar. Com o expediente desligado, o campo avisa que a equipe guarda e responde quando ele ligar.
- **Revisar PR.** Folha de 880 × 720 por cima da janela, aberta pela faixa da conversa da demanda, pelo menu do selo dos PRs e pela linha "Revisar PR" da página do agente; não tem item na barra lateral, porque todo PR é de uma demanda e o que espera você já aparece na página do agente e na conversa dela. Abrir lê o PR no GitHub ("◌ Lendo o PR no GitHub…"; a falha diz o motivo, com "Tentar de novo"): ler é o pedido de uma tela que mostra o que está no GitHub, e não chama o modelo. Em cima, `REVISAR PR · D6`, o título ("PR #12 · <título no GitHub>"), "<repositório> · <branch> → <base> · aberto por <agente>", os selos (checks, conflito, rascunho, proteção) e "1 commit · 2 arquivos +22 −7". No meio, "N ARQUIVOS" e um cartão por arquivo: o caminho em mono (o meio cortado, o balão com o caminho inteiro) e os números; o clique abre e fecha o diff, que vem aberto nos arquivos de até 400 linhas. O diff vem em mono de 11, uma linha do diff por linha (a longa quebra): `@@` apagado, a linha que entra em ciano sobre `diffAddedBg`, a que sai em vermelho sobre `diffRemovedBg`, o contexto em terciário; dá para selecionar o texto. Binário, só renomeado ou cortado diz por quê; o PR maior que o Órbita traz termina em "O diff passou do que o Órbita mostra: o resto está no GitHub." com "Abrir no GitHub". Embaixo, o que impede o merge (`✕`, em vermelho: rascunho, conflito com a base, a proteção da base, o PR já aceito ou fechado) ou o aviso que não impede (`◐`, em âmbar: check falhando, rodando, conflito ainda em cálculo) e o que o clique faz ("Vai para a main com squash. Com todos os PRs aceitos, Io é avisado para concluir a d6."); depois, "Pedir mudanças…" e "Abrir no GitHub" à esquerda e, à direita, o jeito do merge (um menu com os que o repositório aceita, começando pelo padrão do GitHub; com um só, o selo sem menu), "Apagar a branch" (o interruptor pequeno, ligado; "O GitHub apaga a branch" quando o repositório já faz isso) e "Fazer merge" (ciano; com check falhando, "Fazer merge assim mesmo", em âmbar), desligado enquanto algo impede. O merge não tem confirmação a mais: o painel é a confirmação, e o Enter não o dispara. "Fazendo merge…" trava os botões; feito, a folha fecha e a conversa da demanda mostra o aviso e o selo `● PR #12 · ACEITO`. Recusado (a branch andou depois da leitura, a proteção, o GitHub fora), o motivo aparece em vermelho com "Ler o PR de novo". "Pedir mudanças…" troca os botões por um campo ("Pedir mudanças a Io"), "Mandar para Io" e "Cancelar", e explica que o pedido vai para a conversa da demanda e que os commits novos sobem para o PR; mandar escreve "@Io, sobre o PR #12: …" na conversa da demanda e fecha a folha. O PR que já não está aberto mostra só "Abrir no GitHub" e "Fechar". Esc e o ✕ fecham.
- **Nova conversa.** Tema, primeira mensagem e um chip `@Nome` por agente. Exige chamar alguém.
- **Demandas.** A lista por prioridade, com os agentes da demanda, estado e a segunda linha ("d4 · aberta 09:12", "· PR #12 aberto", "· PRs #12 e #13 abertos", "· 3 PRs: 2 abertos, 1 aceito", "do WhatsApp (<conversa>)"); na coluna de agentes, as esferas sobrepostas e os nomes de quem trabalha nela: o responsável primeiro, em cor de texto secundária, e depois quem entrou na conversa dela, mais apagado (o leitor de tela diz "responsável Marte; também Saturno e Netuno"), com 190 pt de largura (`OrbitaSpacing.demandAssignee`), cortando no fim; as concluídas e descartadas recolhidas embaixo. O clique abre a conversa da demanda. A Nova demanda pede título, descrição, prioridade e responsável. A demanda muda no cabeçalho da conversa dela, não no quadro.
- **Propostas.** As que esperam em cima e as respondidas embaixo (as últimas 100). Embaixo de cada cartão, a conversa em que ela nasceu, que o clique abre, parando no cartão.
- **Cartão de proposta.** O tipo em mono ("PROPOSTA · ALTERAÇÃO DE CÓDIGO"), quem propôs, o título, o corpo e Aprovar, Recusar e Comentar (que abre um campo no próprio cartão). A de contexto tem "Ver a diferença": o texto novo com o que entra em ciano e o que sai riscado, palavra por palavra. Na decisão, a pergunta é o título. A de código é uma por demanda, com todas as partes: uma grade por repositório (quem faz, repositório com a branch, o que muda, como testa, rede), separadas por um fio; "Ver o plano" (ou "Ver os planos", cada um com o nome do repositório) e a linha "Aprovado, <agente> trabalha na branch, faz commit e abre o PR. O merge é seu." ou, com várias partes, "Aprovado, as N partes valem juntas: A, B e C trabalham cada repositório na sua branch, com commit e um PR por repositório. Os merges são seus." Aprovar e Recusar valem para todas as partes. A de agente diz a rotina em palavras.
- **Ajustes.** Cartões: Claude Code (o estado, a versão, "Entrar no Claude Code", "Verificar de novo" e, com outra credencial, "Usar assim mesmo"), Limites do plano (conectar, a leitura, de quanto em quanto lê, o que o anel segue, a porcentagem na barra, desconectar), WhatsApp (o QR, o número sem mostrar inteiro, Conectar e Desconectar, que pede confirmação porque apaga a sessão e as mensagens lidas; o aviso de conexão não oficial; quem escuta quantas conversas; "Nunca ler", com a busca para acrescentar; o prazo de retenção; a transcrição de áudios), Skills (cada skill do skills.sh instalada numa caixa: o nome em mono; a origem, o tamanho, os arquivos de apoio e o commit; quem usa; a descrição; a auditoria como `● Auditada pelo skills.sh, sem alerta`, `◐ O skills.sh marcou esta skill como arriscada` ou `○ Sem auditoria do skills.sh`; e os botões "Ver o texto", que abre embaixo o texto como entra no prompt, Atualizar e Remover, que pede confirmação e diz de quais fichas ela sai. Embaixo, o campo "Buscar no skills.sh, ou dono/repo@skill" com o botão Buscar, os resultados com Instalar, `◐ Instalando…` enquanto o CLI roda, `✕` com o motivo quando falha, e a nota do que o CLI manda para fora. Sem o Node, o cartão diz por quê e a busca fica desligada), APIs (cada API numa caixa: o nome em mono, o endereço, "chave no Keychain · com notas" e quem chama; os botões Notas (só com notas), que abre o texto, Editar e Remover, que pede confirmação e diz de quais fichas a API sai. "Cadastrar API…" abre o formulário: NOME, ENDEREÇO, CABEÇALHO DA CHAVE (Authorization), ANTES DA CHAVE (Bearer), CHAVE, num campo que não mostra o que foi colado, e NOTAS PARA OS AGENTES, um editor opcional para o que eles precisam saber (o que a API faz, as rotas principais, a documentação). Ao editar, a chave vazia mantém a guardada, e o chip "Tirar a chave guardada" tira. Embaixo fica a nota de onde a chave mora e de que é a chave que limita o que os agentes alcançam), o manual da empresa, o consumo de hoje e Abrir ao iniciar sessão.
- **Painel de comando.** No ⌘K, por cima da janela, e no ⌥Espaço, flutuando sobre qualquer app. Um campo e a lista de comandos, com o tipo de cada um à esquerda. Aprovar e recusar ficam no fim da lista, para o Enter depois do nome de um agente abrir a conversa e não responder a uma proposta. As conversas diretas de assunto com título entram pelo título ("Conversa com <agente>"). O que não casa vira "Pedir ao Lume".
- **Barra de menus.** O ícone é o anel de uso do plano (com a porcentagem, se ligada) e "◐ N" com as propostas que esperam. O painel: o estado, a chave do expediente, a linha das propostas (abre a tela), os limites do plano (ou a linha que leva aos Ajustes para conectar), a linha do painel de comando (avisa se o atalho está em uso), Abrir, Abrir ao iniciar sessão e Encerrar.
- **Notificações.** "<quem> pede você", com Aprovar e Recusar; o clique no corpo abre Propostas. Conversa pausada: o clique abre a conversa. Fim do deploy depois do merge pelo Órbita: "Deploy concluído", "Deploy falhou", "Deploy cancelado" ou "O Órbita parou de acompanhar o deploy", com "PR #12 (loja) · d6 <título>: Deploy (Actions) falhou; Vercel passou." no corpo; o clique abre a conversa da demanda. Quando nada roda depois do merge, não há notificação: o aviso na conversa basta.

### Diferenças do desenho (`design/empresa.png`)

- A origem de uma demanda é quem criou, e o cabeçalho diz "aberta por você" em vez de "aberta por Ceres · origem: você, no Lume".
- A segunda linha da demanda no quadro é "d4 · aberta 09:12".
- O selo "IO · EM ANDAMENTO" virou dois menus (responsável e estado).
- O título do cartão de código é o da demanda, e o cartão ganhou o "Ver o plano", a linha "Quem faz" e uma grade por repositório.
- A coluna de responsável do quadro mostra todos os agentes da demanda.
- O Lume é uma tela, não um painel por cima; a ficha é uma aba ao lado da conversa do agente; as conversas diretas ficam na página do agente, não na barra lateral.
- O campo da conversa ganhou o botão do clipe, que o desenho não tem, e a fala pode trazer imagens e arquivos `.md` embaixo do texto.

## Movimento

Poucas coisas se mexem: o interruptor (0.15 s), o brilho de "está escrevendo" (shimmer, 1.4 s), o sinal das Órbitas (o tracejado anda 40 pt a cada 1.6 s, numa camada do Core Animation), o balão de ajuda (abre depois de 0.6 s parado; na hora, se outro fechou há menos de 0.5 s) e o esmaecer de balões e menus (0.12 s). Com Reduce Motion, ou com `--still`, nada disso roda: só as mudanças de estado. O sinal parado continua lá, tracejado e com a seta, e o painel diz o sentido em texto. Animação em ciclo não usa `repeatForever` nem `TimelineView(.animation)`, que redesenham a cada quadro e gastam CPU com o app parado.

## Ícone do app

A marca do cabeçalho (`OrbitaGlyph`: anel `accent` de 20 × 9 inclinado -20°, sol de raio 4 e planeta de raio 1.6, num gabarito de 22) sobre um céu escuro, no gabarito de ícone do macOS: tela de 1024, corpo de 824 com cantos contínuos de 185.4 e nada fora dele (sem sombra, para o macOS 26 não pôr o ícone dentro de outro quadrado). Cada unidade da marca vale 30. O sol é pintado como o `LumeStar` (gradiente `star` e os dois brilhos) e o planeta como uma esfera ciano. O fundo vai de `surfaceRaised` a `bg` com borda de `borderStrong` a `borderSubtle`. A poeira do céu (pontos `#6B7B8E`) só existe no ícone, com as posições e as cores copiadas no script. Abaixo de 64 px saem a poeira e a borda, e o anel tem pelo menos 1 px. `Scripts/make-icon.swift` gera `Resources/AppIcon.icns` e o `build-app.sh` só copia o arquivo.

## Acessibilidade

- Contraste mínimo 4.5:1 para texto (3:1 a partir de 24 pt).
- Todo controle é `Button`, `Toggle` ou `TextField` real, com `accessibilityLabel` em botões só de ícone ("Anexar imagem ou arquivo .md", "Tirar a imagem", "Tirar o arquivo"; a imagem de uma fala é lida como "Imagem. Abrir", e o arquivo, como "Arquivo plano.md. Abrir").
- O rótulo falado nunca leva os símbolos da tela (●, ◐, ·): o estado de um agente é lido como "trabalhando", e uma fala como "Io, 09:12: …".
- Títulos de seção são cabeçalhos para o VoiceOver. Cada linha de demanda e cada cartão de proposta é lido como uma frase.
- Barra de menus: o ícone diz o estado por extenso ("Órbita, sessão do Claude Code 42 por cento usada, …"), e cada linha de limite é lida como uma frase com o nome, a porcentagem, a severidade e quando reinicia. "Abrir ao iniciar sessão" é uma linha só, com o estado como valor.
- `OrbitaMenu`: com o menu aberto, ↑ ↓ andam pelas opções (pulando títulos e opções desligadas, e dando a volta), Enter ou Espaço escolhem, Esc ou Tab fecham; um clique fora só fecha. O foco não sai do gatilho. O VoiceOver ouve "Menu, 3 opções" ao abrir e cada opção ao andar.
- Órbitas: cada planeta é um botão lido como uma frase ("Titã, Engenharia de prompt, trabalhando, respondendo a Ceres, na mesma conversa que Ceres e Io"). As linhas do céu não entram no VoiceOver nem no Tab: as mesmas ligações e os mesmos sinais estão no painel, como botões.
- ⌘K busca e comanda; ⌥Espaço abre o painel de qualquer app. No ⌘K o Tab não sai do campo: o painel cobre a tela, e quem sai é o Esc. ↑ ↓ andam pelos comandos e Enter roda.
- Nos editores de texto longo o Tab passa para o campo seguinte (⌥Tab escreve a tabulação).
- Os demais botões seguem o macOS: entram na ordem do Tab com "Navegação por teclado" ligada nos Ajustes do Sistema. Sem ela, o ⌘K alcança as telas, os agentes, as conversas e as propostas.
