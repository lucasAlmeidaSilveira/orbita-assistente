# Fase 7 — Um Órbita só

## Objetivo
Incorporar o Orbita que já existe (`../orbita`, o monitor de limites do Claude Code na barra de menus) a este app. No fim há um app só, chamado Órbita: os limites de uso viram uma fonte do sistema, aparecem na barra de menus e na janela, e o app antigo é aposentado sem perder as preferências.

## O que existe hoje em `../orbita`
- App de barra de menus (`LSUIElement`), bundle id `io.github.lucasalmeidasilveira.orbita`, instalado em `/Applications/Orbita.app`, cerca de 2 MB e 14 MB de memória.
- `OrbitaCore`: `UsageLimit` (sessão de 5 h, semanal, semanal por modelo, tipo desconhecido), `UsageSnapshot`, `UsageError`, leitor do login do Claude Code (`/usr/bin/security`, item `Claude Code-credentials`, com o arquivo `~/.claude/.credentials.json` de reserva) e cliente de `GET https://api.anthropic.com/api/oauth/usage`.
- `OrbitaUI`: anel na barra de menus, painel com uma linha por limite (barra segmentada com o marcador de ritmo), estados de desconectado, carregando, erro e dado antigo, preferências (intervalo de 1, 2, 5 ou 15 min; qual limite o anel segue; mostrar a porcentagem; abrir no login) em `UserDefaults`.
- Só leitura: nunca grava no Keychain nem renova o token, porque isso deslogaria o Claude Code. O token fica em memória só durante a chamada.
- Testes de decodificação, do cliente (com fixtures) e da matemática dos limites.

## Ler antes
`CLAUDE.md`, `docs/ARCHITECTURE.md` (Módulos, Runtime, Interface), `docs/CONTRACTS.md` seções 3, 6 e 7, `docs/DESIGN.md`, `docs/phases/fase-5.md` (widgets) e `fase-6.md` (`MenuBarExtra`), e o código de `../orbita` (`Sources/OrbitaCore`, `Sources/OrbitaUI`, `Tests/OrbitaCoreTests`, `README.md`).

## Depende de
- Fase 5: `WidgetRenderer`. A fase 5 não tem fonte de métricas: a `claude-code` é a primeira que publica `MetricSample`, sem LLM.
- Fase 6: `MenuBarExtra` do Órbita. O anel de limites entra nele; não pode haver dois itens na barra de menus.

## Escopo
1. **Domínio em `OrbitaCore`.** Trazer `UsageLimit`, `UsageSnapshot` e `UsageError` como `PlanLimit`, `PlanUsage` e `PlanUsageError` (o nome `Usage` já é dos tokens de uma decisão), `Codable` + `Sendable`, com a mesma matemática: severidade em 70% e 90%, fração do tempo já passado, limite vencido mostrado como vazio.
2. **Conector em `OrbitaConnectors`.** Fonte `claude-code` com o leitor de credencial e o cliente de uso. Roda só no Helper. Continua só leitura, como o `whatsapp-bridge`: nenhum método que grave no Keychain ou renove o token. O token nunca vai para disco, log ou XPC.
3. **Leitura periódica no Helper.** O `Scheduler` dispara a leitura no intervalo escolhido, com espera crescente enquanto falha e leitura sob demanda quando o painel abre e o dado tem mais de 30 s. Desconectado, não agenda nada.
4. **Eventos.** Cada leitura publica um `MetricSample` por limite (`plan.session`, `plan.weekly`, `plan.weekly.<modelo>`, unidade `%`) com emissor `source:claude-code`. Assim um agente pode reagir por manifesto e trajetória, sem código específico. Os limiares de 70% e 90% são avaliados sem LLM.
5. **Contrato XPC (`CONTRACTS.md` seção 7).** Pedidos para ler o estado dos limites, conectar e desconectar a fonte e gravar as preferências; resposta e aviso `planUsage` com a última leitura, o erro atual e a hora da leitura. As preferências passam para a tabela `settings` do Helper.
6. **Barra de menus.** O `MenuBarExtra` da fase 6 ganha o anel (seguindo sessão, semanal ou o maior, com a porcentagem opcional) e a seção de limites, uma linha por limite com o tempo até zerar. Os componentes vão para `OrbitaDesign` usando os tokens, não o `Theme` antigo.
7. **Janela.** Em Fontes, a fonte "Claude Code" com conectar, desconectar e o estado da última leitura. Em Órbitas, ela aparece como estrela fixa ("FONTE · CLAUDE CODE") quando alguma trajetória sai dela.
8. **Migração.** Na primeira execução depois desta fase, ler uma vez as preferências de `io.github.lucasalmeidasilveira.orbita` (`isConnected`, `refreshIntervalSeconds`, `menuBarMetric`, `showsPercentInMenuBar`) e gravar no Helper. Se o app antigo abria no login, oferecer o mesmo no novo.
9. **Aposentar o app antigo.** Se `/Applications/Orbita.app` com o bundle id antigo estiver instalado ou rodando, o Órbita avisa uma vez e oferece encerrar e mover para o Lixo, com confirmação. Achar o processo pelo bundle id, nunca pelo nome. Nada é apagado sem o clique do usuário.
10. **Testes.** Portar os testes de `../orbita/Tests/OrbitaCoreTests` (com as fixtures) para os módulos novos e cobrir a leitura periódica com relógio controlado, a publicação dos `MetricSample` e a migração das preferências.

## Fora de escopo
- Renovar o login do Claude Code ou gravar no Keychain dele.
- Chamar modelos com o login do Claude Code: é a fase 8, pelo `claude -p`, e nunca com o token que este leitor obtém.
- Limites de outros provedores (OpenAI, local).
- Mudar o comportamento do repositório público `../orbita` (ver decisões em aberto).

## Herdado da fase 6
- A barra de menus já tem o item do Órbita (a estrela do Lume) com o painel em seções: Lume, Agentes e Aguardando você. A seção de limites e o anel entram nele. Até esta fase são dois itens na barra: a estrela e o anel do app antigo.
- Peso com a janela fechada (decisão em aberto 6): na fase 6, com a carga de demonstração e sem o Helper de verdade, o app ficou em 0,0 % de CPU em repouso e 52 MB com a janela fechada (43 MB com ela aberta: fechar não devolve memória). Com o painel de comando aberto, 0,0 % também.
- A permissão de fala do Helper não foi provada: falta ver se o macOS mostra o pedido para um LaunchAgent. Sem ela, "Transcrever áudios" não liga e a tela diz por quê. A alternativa (transcrever no app, só com ele aberto) espera a sua decisão, depois do item 17 do roteiro manual de `fase-6-plano.md`.
- O que só roda no sistema de verdade ainda não rodou: transcrição e ditado com o reconhecedor do macOS, as notificações com Aprovar e Recusar, o VoiceOver, as telas com "Navegação por teclado" ligada e o Reduzir Movimento ligado. Está tudo no roteiro do teste manual de `fase-6-plano.md`.
- Orçamento: a contagem do que ficou sem decisão enquanto um agente estava sem orçamento fica só em memória; reiniciar o Helper no meio zera a contagem (o agente continua parado).
- Teclado: no Fluxo as setas não chegam à fonte (ligar o WhatsApp a um agente sem mouse é pelo ⌘K) e arrastar um cartão é só com o mouse; "Aguardando você" não tem parada de Tab sem a "Navegação por teclado" do macOS.
- Correção do Kepler: a tarefa que volta por "Não era duplicata" não vai sozinha ao Galileo (o prompt se pede na tarefa), e pedido de mover ou mesclar só aceita "Estava certo" no log.
- `● NOVO`: um agente lançado com o nome de outro que foi apagado depois de decidir só aparece como novo na sessão em que foi lançado.
- Embutir o Node no app ficou sem fase marcada.

## Decisões em aberto (responder antes de implementar)
Respondidas em 04/12/2026, na seção Decisões de `fase-7-plano.md`. Em resumo:
- o app continua `dev.orbita.assistente`;
- o repositório público fica à parte;
- o código foi copiado, com o aviso MIT em `LICENSES/orbita-MIT.txt`;
- o painel e Fontes têm desenho aprovado (`docs/design/limites.png` e `fontes.png`);
- só pt-BR;
- metas: app até 60 MB, Helper até 15 MB e 0,0 % de CPU em repouso.

1. **Identidade do app final.** Manter `dev.orbita.assistente` ou adotar `io.github.lucasalmeidasilveira.orbita`. Adotar o antigo herda o item de login e as preferências, mas quem instalou o app público receberia o assistente inteiro como atualização.
2. **Destino do repositório público.** O `orbita` continua existindo como app leve à parte (e este só importa o código), ou é encerrado em favor deste.
3. **Como trazer o código.** Copiar os arquivos (simples, sem histórico) ou `git subtree` (mantém o histórico). O `LICENSE` de lá precisa valer aqui também.
4. **Visual do painel.** Não há `.dc.html` para o painel de limites dentro do Observatório orbital. Proposta: manter a estrutura do painel atual (linha por limite, barra segmentada, marcador de ritmo) redesenhada com os tokens. Precisa de um desenho aprovado antes de codar.
5. **Idioma.** O app antigo tem inglês e pt-BR; este é só pt-BR. Proposta: levar só o pt-BR.
6. **Peso com a janela fechada.** O app antigo usa cerca de 14 MB. Aqui o item da barra de menus exige o app aberto além do Helper. Proposta de alvo: 0% de CPU em repouso e memória medida e registrada no relatório da fase; definir o teto aceitável.

## Critérios de aceite
- Com o Claude Code logado, o anel e o painel mostram os mesmos números do `/usage`, e a leitura acontece no Helper (a interface só fala com o `RuntimeClient`).
- Nenhum caminho de código grava no Keychain do Claude Code nem renova o token (teste que falha se aparecer método de escrita no conector).
- Token ausente, vencido, sem permissão, rede fora e resposta desconhecida viram, cada um, um estado com texto na interface (testes com fixtures, sem rede).
- Limite cujo horário de zerar já passou aparece vazio até a próxima leitura (teste).
- Cada leitura publica os `MetricSample` no barramento, e uma trajetória da fonte para um agente entrega esses eventos (teste).
- As preferências do app antigo aparecem iguais no novo depois da primeira execução, e a migração roda uma vez só (teste).
- Com o app antigo aberto, o Órbita avisa e, depois da confirmação, sobra um item só na barra de menus.
- Desconectado, o Helper não agenda leitura nenhuma (teste).

## Verificação
`swift build && Scripts/test.sh`; `Scripts/build-app.sh --open`; comparar o painel com o `/usage` do Claude Code; captura do painel nos estados normal, elevado, crítico, erro e desconectado; medir CPU e memória com a janela fechada.

## Até lá: os dois apps convivem
- Até você usar "Encerrar e mover para o Lixo…" no aviso de Fontes (fase 7, etapa 9), os dois apps convivem. São dois itens na barra, e os dois leem os limites com o mesmo login.
- O app antigo e este têm o mesmo nome de processo (`Orbita`). Nunca encerrar processo pelo nome (`pkill -x Orbita`, `killall Orbita`), nem depois do Lixo. Use o caminho do binário, o PID, o rótulo do launchd ou, no app, o bundle id.
- Não instalar este app em `/Applications/Orbita.app` nem usar o bundle id antigo: pela decisão 1, o app continua `dev.orbita.assistente`.

## Prompt sugerido (sessão nova, modo plano)
> Leia `docs/phases/fase-7.md`, os arquivos citados em "Ler antes" e o código de `../orbita`. Confirme comigo as decisões em aberto, depois proponha um plano em etapas pequenas e grave em `docs/phases/fase-7-plano.md`.
