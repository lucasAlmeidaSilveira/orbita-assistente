# Fase 7 — plano de implementação

## Situação (04/12/2026)

Fase 7 feita: as 11 etapas, cada uma com commit. O desenho foi aprovado em 04/12/2026, e o `Scripts/check-schemas.sh` rodou a vez autorizada na etapa 10: os quatro schemas e a busca na web passaram. Fica para o fim de todas as fases só o roteiro do teste manual, no fim deste arquivo.

| Etapa | Estado |
| --- | --- |
| 1. Desenho para aprovação | Feita (`docs/design/limites.png` e `fontes.png`) e aprovada em 04/12/2026 |
| 2. Domínio | Feita |
| 3. Conector | Feita |
| 4. Leitura no Helper e contrato | Feita. A primeira leitura de verdade, no Helper empacotado, saiu depois da etapa 8 (04/12/2026): a migração ligou a fonte sozinha e a leitura veio sem pedido do Keychain para o login do Claude Code |
| 5. Métricas no barramento | Feita |
| 6. Barra de menus | Feita. Diferenças do desenho: o erro com números mostra a mensagem de cada erro (a de rede é "Verifique sua internet. O Órbita continua tentando em segundo plano."); lendo, o botão de atualizar fica apagado; a linha "desconectado" leva a Fontes, que abre na etapa 7 |
| 7. Fontes, Órbitas e Fluxo | Feita. Diferenças do desenho: sem o aviso do app antigo (etapas 8 e 9); o erro e as horas vêm da demonstração. A coluna de 760 pt é a dos cartões, com 32 pt de respiro em volta, como em `fontes.html` (em Modelos o respiro fica dentro dos 760). No ⌘K sem texto, "Fontes" entra entre as telas e o pedido de aprovação sai das 8 primeiras linhas: a busca ainda o acha. Sem desenho próprio, o nó do Fluxo fica na faixa do agente que recebe a fonte, ou na primeira faixa com agente, embaixo do WhatsApp |
| 8. Migração e abrir ao iniciar sessão | Feita. A oferta de ligar no aviso do app antigo vai com o aviso, na etapa 9. Fora do desenho: com o macOS pedindo aprovação, o interruptor vira "Aprovar nos Ajustes". Saber que a abertura veio do login: pelo evento de abertura com `keyAELaunchedAsLogInItem` (escolha de 04/12); sem o sinal, a janela abre como antes. Aberto pelo login, o app sai do Dock na hora (o SwiftUI nem cria a janela se ela estava fechada quando o app saiu), a janela que aparecer sozinha fecha e a que você pedir fica. Conferido no app empacotado com o evento simulado; o login de verdade fica para o teste manual. O item de início sobreviveu a remontar o app: o mesmo registro no macOS, e o `SMAppService` diz ligado |
| 9. Aposentar o app antigo | Feita. Achado pelo bundle id: `/Applications/Orbita.app` com o id antigo (lido do Info.plist) e, para encerrar, as cópias abertas com esse id, pelo pedido normal de encerrar (como o ⌘Q dele), nunca à força. "Agora não" e "o aviso já apareceu" ficam nas preferências do app; a demonstração (`--antigo=aviso`, `dispensado`, `falha` ou `lixo`) e as capturas não guardam nada. A janela abre em Fontes numa abertura normal enquanto o aviso não apareceu (não pelo login, não numa captura). Diferenças do desenho: depois de "Agora não" fica uma linha no fim de Fontes com o mesmo botão, como diz a nota do desenho (o plano dizia "no cartão"); a oferta de abrir ao iniciar sessão usa o texto do desenho e é o mesmo item do painel da barra, e continua no aviso depois de uma falha (o exemplo da falha não a mostra). Sem imagem no desenho: a linha do fim, o recado do Lixo, o "Encerrando o Orbita antigo…" e o motivo de o macOS recusar o Lixo. Conferido: capturas de cada estado na demonstração; o caminho botão, alerta, confirmação e recado do Lixo na demonstração, pela Acessibilidade; e a detecção de verdade numa captura, sem gravar nem tocar no app antigo. Aposentar o app de verdade é o seu clique, no teste manual. Achado no caminho e corrigido à parte: aberto pelo Finder ou pelo `open` depois de sair com a janela fechada, o app ficava no Dock sem janela (o SwiftUI restaura as janelas como estavam); agora a janela abre, pelo item dela no menu Janela quando nenhuma view entregou a ação de abrir |
| 10. O Lume e a fonte | Feita. A regra 7 do prompt do Lume (e a cópia em `AGENTS.md`): `sources ["claude-code"]`, gatilho `{"event": "metric"}`, as métricas `plan.*` em % e, para 70 %, trocar a ligação no Fluxo. `claude-code` no enum do schema. O validador aceita a fonte e exige dela o gatilho de métrica ("A fonte Claude Code exige o gatilho “Nova métrica”."). O lançamento, no Helper e na demonstração, liga cada fonte pela regra do Fluxo (`TrajectoryRules.sourceTrajectories`), e a do Claude Code nasce com "Só quando passar de 90%". A guarda do tamanho do SYSTEM do Lume nos testes subiu de 6.500 para 7.000 caracteres: a regra tem 427 |
| 11. Fechar | Feita. Documentos: `CONTRACTS.md` (o widget continua sem uso, o que fica em `settings`, a espera entre falhas e os prazos da leitura), a seção dos limites em `ARCHITECTURE.md`, `DESIGN.md`, a armadilha do app antigo em `CLAUDE.md` e `fase-7.md`; `AGENTS.md`, `docs/design/README.md` e `README.md` já tinham a fase 7. A medida (abaixo) fica dentro da meta da decisão 6. A revisão do `spec-reviewer` não achou nada que segurasse a fase, e corrigi o que ela apontou: o "Atualizar" esperava 10 s no app, mas o Helper lê dentro do pedido (agora 60 s; o `security` ganhou prazo de 30 s, e a rede, 20 s do começo ao fim); o pedido com o token não segue redirecionamento; o teste do Keychain olha o código todo; o do barramento conta as amostras de cada leitura, inclusive as que não chegam a ninguém; o limite de 0 a 100 vale também ao decodificar; o "%" usa o token `Space.s1`; faltavam prévias (sem limites, pedido recusado, ligações, WhatsApp conectando e esperando o QR, item de início indisponível, linha encerrando e o ícone da barra). 867 testes passam |

### Medida da etapa 11 (04/12/2026)

Medi o app empacotado (versão release) aberto como no login, só na barra de menus, sem nunca abrir a janela. A fonte Claude Code estava conectada, com leitura a cada 120 s, e o Helper era o de verdade. A memória é do `footprint`; a CPU, de 24 amostras de 5 s do `top` pelo PID (cerca de 2 min):

| Processo | Memória | CPU | Meta (decisão 6) |
| --- | --- | --- | --- |
| Órbita | 30 MB | 0,0 % em todas | até 60 MB |
| OrbitaHelper | 7,1 MB | 0,0 % em todas | até 15 MB |
| node do `whatsapp-bridge` | 65 MB | 0,0 % em todas | fora das metas (fase 2) |

Não abri a janela para medir: abrir ativa o app e tira o foco de quem estiver usando o Mac. A medida depois de abrir e fechar a janela fica no item 10 do roteiro manual.

## Decisões (04/12/2026)

| Decisão | Resposta |
| --- | --- |
| 1. Identidade do app | Fica `dev.orbita.assistente`. Helper, Keychain e permissões não mudam; as preferências do antigo entram pela migração (item 8 da spec) |
| 2. Repositório público | Fica como está, à parte. Este app copia o código uma vez e segue sozinho; nada muda em `../orbita` |
| 3. Como trazer o código | Copiar e adaptar. O commit de origem (`88f558e`) vai na mensagem e o aviso MIT em `LICENSES/orbita-MIT.txt` |
| 4. Visual do painel | Eu desenho com os tokens (HTML e PNG em `docs/design/`) e você aprova antes da interface. Vale também para Fontes, que ainda não existe |
| 5. Idioma | Só pt-BR |
| 6. Peso com a janela fechada | App até 60 MB, Helper até 15 MB e 0,0 % de CPU em repouso. Se passar, a fase não fecha sem a sua aprovação |
| Custo das métricas (a spec era ambígua) | A fonte publica a cada leitura, mas um agente só recebe a leitura que acabou de cruzar 70 % ou 90 %, por duas condições prontas conferidas em código. Ligação da fonte sem uma delas é recusada. Fora do cruzamento, nada de modelo nem de linha no log |

## O que o código de hoje faz e o que isso muda no plano

**No app antigo (`../orbita`, commit `88f558e`)**
- Cerca de 540 linhas de domínio, credencial e cliente (`OrbitaCore`), 1.450 de interface (`OrbitaUI`) e 24 testes em 4 arquivos, com fixtures tiradas de uma resposta real de dezembro de 2026.
- O login é lido com `/usr/bin/security find-generic-password` (item `Claude Code-credentials`), com `~/.claude/.credentials.json` de reserva. Do JSON saem só três campos: o token, a validade e o plano. Token vencido não sai do Mac.
- O endpoint (`GET https://api.anthropic.com/api/oauth/usage`, cabeçalho `anthropic-beta: oauth-2025-04-20`) não é documentado. O decodificador aceita duas formas (a lista `limits` e as chaves `five_hour`/`seven_day`), pula o item que não entende e mostra o tipo desconhecido com o nome cru.
- Preferências gravadas nesta máquina: `isConnected = 1`, `refreshIntervalSeconds = 120`, `menuBarMetric = session`. `showsPercentInMenuBar` nunca foi gravada, então vale o padrão (mostrar).
- `sfltool dumpbtm`, sem root, lista o app antigo como item de início ligado. O formato não é documentado: o plano não depende dele (decisão 8).
- `/Applications/Orbita.app` é do seu usuário: vai para o Lixo sem senha de administrador.
- O app antigo usa 35 MB de memória agora (`footprint`), e não os 14 MB do README.

**Neste app**
- `Usage`, `UsageReport`, `UsageTotals`, `UsagePresentation`, `UsageBar` e o `UsageStore` do banco já são do consumo de tokens. Por isso todos os tipos novos levam `Plan`, como a spec já pedia para três deles.
- `HTTPTransport` mora em `OrbitaProviders`, de que `OrbitaConnectors` não pode depender. O cliente de uso recebe a função que envia o pedido (uma `URLSession` efêmera no Helper, uma resposta pronta nos testes): sem protocolo novo.
- O `Scheduler` só agenda agentes (o tique de `schedule` e `continuous`). Ganha um trabalho repetido com espera variável, para a leitura.
- `SourceID` conhece `whatsapp` e `system`. Só o WhatsApp produz algo (`TrajectoryRules.produces`), só ele ganha trajetória ao lançar (`RuntimeService+Launch`), e é a única fonte que o Lume conhece (enum `sources` do schema e regra 6 do prompt).
- No Órbitas, toda fonte que não é `system` cai no canto do WhatsApp: as duas ficariam uma sobre a outra. O canto de baixo (`sourceAnchor(.system)`) está livre desde que a fonte `system` saiu, na fase 5; no `Orbital.dc.html` ele é o da "FONTE · SISTEMA".
- No Fluxo, o WhatsApp aparece sempre e outra fonte só se uma trajetória sair dela. Como a ligação nasce arrastando da fonte, a do Claude Code nunca apareceria.
- A tela Fontes não existe: o item está desligado na navegação (`Route.isAvailable`). A conexão do WhatsApp fica na configuração do agente, na seção "Conexão".
- O item da barra é a estrela do Lume com o número de pedidos, e `MenuBarModel.Section` já é uma lista, pronta para a seção nova. O app não abre ao iniciar sessão (só o Helper sobe no login): depois de reiniciar o Mac, o anel só apareceria quando você abrisse o app.
- `CONTRACTS.md` seção 6 diz que a fase 7 é a primeira a preencher um widget com dados. Com o desenho próprio da decisão 4, os limites não viram `WidgetSpec` (decisão 12).
- Um agente `event(metric)` já passa no teste no histórico sem itens: não há leituras guardadas para reproduzir.
- Medidas para comparar: o app com a janela fechada usou 52 MB na fase 6 (demonstração, sem o Helper); o Helper de verdade usa 8 MB agora.

## Decisões onde a spec é omissa (sigo assim se você não disser o contrário)

1. **Tipos e lugares.**
   - `OrbitaCore`: `PlanLimit` (tipos sessão, semanal, semanal por modelo e outro; severidade em 70 % e 90 %), `PlanUsage` (limites, plano e hora da leitura), `PlanUsageError`, `PlanUsagePreferences`, `PlanUsageState` e `SourceID.claudeCode` (`"claude-code"`, exibido "Claude Code").
   - `OrbitaConnectors`: `ClaudeCodeCredentials` (o leitor do login), `PlanUsageClient` (o GET) e o decodificador da resposta. Nenhum deles grava nada, em lugar nenhum.
   - `OrbitaRuntime`: a leitura periódica, o estado, as preferências em `settings` e a publicação das métricas.
   - `OrbitaDesign`: o ícone com o anel, a linha de limite (barra segmentada com o marcador de ritmo) e os textos.
   - Ficam de fora: o `orbita-dev` (ícone, capturas, leitura de teste), o ícone do app antigo, o `Theme` e o `L10n`. As capturas são as do próprio app (`--screen=barra`).
2. **Leitura no Helper.**
   - Só com a fonte conectada. Conectar lê na hora e agenda; desconectar cancela, esquece a última leitura e não agenda mais nada (critério de aceite).
   - Intervalo de 1, 2, 5 ou 15 minutos (padrão 2). Falhando, a espera dobra até 15 minutos (ou até o intervalo, se ele for maior) e nunca fica abaixo do `Retry-After` de uma resposta 429, como no app antigo.
   - Sob demanda: abrir o painel ou Fontes pede uma leitura se a última tem mais de 30 s. A leitura agendada seguinte conta a partir dela.
   - O token fica em memória só durante a chamada. O `User-Agent` continua `Orbita/<versão> (macOS)`: sem acento, porque cabeçalho HTTP é ASCII, e sem nada que identifique você.
   - O estado guarda a última leitura boa e o erro atual em separado. Com erro, o painel mostra os números da última leitura e o motivo, como no app antigo.
3. **Métricas e limiares** (a decisão sobre custo).
   - Cada leitura publica um `MetricSample` por limite, com emissor `source:claude-code`, unidade `%` e valor de 0 a 100: `plan.session`, `plan.weekly`, `plan.weekly.<modelo>` (em minúsculas e sem acento, como `plan.weekly.fable`) e `plan.<tipo>` para um tipo desconhecido.
   - Duas condições prontas novas para `metric`: "Só quando passar de 70%" e "Só quando passar de 90%". Valem só na leitura que cruza o limiar subindo: a anterior do mesmo limite estava abaixo, e esta está no limiar ou acima. Uma janela que zera arma de novo.
   - A conferência é na entrega (`EventBus.publish(_, only:)`, o mesmo caminho por que as mensagens do WhatsApp já chegam filtradas). A leitura que não cruza não entra na caixa de nenhum agente, não grava decisão e não chama o modelo. A que cruza segue como hoje, com a condição tirada do prompt.
   - A última leitura de cada limite fica em `settings`, gravada só quando muda: reiniciar o Helper não perde nem repete um cruzamento. A primeira leitura depois de conectar só serve de base.
   - Trajetória que sai da fonte Claude Code sem uma dessas condições é recusada: "A fonte Claude Code publica a cada leitura: escolha Só quando passar de 70% ou de 90%." O Fluxo e o ⌘K criam a ligação já com a de 90 %, e o inspetor da trajetória só oferece as duas.
4. **Barra de menus.** O detalhe sai do desenho da etapa 1.
   - Ícone: a estrela do Lume com o anel de uso no lugar da coroa, enchendo no sentido horário a partir do topo, como o anel do app antigo. Sem leitura, desconectado ou com o Helper fora, fica a estrela de hoje. Ao lado, a porcentagem (se ligada) e o número de pedidos.
   - Seção "Claude Code" no painel, logo depois do Lume. Ela mostra o plano, uma linha por limite (nome, detalhe, porcentagem, barra segmentada com o marcador de ritmo, tempo até zerar e a hora) e "Atualizado há 2 min". Estados: carregando, erro com números, erro sem números e desconectado (uma linha que leva a Fontes).
   - A severidade tem sempre símbolo e texto, nunca só cor.
   - Nada anima em ciclo. A contagem regressiva se refaz a cada 30 s, e só com o painel aberto. O ícone se refaz a cada leitura e uma vez na hora em que um limite zera, sem relógio rodando no meio.
5. **Fontes.**
   - A tela passa a valer na navegação: uma coluna de 760 pt, como Modelos e "Aguardando você", com um cartão por fonte.
   - Cartão do Claude Code:
     - conectar e desconectar;
     - o estado e a hora da última leitura;
     - os limites, nas mesmas linhas do painel, e "Atualizar agora";
     - as preferências: intervalo, o limite que o anel segue e mostrar a porcentagem;
     - a frase de privacidade do app antigo: "Só leitura. O token vai só para api.anthropic.com."
   - Cartão do WhatsApp: só o estado, com um botão que abre a seção "Conexão" na configuração do agente que escuta a fonte. A conexão continua onde está.
   - O aviso do app antigo (decisão 9) fica no alto da tela enquanto ele existir.
6. **Órbitas e Fluxo.**
   - Órbitas: a estrela "FONTE · CLAUDE CODE" fica no canto de baixo, à esquerda, quando uma trajetória sai dela.
   - Fluxo: o nó aparece com a fonte conectada ou com uma trajetória saindo dela. As setas do teclado continuam sem chegar às fontes, como herdado da fase 6; o caminho sem mouse é o ⌘K.
7. **Preferências e migração.**
   - As chaves em `settings`: `planUsage.connected`, `planUsage.preferences` (JSON), `planUsage.lastSamples` e `planUsage.migrated`.
   - Quem migra é o Helper, na primeira subida desta versão. Ele lê o domínio `io.github.lucasalmeidasilveira.orbita` uma vez, troca pelo padrão o valor que não reconhece, grava e marca como feito.
   - Sem o domínio, só marca e fica nos padrões: desconectado, 2 minutos, sessão e com porcentagem.
   - Conectado lá, conectado aqui: a leitura começa sem clique.
8. **Abrir ao iniciar sessão.**
   - O app passa a poder abrir no login (`SMAppService.mainApp`), por um interruptor no rodapé do painel da barra. O lugar exato sai do desenho.
   - Achado o app antigo, o aviso da decisão 9 oferece ligar ("O Orbita antigo abria ao iniciar sessão"). Não leio o banco de itens de início do macOS.
   - Aberto pelo login, o app sobe só na barra de menus, sem janela. Confiro na etapa 8 como saber que a abertura veio do login; se não houver um jeito confiável, paro e pergunto.
9. **Aposentar o app antigo.**
   - Ele é achado pelo bundle id, nunca pelo nome: `NSWorkspace` diz se está instalado e `NSRunningApplication`, se está aberto.
   - Na primeira abertura desta versão com ele presente, a janela abre em Fontes com o aviso no alto: "O Orbita antigo continua instalado e com o próprio item na barra de menus." Os botões são "Encerrar e mover para o Lixo…" e "Agora não". Depois disso o aviso fica só no cartão, sem abrir a janela.
   - A confirmação diz o que vai acontecer. O app pede ao antigo que encerre (como o ⌘Q dele), espera até 5 s e só então move `/Applications/Orbita.app` para o Lixo, de onde dá para tirar. Se ele não encerrar, nada vai para o Lixo e o motivo aparece.
   - Esse caminho fica atrás de um protocolo: testes e demonstração usam um app antigo de mentira. Durante o desenvolvimento nada toca no app de verdade; a primeira vez é o seu clique, no teste manual.
10. **O Lume conhece a fonte** (etapa 10; dá para deixar de fora).
    - O que muda: uma regra no prompt (métricas `plan.*` em %, gatilho `{"event":"metric"}`), `claude-code` no enum `sources` do schema e o lançamento criando a trajetória com a condição de 90 %.
    - Sem isso, um agente dos limites só nasce editando um manifesto à mão.
    - O schema muda, então rodo o `Scripts/check-schemas.sh` uma vez, depois de você autorizar o gasto.
11. **Textos** em pt-BR, a partir do `Localizable.strings` do app antigo, revistos no tom deste ("Órbita" no lugar de "Orbita").
12. **Widget.** Os limites não viram `WidgetSpec`: valem os componentes desenhados para a decisão 4. `AgentManifest.widget` continua sem uso, e a linha da seção 6 de `CONTRACTS.md` muda.
13. **Licença.** O texto MIT de lá vai para `LICENSES/orbita-MIT.txt`, e o README ganha uma linha. Os arquivos copiados não ganham cabeçalho.

## Mudanças de contrato (`CONTRACTS.md`, no mesmo commit do código)

| Onde | Mudança |
| --- | --- |
| Seção 1 | `SourceID.claudeCode` (`"claude-code"`) |
| Seção 3 | A fonte Claude Code produz `metric`, com os nomes das métricas. Condições prontas de 70 % e 90 %: valem no cruzamento, são conferidas na entrega e, quando não valem, não gravam decisão. Trajetória da fonte exige uma delas. `claude-code` entra na lista de fontes fixas |
| Seção 6 | `AgentManifest.widget` continua sem uso |
| Seção 7, pedidos | `planUsageStatus`, `planUsageConnect`, `planUsageDisconnect`, `planUsageRefresh(maxAge:)` e `setPlanUsagePreferences(PlanUsagePreferences)`, todos respondidos com `.planUsage(PlanUsageState)` |
| Seção 7, avisos | `planUsage(PlanUsageState)` a cada leitura e a cada mudança |
| Seção 7, tipos | `PlanLimit`, `PlanUsage`, `PlanUsageError`, `PlanUsagePreferences` e `PlanUsageState`. Nenhum leva o token |
| Formas JSON | `"source:claude-code"`; `PlanUsagePreferences` como gravado em `settings` |

`ARCHITECTURE.md`: o conector, a leitura no Helper, a barra de menus, Fontes e abrir ao iniciar sessão. `DESIGN.md`: o ícone com o anel, a seção do painel, a linha de limite e Fontes. `AGENTS.md`: a regra do Lume, se a etapa 10 entrar.

## Etapas

### 1. Desenho para aprovação
- HTML com os tokens do `DESIGN.md` e PNG em `docs/design/` (`limites.png` e `fontes.png`, com a versão `standalone` de cada), capturados no Chrome for Testing sem janela:
  - o ícone da barra: sem leitura, normal, 70 % e 90 %, com e sem a porcentagem, com pedidos;
  - a seção do painel: normal, 70 %, 90 %, erro com números, erro sem números, carregando e desconectado;
  - Fontes: Claude Code conectado, com erro e desconectado; o cartão do WhatsApp; o aviso do app antigo e a confirmação;
  - o interruptor de abrir ao iniciar sessão.
- Você aprova ou pede mudanças. As etapas 2 a 5 seguem enquanto isso.

### 2. Domínio
- Os tipos da decisão 1 em `OrbitaCore`, `Codable` e `Sendable`, com a matemática do app antigo: porcentagem presa entre 0 e 100, severidade em 70 e 90, fração do tempo já passado, limite vencido mostrado vazio e o limite mais alto.
- Testes:
  - os de `UsageLimitTests`, portados;
  - ida e volta em JSON de cada tipo;
  - critério de aceite: limite cujo horário de zerar já passou aparece vazio até a próxima leitura.

### 3. Conector
- Copiar e adaptar `ClaudeCodeCredentialProvider`, `ClaudeCredential`, `AnthropicUsageClient`, `UsageResponse`, `ISO8601Timestamp` e `LossyArray`, e acrescentar a licença.
- Testes portados:
  - cliente: o pedido é só de leitura e leva os cabeçalhos certos; token vencido e login ausente não geram pedido; 401, 403, 429 e 5xx; rede fora; corpo que não é JSON;
  - credencial: só os três campos são lidos; JSON sem login; lixo; o token nunca aparece na descrição;
  - decodificação: forma atual e antiga, item estragado, tipo desconhecido, limite repetido, conta vazia e formatos de data.
- Testes novos:
  - critério de aceite: um teste lê o código do conector e falha se aparecer escrita no Keychain (`add-generic-password`, `delete-generic-password`, `SecItemAdd`, `SecItemUpdate`, `SecItemDelete`), renovação do token (`/oauth/token`, `refreshToken` fora da leitura) ou escrita em disco;
  - critério de aceite: token ausente, vencido, sem permissão, rede fora e resposta desconhecida viram, cada um, um estado com texto, com fixtures e sem rede.
- A mensagem do commit diz de onde veio o código (`../orbita`, `88f558e`).

### 4. Leitura no Helper e contrato
- `RuntimeService+ClaudeCode`, o trabalho repetido no `Scheduler`, os pedidos e o aviso `planUsage`, as preferências em `settings` e o Helper montando a fonte.
- `DemoRuntimeClient` com os estados do plano (normal, 70 %, 90 %, erro, desconectado), para as prévias e as capturas.
- Testes com relógio controlado:
  - critério de aceite: desconectado, nada é agendado nem lido;
  - lê no intervalo escolhido, e mudar o intervalo reagenda;
  - falhando, a espera cresce até 15 minutos e respeita o `Retry-After`;
  - `planUsageRefresh(maxAge: 30)` só lê quando a última leitura passou de 30 s;
  - a conexão e as preferências sobrevivem a reiniciar o runtime;
  - o estado em JSON nunca contém o token (a credencial de teste leva um token marcado).
- Com o app empacotado: a primeira leitura de verdade sai do Helper sem o macOS pedir acesso ao Keychain. Se pedir, paro e conto.

### 5. Métricas no barramento
- A publicação a cada leitura, os nomes, as duas condições prontas com cruzamento, a última leitura em `settings`, a entrega filtrada e as regras de ligação da fonte (decisão 3).
- Testes:
  - critério de aceite: cada leitura publica um `MetricSample` por limite no barramento, e uma trajetória da fonte com "Só quando passar de 90%" entrega a leitura que cruza;
  - abaixo do limiar, e acima depois de cruzar, nada chega ao agente nem ao log;
  - a janela que zera arma de novo, e reiniciar o runtime não repete nem perde um cruzamento;
  - trajetória da fonte sem condição pronta é recusada com o motivo; com ela, é aceita;
  - o agente recebe a leitura sem a condição no prompt.

### 6. Barra de menus (com o desenho aprovado)
- O ícone, a seção do painel, a linha de limite e a barra segmentada em `OrbitaDesign`, com os tokens. Abrir o painel pede a leitura sob demanda.
- Testes:
  - os textos de cada linha (tempo até zerar, hora, "Atualizado há"), a severidade com símbolo e o rótulo falado;
  - o que o anel segue: sessão, semanal ou o mais alto, e o mais alto quando falta o escolhido;
  - critério de aceite: limite vencido aparece vazio no painel e no ícone até a próxima leitura;
  - nenhuma animação em ciclo nos arquivos novos (o teste que lê o código passa a olhar para eles).
- Capturas do painel nos estados normal, elevado, crítico, erro e desconectado, comparadas com o desenho.

### 7. Fontes, Órbitas e Fluxo (com o desenho aprovado)
- Fontes na navegação, com os dois cartões; a estrela no Órbitas; o nó no Fluxo; "Ligar Claude Code a …" no ⌘K.
- Testes:
  - o modelo de Fontes manda os pedidos certos;
  - a estrela do Claude Code não cai no lugar da do WhatsApp;
  - o nó do Fluxo aparece com a fonte conectada;
  - o ⌘K oferece a ligação já com a condição de 90 %.
- Capturas de Fontes e do Órbitas com a fonte, comparadas com o desenho.

### 8. Migração e abrir ao iniciar sessão
- A migração no Helper (decisão 7), o interruptor e a oferta no app (decisão 8).
- Testes:
  - critério de aceite: as preferências do app antigo aparecem iguais no novo, e a migração roda uma vez só;
  - valor desconhecido vira o padrão, e sem o domínio ficam os padrões;
  - conectado no antigo, a leitura começa no novo;
  - o interruptor, com um `SMAppService` de mentira.
- Com o app empacotado, duas conferências:
  - o item de início sobrevive a remontar o app? Se não, desfaço e refaço o registro quando o pacote muda, como já é feito com o Helper;
  - aberto pelo login, o app fica só na barra.

### 9. Aposentar o app antigo
- Detecção, aviso uma vez, confirmação, encerrar e mover para o Lixo (decisão 9).
- Testes com o app antigo de mentira:
  - o aviso só aparece com o app antigo presente, e uma vez;
  - confirmar encerra o app e só depois manda para o Lixo;
  - se ele não encerra, nada vai para o Lixo e o motivo aparece;
  - o código nunca encerra processo pelo nome (um teste lê o código).
- O critério de aceite com o app de verdade (sobra um item na barra) fica para o teste manual.

### 10. O Lume e a fonte
- A regra no prompt, o enum do schema e a trajetória criada no lançamento (decisão 10).
- Testes: lançar um agente com a fonte cria a trajetória com a condição de 90 %, e o schema aceita `claude-code`.
- `Scripts/check-schemas.sh` uma vez (autorizado em 04/12/2026): ele gasta da chave.

### 11. Fechar
- `CONTRACTS.md`, `ARCHITECTURE.md`, `DESIGN.md`, `AGENTS.md`, `docs/design/README.md`, `README.md`, `CLAUDE.md` (a armadilha do app antigo muda depois de ele ir para o Lixo), `fase-7.md` e a situação neste arquivo.
- `CLAUDE.md`, `ARCHITECTURE.md` e `fase-7.md` têm linhas suas da fase 8 ainda sem commit: elas não entram nos meus commits.
- CPU e memória com a janela fechada e a fonte conectada, no app e no Helper: até 60 MB e 15 MB.
- `Scripts/test.sh`, revisão com o `spec-reviewer` contra a fase 7 (e regressão das fases 1 a 6) e o roteiro do teste manual.

## Herdado da fase 6

Nada da lista de `fase-7.md` entra no escopo. A permissão de fala do Helper e o que só roda no sistema de verdade esperam o teste manual. Ficam como estão: a contagem do orçamento só em memória, o teclado no Fluxo, a correção do Kepler, o `● NOVO` de nome reaproveitado e o Node embutido. A fonte nova herda do WhatsApp a falta de setas no Fluxo.

## Herdado da fase 7 (para `fase-8.md`)

O `fase-8.md` ainda é seu, sem commit. Quando ele entrar, esta lista vai para lá, como a da fase 6 foi para `fase-7.md`.

- **Só o teste manual prova:**
  - aposentar o Orbita antigo pelo clique;
  - o próximo login (só a barra, sem janela);
  - os números iguais aos do `/usage`;
  - a memória depois de abrir e fechar a janela.
- **Token do login:** o conector lê o token do login do Claude Code só para o pedido de uso, nunca para chamar modelo. A fase 8 roda o `claude -p` sem tocar na credencial dele.
- **Keychain:** o macOS pede de novo o item "Órbita: whatsapp.session" a cada Helper com código novo, por causa da assinatura ad hoc. Assinar com um certificado de verdade não tem fase.
- **Onde o app mora:** em `build/Orbita.app`, e o item de início aponta para lá. Instalar em `/Applications` não tem fase.
- **Agente dos limites:** o editor do campo "Fonte" no Lançar só escolhe conversas do WhatsApp. Um agente dos limites nasce pelo Lume, e o limiar (70% ou 90%) se troca no Fluxo.
- **Dois apps lendo:** até o antigo ir para o Lixo, os dois leem o mesmo endereço com o mesmo login, e "Muitas consultas" pode aparecer.

## Roteiro do teste manual

Fica para o fim de todas as fases. Com o app empacotado (`build/Orbita.app`), o Helper de verdade e o Claude Code logado.

Antes de começar:
- O app ficou aberto só na barra de menus, como se tivesse aberto pelo login. A primeira abertura com o aviso do Orbita antigo continua guardada para você: nenhuma captura nem conferência gravou "o aviso já apareceu".
- Se o macOS pedir a senha do item "Órbita: whatsapp.session", é o item do próprio app. Isso acontece uma vez a cada Helper com código novo, por causa da assinatura ad hoc. Permita. O login do Claude Code não pede nada.

1. Com o Orbita antigo aberto, encerre esta versão pelo painel da barra e abra de novo pelo Finder: a janela abre em Fontes com o aviso. Aceite abrir ao iniciar sessão, escolha "Encerrar e mover para o Lixo…" e confirme. O anel antigo some, `/Applications/Orbita.app` está no Lixo e sobra um item só na barra. Se preferir esperar, "Agora não" deixa uma linha no fim de Fontes com o mesmo botão.
2. Em Fontes, o Claude Code já está conectado, com 2 minutos e o anel seguindo a sessão: vieram do app antigo.
3. Compare o painel com o `/usage` do Claude Code: os mesmos números e as mesmas horas.
4. Troque o intervalo, o limite que o anel segue e a porcentagem: o ícone muda na hora. Encerre e abra o app: continua igual.
5. Desconecte: o anel some e nada mais é lido. Conecte de novo: a leitura volta na hora.
6. Desligue o Wi-Fi: o painel mostra os últimos números e "Sem conexão com a Anthropic". Religue: volta sozinho.
7. Saia da sessão do macOS e entre de novo: o ícone aparece sem você abrir o app, e a janela não abre. Abra a janela pelo painel: ela fica aberta. Feche: o app sai do Dock.
8. Com a janela fechada, encerre o app pelo painel e abra pelo Finder: a janela aparece. Antes da correção da etapa 9, o app ficava no Dock sem janela.
9. Peça ao Lume "me avise quando a sessão do Claude Code passar de 90%". O rascunho tem a fonte Claude Code e o gatilho "Nova métrica". Depois de lançar, a ligação da fonte nasce no Fluxo com "Só quando passar de 90%". Quando a sessão cruzar 90 %, o agente decide uma vez; nas leituras seguintes, nada novo no log.
10. Abra e feche a janela algumas vezes e veja no Monitor de Atividade, coluna Memória: Órbita até 60 MB, OrbitaHelper até 15 MB, CPU dos dois em 0,0 % parados, e nenhum Orbita antigo. Na etapa 11, sem abrir a janela, foram 30 MB e 7 MB.

## Riscos

- **Endpoint não documentado.** `/api/oauth/usage` e o cabeçalho beta podem mudar sem aviso. O decodificador tolerante do app antigo vem junto, e um erro de resposta vira estado com texto, sem derrubar nada.
- **Token fora do Claude Code.** O token do login é lido só para o pedido de uso, como o app antigo já faz, e nunca para chamar modelo (a fase 8 proíbe). A Anthropic pode recusar esse uso.
- **Keychain lido pelo Helper.** O app antigo lê a partir de um app comum; o Helper é um LaunchAgent. Se o macOS pedir acesso, o pedido aparece no login, sem janela por trás. Conferido em 04/12: o login do Claude Code, lido pelo `/usr/bin/security`, não pede nada. Quem pede é o item "Órbita: whatsapp.session", uma vez a cada Helper com código novo (a assinatura ad hoc muda); remontado sem mudar o Helper, a assinatura fica igual e nada é pedido.
- **Item de início do app antigo.** Depois de ir para o Lixo, ele pode continuar listado em Ajustes › Geral › Itens de Início até o macOS perceber. O aviso diz como tirar.
- **Lixo recusado.** O macOS pode não deixar um app mover outro app para o Lixo (permissão de gerenciar apps). O antigo já terá encerrado; o aviso mostra o motivo e manda arrastar pelo Finder.
- **Assinatura ad hoc.** Remontar o app podia desfazer o item de início. Conferido na etapa 8: não desfaz, o registro fica pelo caminho do app.
- **Onde o app mora.** Ele continua em `build/Orbita.app`, e o item de início aponta para lá. Instalar em `/Applications` não tem fase.
- **Memória.** Na etapa 11, com a janela fechada (nunca aberta), o app mediu 30 MB e o Helper 7,1 MB, abaixo dos tetos de 60 MB e 15 MB. A janela não devolve o que alocou ao fechar (fase 6: 43 MB aberta, 52 MB fechada, com a demonstração). Por isso o roteiro manual mede depois de abrir e fechar.
- **Dois itens na barra** até você usar o aviso da etapa 9. Os dois apps também leem o mesmo endereço com o mesmo login, e a resposta pode vir "Muitas consultas" (visto em 04/12, provavelmente por isso); o Helper diminui o ritmo sozinho.
- **Tamanho da fase.** São dez itens de escopo mais a tela Fontes, que não existia. As etapas 2 a 5 não têm tela e valem sozinhas.
