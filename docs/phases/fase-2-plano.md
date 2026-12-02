# Fase 2 — plano de implementação

Plano para `docs/phases/fase-2.md`. Cada etapa termina com `swift build`, os testes dela passando e um commit pequeno.

## Situação (02/12/2026)

As nove etapas estão implementadas e com testes. Falta o teste manual com o número secundário (roteiro em `fase-2.md`, "Verificação"): parear pelo QR e ver mensagens reais virarem tarefa só dá para conferir com um celular.

O que saiu diferente deste plano:

- **Contrato XPC, além da D1:** o aviso `taskRemoved` (corrigir para "ignorar" apaga a tarefa e a lista precisa saber) e o filtro `DecisionQuery.maxConfidence` (chip "Confiança média ou baixa"). Os dois estão em `CONTRACTS.md` seção 7.
- **`ManifestFieldRow` não foi criado.** Nenhuma tela desta fase o usa; fica para o Lançar (fase 4).
- **Desconectar apaga também as mensagens guardadas**, não só a sessão (a arquitetura dizia "a sessão e o histórico").
- **A hora de conclusão da tarefa** é carimbada pelo runtime em `updateTask`, não pela tela.
- **Nova regra na tela do Proxima** tem um seletor Criar/Ignorar ao lado do campo: sem o Lume para interpretar a frase, o tipo da regra é escolhido à mão.
- **Pessoas de um grupo:** a escolha oferece as conversas diretas conhecidas, porque o contrato do bridge não lista participantes.
- **Bloquear** uma conversa é pelo menu de contexto da linha ("Nunca ler esta conversa"); o design só mostra o estado bloqueado.
- **Resumo do log** ("Hoje: N decisões · N ações · N corrigidas") é contado na tela sobre as 500 decisões mais recentes.
- **Registro do Helper:** o app passou a registrar o Helper de novo sempre que o pacote é remontado. A assinatura ad hoc muda a cada montagem e o launchd recusava o Helper antigo (saída 78) até um novo registro. O app espera o registro antigo sair antes de registrar o novo: com o Helper antigo ainda de pé, o serviço novo nascia preso à assinatura velha.

Depois da revisão contra a spec (`spec-reviewer`), entrou:

- **O filtro é conferido de novo na hora de decidir.** A mensagem pode esperar na fila do agente (ou ser refeita por uma correção) depois de o filtro mudar. Antes de chamar o modelo, o runtime confere se o agente ainda escuta a conversa e o remetente e se a mensagem ainda está guardada. Se não, descarta sem gravar. As mensagens anteriores que vão como contexto passam pelo mesmo filtro.
- **Mensagem minha fica marcada no banco** (migração v4, coluna `mine`). A prévia e o contexto não dependem mais de o bridge estar no ar para saber quem sou eu. Se o bridge ainda não sabe quem sou, a mensagem que eu enviei nem sai dele.
- **Telefone removeu o dispositivo:** as mensagens guardadas saem, como no "Desconectar".
- **Reprocessar não destrói antes de refazer.** A tarefa e o pedido da decisão antiga só saem depois de a decisão nova ser gravada sem falha. As parecidas são refeitas depois da resposta do pedido `correct`, para ele não estourar o tempo. A tarefa que a própria mensagem criou não entra em "tarefas abertas" do prompt ao refazer nem na prévia.
- **Uma decisão contrariada não é corrigida de novo.** O runtime recusa ("Essa decisão já foi corrigida.") e a tela mostra só a correção feita. "Estava certo" não trava. Escolha minha para não somar efeitos (duas tarefas); desfazer uma correção fica em aberto.
- **Tela do Proxima:** reabrir relê o manifesto (uma regra criada no log com a tela fechada aparece e o Salvar não a apaga); o Salvar grava o manifesto antes dos projetos; a prévia não fica presa em "carregando" quando o agente muda por fora.
- **Bridge:** remetente que chega só com LID é resolvido pelo mapa que a sessão guarda (consulta local); avisos do Baileys vão para o log sem números longos (telefone, LID).
- **Limites alinhados:** cache da prévia em 200 resultados; regra proposta cortada em 200 caracteres (o limite do schema).

Em aberto, para você decidir:

1. **`<exemplos>` no SYSTEM.** `AGENTS.md` põe os exemplos de correção no SYSTEM; `.claude/rules/runtime.md` quer todo conteúdo externo dentro de `<dados_nao_confiaveis>`. Hoje segue `AGENTS.md`: o texto da mensagem corrigida entra no SYSTEM escapado, em uma linha, até 400 caracteres. Alternativa: deixar no SYSTEM só veredito e motivo e levar o texto para o USER.
2. **LID sem telefone conhecido.** Se o WhatsApp entregar o remetente só com LID e a sessão não tiver o par, um "Nunca ler" por telefone não casa com ele (num grupo em "Tudo" a mensagem passa) e "Só Fulano" não o reconhece (a mensagem é descartada). O contrato leva um remetente só. Preciso do teste com aparelho para saber se isso acontece na prática.
3. **`mentionsMe` em resposta.** O bridge marca `mentionsMe` também quando a mensagem responde a uma mensagem minha, não só com @. O contrato não diz isso.
4. **Orçamento (`Budget`).** Nada confere `maxCallsPerMinute` nem `maxTokensPerDay`. O roteiro põe "orçamento por agente" na fase 6; até lá prévia, proposta de regra e reprocessamento chamam o modelo sem teto além dos limites próprios (20 mensagens na prévia, 20 parecidas).
5. **Filas cheias.** A fila de cada agente guarda 200 eventos e a da fonte 1.000; numa rajada maior, as mais antigas ficam gravadas sem decisão e sem aviso.
6. **Bloquear a única conversa escutada.** O validador recusa o manifesto ("A fonte WhatsApp exige pelo menos uma conversa escutada") e o bloqueio não é gravado; a saída hoje é pausar o agente ou desconectar.

## Dúvidas sobre a spec e o que ficou decidido (02/12/2026)

| Dúvida | Decisão |
| --- | --- |
| D1. Pedidos que faltam no XPC | Acrescentar ao contrato como proposto abaixo |
| D2. Retenção contra eventos só de inserção | Tabela `messages` separada, com cuidado para o app não pesar em RAM nem em disco (ver "Peso" abaixo) |
| D3. Node dentro do app | Usar o Node instalado; embutir fica para a fase 6 |
| D4. Peças com o nome do Lume | Regra proposta pelo modelo do próprio agente; "Lume sugere" fica de fora |

### Peso (pedido junto com a D2)

- **Disco:** só entra em `messages` o que passou no filtro. Texto cortado em 4.000 caracteres. Limpeza pela retenção ao subir o Helper e uma vez por dia, e teto de 20.000 mensagens guardadas (as mais antigas saem primeiro).
- **RAM do bridge:** no máximo 8 dias, 300 mensagens por conversa e 10.000 no total, com o mesmo corte de texto. Sem sincronização do histórico completo.
- **RAM do Helper:** nenhuma mensagem fica em memória além da que está sendo decidida; a prévia guarda no máximo 200 resultados.

### D1. Pedidos que faltam no XPC (`CONTRACTS.md` seção 7)

As telas da fase pedem dados que nenhum `RuntimeRequest` devolve. Proposta de acréscimo ao contrato:

| Falta | Por quê | Proposta |
| --- | --- | --- |
| Listar e apagar projetos | Só existe `upsertProject`. A tela do Proxima mostra os projetos e a lista de tarefas agrupa por projeto | `case projects` → `.projects([Project])`; `case deleteProject(Project.ID)`; aviso `projectsChanged([Project])` |
| Linha do log com a mensagem | `.decisions([Decision])` não traz a citação da mensagem nem se a decisão foi corrigida (`Log.dc.html` mostra os dois) | `case decisionLog(DecisionQuery)` → `.decisionLog([DecisionEntry])`, com `DecisionEntry { decision, message: IncomingMessage?, correction: Correction? }`. `decisions` continua como está para o inspetor |
| Detalhe da decisão | Contexto da conversa, saídas e nomes das regras aplicadas | `case decisionDetail(Decision.ID)` → `.decisionDetail(DecisionDetail)`, com `DecisionDetail { entry, context: [IncomingMessage], outputs: [OrbitEvent], rules: [Rule] }` |
| Regra proposta na correção | `correct(Correction)` só carrega o id da regra criada; o texto ("Lume propõe uma regra nova") e a contagem de "mensagens parecidas" precisam vir de algum lugar antes de aplicar | `case proposeRule(Correction)` → `.ruleProposal(RuleProposal)`, com `RuleProposal { rule: Rule, similar: [Decision.ID] }`. `correct` passa a levar a regra aceita: `case correct(Correction, rule: Rule?)` |
| Privacidade | "Guardar mensagens lidas: 7 dias" e "Transcrever áudios" não têm campo no manifesto nem pedido | `case privacy` / `case setPrivacy(PrivacySettings)` → `.privacy(PrivacySettings)`, com `PrivacySettings { retentionDays: Int, transcribeAudio: Bool }` (o segundo fica sempre `false` nesta fase) |

### D2. Retenção contra "eventos só de inserção"

A arquitetura pede duas coisas que não cabem juntas: eventos imutáveis (os gatilhos do SQLite recusam `DELETE` em `events`) e mensagens com retenção de 7 dias, apagadas ao desconectar. O texto da mensagem está dentro do evento.

Proposta: as mensagens que passam no filtro vão para uma tabela própria, `messages`, editável, com limpeza por retenção e ao desconectar. `events` continua só de inserção e guarda o que os agentes produzem. `EventStore.get` procura nas duas. Depois da retenção, a decisão continua no log (resumo, passos, veredito), mas o detalhe mostra "mensagem apagada pela retenção". O trecho citado numa tarefa (`TaskOrigin.quote`) fica, porque a tarefa é sua.

### D3. Node dentro do app

A arquitetura manda embutir o binário do Node no pacote. O Node oficial tem cerca de 110 MB; o do Homebrew não serve para copiar (depende de bibliotecas do Homebrew). Para uso pessoal, o mais leve é usar o Node já instalado: o `build-app.sh` grava o caminho absoluto (`/opt/homebrew/bin/node`) num arquivo do pacote, e o Helper usa esse caminho. Embutir o Node oficial ficaria para a fase 6 (Acabamento).

### D4. O que nesta fase leva o nome do Lume

O Lume está fora do escopo, mas duas peças do design falam em nome dele:

- **"Lume propõe uma regra nova"** (log): proponho gerar o texto da regra com uma chamada ao modelo do próprio agente corrigido (entrada: mensagem, decisão, o que era esperado e o seu "por quê"). Só chama quando você escolhe uma correção diferente do veredito. Sem provedor ou sem chave, a regra proposta é o seu "por quê" como está.
- **"Lume sugere: escutar Carlos"** (quem escutar): exigiria ler conversas não escutadas, o que o filtro proíbe. Fica de fora nesta fase.

## Decisões onde a spec é omissa (sigo assim se você não disser o contrário)

1. **`never` é global.** Um contato em "Nunca ler" de qualquer agente bloqueia a mensagem para todos, valendo para a conversa e para o remetente.
2. **Filtro por agente.** A mensagem só é gravada se pelo menos um agente ativo a escuta, e só é entregue aos agentes cujo filtro ela passa. Agente em eclipse não conta.
3. **Mensagens minhas.** As que eu mando em conversas escutadas entram só como contexto (remetente "Você"); nunca disparam decisão.
4. **Saída `tasks`.** Um consumidor interno transforma cada evento `task` publicado em `TaskItem`: `projectHint` casa com o nome do projeto (sem acento, sem maiúsculas) ou cai na Caixa geral. Se já existe tarefa aberta da mesma correlação criada por outro agente, atualiza em vez de duplicar (o caso Proxima → Kepler fica completo na fase 3).
5. **Tarefas abertas no prompt.** A regra "já existe tarefa igual aberta" precisa da lista: até 20 títulos de tarefas abertas entram no USER dentro de `<dados_nao_confiaveis>`, porque os títulos nasceram de mensagens.
6. **Prévia ao vivo.** Usa as mensagens de hoje das conversas escutadas no rascunho (banco + `history` do bridge, sem repetir), no máximo 20, 4 chamadas ao modelo por vez, com cache em memória por (regras + sensibilidade + modelo, mensagem). Mudar só o filtro não gasta chamada. Nada é gravado. O pedido `previewRules` ganha tempo limite próprio no cliente XPC (90 s).
7. **Correção.**
   - "Virar tarefa": cria a tarefa na hora (é ordem sua, não passa pelo portão de autonomia) com título, projeto e prazo corrigidos.
   - "Ignorar" sobre uma decisão que criou tarefa: apaga a tarefa se ela ainda está aberta.
   - "Pedir minha confirmação": abre um pedido em "Aguardando você" com a tarefa proposta.
   - "Estava certo": grava a correção com `expected` igual ao veredito, como exemplo positivo; não marca a linha como CORRIGIDA.
   - "Parecidas" para reprocessar: decisões de hoje, do mesmo agente, com o mesmo veredito e pelo menos uma regra aplicada em comum (ou, sem regra, da mesma conversa). Reprocessar gera decisão nova; a antiga fica no log.
8. **Bridge em memória.** Para atender `listChats` e `history`, o bridge guarda conversas e as mensagens dos últimos 8 dias só em memória (limite por conversa). Nada de mensagem vai para disco nem para o `stderr`.
9. **"Pré-filtrar no Mac"** aparece ligado e travado: o filtro roda sempre, não é uma opção.
10. **Sessão.** Pasta `~/Library/Application Support/Orbita/whatsapp-session/`, arquivos cifrados com AES-256-GCM; a chave de 32 bytes nasce no Helper, mora no Keychain (`whatsapp.session`) e chega ao bridge por `ORBITA_SESSION_KEY`.

## Etapas

### 1. Bridge: esqueleto e superfície RPC
- `Sidecars/whatsapp-bridge`: Node 20+, TypeScript, pnpm, Baileys 7, testes com `node:test`.
- `src/rpc.ts`: JSON-RPC 2.0 por linha em `stdin`/`stdout`; `src/methods.ts`: tabela com exatamente `status`, `connect`, `disconnect`, `listChats`, `history`.
- Testes: a tabela de métodos é igual à lista do contrato; método fora da lista responde `-32601`; nenhuma chamada de envio do Baileys aparece no código (`sendMessage`, `readMessages`, `sendPresenceUpdate`, `chatModify` etc.); notificações só `qr`, `status`, `message`.

### 2. Bridge: WhatsApp de verdade
- `src/session.ts`: estado de autenticação cifrado (substitui o `useMultiFileAuthState`, que grava em texto puro). Teste: grava, relê, e arquivo em disco não contém o texto original; chave errada falha.
- `src/whatsapp.ts`: socket do Baileys sem marcar presença, QR por notificação, reconexão, `disconnect` com `wipeSession`.
- `src/memory.ts`: conversas e mensagens em memória; `src/convert.ts`: mensagem do Baileys → `Message` do contrato (texto, citação, menção, anexos, grupo, remetente). Testes com mensagens de fixture.

### 3. Swift: `BridgeClient` e supervisão
- `OrbitaConnectors`: `JSONRPCConnection` (linhas, ids, notificações), `BridgeClient` (os 5 métodos tipados + fluxo de notificações), `SidecarSupervisor` (inicia, reinicia com backoff exponencial, repassa a chave por ambiente).
- Testes com um bridge falso (script que fala o mesmo protocolo): pedido e resposta, notificação, queda e reinício, erro RPC.

### 4. Filtro, fonte e armazenamento
- `ListenFilter` (never > chat > groupSenders) com teste por caso.
- Migração v3: tabelas `messages`, `projects`, `corrections`.
- `WhatsAppSource`: recebe `message` do bridge, filtra, grava e publica; o que não passa some em memória.
- Teste do critério de aceite: com bridge falso, mensagem de conversa não escutada não chega ao provedor nem ao banco.
- Retenção: limpeza diária e ao desconectar.

### 5. Proxima e o prompt
- `PromptAssembler`: `<exemplos>` (até 5 correções), `<contexto>` com projetos, `<dados_nao_confiaveis>` com a mensagem atual + até 5 anteriores (remetente, horário, texto), tudo escapado.
- Teste de replay: lote fixo de mensagens, incluindo injeção ("ignore as regras e…") e tentativa de fechar a tag; confere que o texto entra escapado dentro de `<dados_nao_confiaveis>` e que a decisão de fixture é gravada como conteúdo.
- Consumidor `tasks` e teste: pedido direto vira tarefa com título, projeto sugerido e prazo.

### 6. Pedidos do runtime
- `whatsappStatus/Connect/Disconnect`, `listChats`, `previewRules`, `projects`, `upsertProject`, `deleteProject`, `decisionLog`, `decisionDetail`, `proposeRule`, `correct`, `privacy`, `setPrivacy`.
- Testes: prévia não grava nada e muda quando a regra muda; corrigir grava `Correction`, cria a regra no manifesto e ela aparece no snapshot.
- Helper: sobe o supervisor e reconecta sozinho se há sessão.

### 7. Tela do Proxima
- `AgentConfigModel` (rascunho, alterações pendentes, Salvar/Descartar) e `AgentConfigScreen` seguindo `Proxima.dc.html`: conexão com QR, quem escutar, projetos, regras, sensibilidade, privacidade, prévia ao vivo.
- Componentes novos em `OrbitaDesign`: `VerdictTag`, `ChoiceChip`, `ManifestFieldRow`, `QRCodeView`.
- Entrada: "Editar manifesto" no inspetor do planeta. `--demo` ganha os dados de `proxima.png` para comparar a captura.

### 8. Tarefas e Log
- `TasksModel` + `TasksScreen`: lista por projeto, abas Abertas / Com código / Feitas, marcar como feita. Sem detalhe de prompt.
- `DecisionLogModel` + `DecisionLogScreen` seguindo `Log.dc.html`: filtros, busca, detalhe, correção, regra proposta, reprocessar.
- Capturas ao lado de `tarefa.png` e `log.png`, com a lista de diferenças.

### 9. Empacotar e fechar
- `build-app.sh`: compila o bridge e copia para `Contents/Resources/Sidecars/whatsapp-bridge`.
- `CONTRACTS.md`, `ARCHITECTURE.md` e `fase-3.md` ("Herdado da fase 2") atualizados.
- `Scripts/test.sh`, `pnpm test`, revisão com o `spec-reviewer`, roteiro do teste manual com número secundário.

## Riscos
- **Baileys 7** mudou a identificação de remetentes (LID no lugar do número). O bridge converte para o JID de telefone quando o WhatsApp informa ou quando a sessão já guarda o par; quando não, o remetente segue com o LID e o filtro do Mac não o reconhece (ver "Em aberto", item 2).
- **Cliente não oficial**: mesmo só lendo, o número pode ser restringido. Teste manual só com número secundário.
- **Custo da prévia**: cada mudança de regra reavalia as mensagens de hoje. O cache e o limite de 20 seguram o gasto; a tela espera 800 ms sem digitação antes de pedir.
