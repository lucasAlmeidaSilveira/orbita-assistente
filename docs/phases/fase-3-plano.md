# Fase 3 — plano de implementação

Plano para `docs/phases/fase-3.md`. Cada etapa termina com `swift build`, os testes dela passando e um commit pequeno.

## Situação (02/12/2026)

Etapas 1 a 8 feitas, cada uma no seu commit (`124189b` … `9325bff`); `Scripts/test.sh` passa com 326 testes. Falta o teste manual com mensagem real e o Terminal (roteiro no fim deste arquivo).

A revisão com o `spec-reviewer` achou e já está corrigido (`9325bff`):
- duas tarefas de código na mesma mensagem: o prompt da segunda ia para a primeira e a segunda ficava presa em "gerando prompt…". Agora o runtime segue o elo saída → decisão → evento de entrada (`DecisionStore.producing`) para achar a tarefa de cada saída do Kepler e de cada prompt do Galileo;
- mover ou mesclar uma tarefa de código (já aprovado) não levava ao prompt: o Galileo agora escreve para a tarefa apontada em `replaces`;
- a tela conseguia pôr a tarefa em `generatingPrompt` ou `promptReady` sem geração; agora só conclui e reabre, e reabrir com prompt volta a "prompt pronto";
- "◌ gerando prompt…" na lista saía com a fonte errada; faltavam prévias de `RepositoryFields`, da folha de projeto e do `Shimmer`; valores soltos no editor; a folha guardava a stack velha ao trocar de pasta; o prompt ficava no disco se o Terminal não abrisse; a pasta `handoff` só ganhava `0700` ao ser criada;
- um teste roda o script gerado com um `claude` falso: entra na pasta, o prompt chega inteiro como um argumento (com aspas, `$(…)` e crase) e os dois arquivos somem.

Ficou para você decidir: **duplicata com confiança baixa.** Hoje o Kepler em `act` apaga a tarefa repetida mesmo com `confidence: low`, e corrigir decisão do Kepler está desligado nesta fase (decisão 15), então um engano não se desfaz pela tela. Opções: não apagar com confiança baixa (a tarefa fica e o log mostra o motivo), ou abrir um pedido em "Aguardando você".

Onde a implementação saiu diferente do plano:
- A revisão da carga inicial (Galileo, trajetória Kepler → Galileo, Kepler em `act`) entrou na etapa 4, não na 3: só faz sentido com o prompt do Galileo pronto.
- "Configurar projeto Loja" abre uma folha só com repositório e stack, não o editor inteiro da tela do Proxima (decisão 14): o editor inteiro depende das conversas escutadas, que a tela de Tarefas não carrega. Nome, pessoas e sinais continuam na tela do Proxima, onde o editor ganhou os mesmos dois campos.
- ⌘C (decisão 13) respeita seleção em qualquer campo da tela, não só no editor: com texto selecionado no campo "Outra resposta…", copia a seleção.
- Na demonstração (`--demo`), as opções da primeira lacuna são respostas ("na pasta public/banners", "no Drive do cliente", "adiciono depois") e não as ações do design ("Escolher arquivo…", "Pedir à Ana"), por D4; a segunda lacuna responde "todo o Brasil" em vez de "Sim", porque a troca é direta (D2) e "Sim" não cabe no lugar do marcador.

## O que o código de hoje faz e o que isso muda no plano

- **A tarefa nasce antes de o Kepler decidir.** O consumidor de tarefas grava o `TaskItem` assim que o evento do Proxima é publicado; o Kepler recebe o mesmo evento depois, pela trajetória. Por isso "duplicata ignorada" exige apagar a tarefa que já existe, e não só deixar de criar.
- **A tarefa tem o id do evento que a criou.** A decisão do Kepler tem esse evento como entrada, então dá para achar a tarefa sem heurística.
- **O banco instalado já foi semeado** (`seeded = 1`): tem Proxima (`act`), Kepler (`suggest`, só `createTasks`, versão 11), Hypatia e Janssen, e a trajetória Proxima → Kepler. O Galileo e a trajetória Kepler → Galileo não entram sozinhos: a carga inicial só roda uma vez.
- **Três pedidos do XPC já existem e respondem "chega numa próxima fase":** `answerGap`, `regeneratePrompt`, `openInClaudeCode`. Nenhum pedido novo é necessário.
- **O gatilho é só o tipo do evento** (`event(task)`). Nada hoje impede o Galileo de ser chamado para uma tarefa sem código.

## Dúvidas sobre a spec e o que ficou decidido (02/12/2026)

| Dúvida | Decisão |
| --- | --- |
| D1. Como o Kepler aponta uma tarefa que já existe (mover, mesclar) | Campo novo `TaskDraft.replaces: [UUID]` |
| D2. O que acontece ao responder uma lacuna | Troca direta do marcador pela resposta, sem chamar o modelo (eu tinha recomendado a reescrita) |
| D3. Autonomia e permissões do Kepler e do Galileo | Os dois em `act` e com `readMessages`; o Kepler instalado passa de `suggest` para `act` |
| D4. Resposta livre na lacuna | Campo de texto abaixo das opções |

### D1. Mover e mesclar tarefas que já existem

O escopo pede `needsApproval` para mover e mesclar. O pedido de aprovação guarda eventos (`ApprovalRequest.proposed`) que são publicados quando você aprova, e o `TaskDraft` não tem como dizer "esta tarefa aqui": a saída do Kepler sempre leva a correlação da mensagem nova.

Decidido: `TaskDraft` ganha `replaces: [UUID]` (vazio = tarefa nova).

- Um id: o rascunho atualiza essa tarefa (mover de projeto, renomear).
- Dois ou mais: mescla na primeira; as outras saem e as mensagens de origem se juntam.
- Checado em código: saída com `replaces` preenchido sempre vira pedido em "Aguardando você", qualquer que seja o veredito ou a autonomia. Id que não existe ou de tarefa concluída torna a saída inválida (decisão `failed`).
- Para isso, as tarefas abertas vão ao prompt do Kepler com id, título e projeto (hoje vai só o título).

Alternativa sem mudar o contrato: casar pela lista `sourceMessageIDs`. Descartei porque a tarefa criada por uma correção e a tarefa mesclada têm listas que se sobrepõem, e o modelo teria de copiar ids de mensagem em vez de ids de tarefa.

### D2. Responder uma lacuna

O critério de aceite só pede "nova versão do prompt sem o marcador". O design mostra mais: a resposta "Sim" para "O frete grátis vale para todo o Brasil?" virou a linha "Frete grátis válido para todo o Brasil" nos critérios de aceite. Isso é reescrita, não troca de texto.

- **Troca direta (decidido).** O marcador é substituído pela resposta na hora, sem chamada ao modelo: instantâneo e de graça. A resposta fica gravada na lacuna e a versão sobe.
- **Reescrita pelo Galileo (descartada para o clique).** Custaria uma chamada do modelo mais capaz e alguns segundos por resposta.

Para o texto ficar bom com a troca direta:

- O prompt do Galileo passa a pedir que o marcador fique onde a resposta cabe como texto ("Frete grátis válido para: ⟨abrangência: aguardando você⟩"), e que as opções sejam escritas para ler bem nesse lugar.
- "Gerar de novo" refaz o prompt inteiro levando as respostas já dadas como contexto, para quando a troca deixar a frase truncada. Lacuna respondida não volta a ser perguntada.
- Marcador que aparece mais de uma vez é trocado em todas as ocorrências.

### D3. Autonomia e permissões do Kepler e do Galileo

- **Autonomia.** Com o Kepler em `suggest`, cada tarefa pede duas aprovações (a do Proxima, se ele estiver em `suggest`, e a do Kepler). Decidido: Kepler e Galileo em `act`: classificar e redigir um prompt não saem do app. O que tem impacto continua passando por você em código: mover e mesclar (D1) e qualquer decisão de confiança baixa.
- **Mensagem de origem.** O Kepler compara pessoas e sinais com a mensagem, e o Galileo cita o pedido original. Hoje o Kepler só tem `createTasks`. A mensagem de origem e o trecho citado só entram no prompt de quem tem `readMessages`, e os dois ganham essa permissão. "Nunca ler" continua valendo: mensagem de conversa bloqueada ou já apagada pela retenção não entra.
- **Banco que já existe.** Uma revisão da carga inicial, que roda uma vez: insere o Galileo, cria a trajetória Kepler → Galileo, acrescenta `readMessages` ao Kepler e passa a autonomia dele para `act`. O resto do manifesto do Kepler (regras, modelo) fica como você deixou.

### D4. Resposta livre na lacuna

O design mostra só opções em pílulas ("Escolher arquivo…", "Pedir à Ana", "Adiciono depois"). O contrato tem `options: [String]`, texto puro, e duas dessas opções não têm como funcionar assim:

- "Onde está a arte nova?" só se responde com um caminho, que não cabe numa opção pronta.
- "Pedir à Ana" seria enviar mensagem, e o bridge é somente leitura.

Decidido: um campo "Outra resposta…" abaixo das pílulas, e instruir o Galileo a só oferecer opções que sejam respostas (nunca ações). É uma divergência pequena do `Tarefa.dc.html`.

## Decisões onde a spec é omissa (sigo assim se você não disser o contrário)

1. **Duplicata.** Quando um agente com gatilho `event(task)` devolve `ignored`, o runtime apaga a tarefa que o evento de entrada criou, se ninguém mexeu nela (aberta, sem prompt). O motivo fica no resumo e nos passos da decisão do Kepler.
2. **Caixa geral explícita.** `projectHint` nulo (ou que não casa com nenhum projeto) vindo do Kepler tira a tarefa do projeto que o Proxima sugeriu. Hoje o projeto antigo seria mantido.
3. **Só tarefa com código chega ao Galileo.** Regra por capacidade, não por agente: quem tem `codePrompt` nas saídas só é disparado por tarefa com `needsCode == true`. É conferido em código antes de chamar o modelo (o mesmo ponto que hoje confere o filtro de escuta).
4. **Saída do Galileo.** `AgentOutput.Item` ganha `codePrompt` com `{ markdown, gaps: [{ question, options, placeholder }], context: [repository | claudeMD | stack | conversation] }`. O runtime acrescenta os ids das lacunas, o `taskID` (a tarefa da mesma correlação) e os valores do contexto que ele mesmo forneceu.
5. **Validação do prompt, em código.** Saída inválida vira decisão `failed`, sem conserto:
   - as 5 seções (`# Contexto`, `# Objetivo`, `# Critérios de aceite`, `# Pontos de atenção`, `# Como trabalhar`), nessa ordem e sem outras de primeiro nível;
   - no máximo 3 lacunas, cada uma com 2 a 4 opções;
   - todo marcador `⟨…⟩` do texto tem uma lacuna, e todo `placeholder` aparece no texto;
   - item de contexto que o runtime não forneceu.
6. **Leitura do repositório.** Só para agente com `readRepository`. `CLAUDE.md` até 4 KB e árvore de 1º e 2º nível, com no máximo 200 entradas, sem pastas ocultas nem `node_modules`, `build`, `dist`, `.build`, `DerivedData`, `Pods`, `vendor`. Tudo dentro de `<dados_nao_confiaveis>`: é conteúdo de arquivo. O caminho e a stack vão em `<contexto>`.
7. **Stack.** Detectada no runtime ao salvar o projeto com repositório e sem stack, por arquivos na raiz: `package.json` (olhando dependências: Next.js, React, Vue, Svelte, Tailwind, TypeScript), `Package.swift`, `Cargo.toml`, `go.mod`, `pyproject.toml`/`requirements.txt`, `Gemfile`, `pom.xml`/`build.gradle`, `composer.json`. Você pode digitar por cima; apagar o campo e salvar detecta de novo.
8. **Projeto sem repositório, ou Caixa geral.** O Galileo gera o prompt mesmo assim, sem árvore nem `CLAUDE.md`. "Abrir no Claude Code" fica desligado com o aviso "Configure o repositório do projeto"; "Copiar" funciona.
9. **Versões.** O contrato guarda um número (`CodePrompt.version`), não o histórico. A versão sobe a cada geração, a cada lacuna respondida e quando você salva o texto editado. A tela mostra "editável · v2"; não há como voltar a uma versão antiga.
10. **Andamento.** Tarefa com código: Tarefa criada → Prompt pronto → Em implementação → Concluída. "Abrir no Claude Code" leva a tarefa a `inProgress`. Se o Galileo falhar, a tarefa volta a `open` e a falha fica no log.
11. **"Gerar de novo".** O runtime entrega a tarefa atual direto aos agentes ativos que têm `codePrompt` nas saídas, com emissor `user`. A decisão passa pelos mesmos portões e fica no log.
12. **Abrir no Claude Code.** O Helper grava o prompt num arquivo `0600` e um script `.command` em `~/Library/Application Support/Orbita/handoff/`, e abre o script no Terminal. O script entra na pasta, roda `claude "$(cat arquivo)"` (com `--permission-mode plan` se o toggle estiver ligado) e apaga os dois arquivos. O texto do prompt nunca é interpolado no script: ele veio de mensagens. Com lacunas pendentes o botão funciona e a tela avisa quantas faltam.
13. **⌘C.** Copia o prompt inteiro, menos quando há texto selecionado no editor: aí vale a cópia normal da seleção.
14. **Onde editar repositório e stack.** No editor de projeto que já existe na tela do Proxima, com "Escolher pasta…". O link "Configurar projeto Loja" do detalhe abre o mesmo editor numa folha.
15. **Corrigir decisão do Kepler ou do Galileo no log.** O fluxo de correção da fase 2 foi feito para mensagem → tarefa. Para esses dois, o log mostra a decisão e o raciocínio; corrigir fica desligado nesta fase.

## Mudanças de contrato (`CONTRACTS.md`, no mesmo commit do código)

| Onde | Mudança |
| --- | --- |
| Seção 3, `TaskDraft` | `replaces: [UUID]` (D1); ausente no JSON antigo vale vazio |
| Seção 4, saída do agente | Item `{ "kind": "codePrompt", "codePrompt": { markdown, gaps, context } }` e `replaces` no item `task` |
| Seção 4 | Regras novas do portão: `replaces` sempre pede aprovação; `ignored` de quem recebe `task` apaga a tarefa intocada |
| Seção 5 | Como a versão sobe; validação das 5 seções e das lacunas |
| Seção 7, "Formas JSON" | `ContextRef`: `{"type":"repository","path":"…"}`, `{"type":"claudeMD","path":"…"}`, `{"type":"stack","stack":"…"}`, `{"type":"conversation","correlationID":"…"}` |
| Seção 7 | Texto de `answerGap`, `regeneratePrompt` e `openInClaudeCode`: respondem `.ok` e o resultado chega por `taskChanged` |

`AGENTS.md` também muda: contexto do Kepler (tarefas abertas com id e projeto, mensagem de origem), contexto do Galileo ao refazer (respostas já dadas), onde pôr o marcador (D2) e a linha sobre opções de lacuna (D4).

## Etapas

### 1. Projetos: repositório e stack
- `OrbitaConnectors`: `RepositoryReader` (stack, `CLAUDE.md`, árvore), sem dependência nova.
- `upsertProject` expande `~`, confere que a pasta existe e detecta a stack.
- Testes com pastas temporárias: cada arquivo de stack, limite de 4 KB, pastas ignoradas, teto de entradas, pasta inexistente.

### 2. Contrato: `codePrompt` e `ContextRef`
- `AgentOutput.Item.codePrompt`, schema, conversão para `CodePromptPayload` e validação do prompt (decisão 5).
- Forma JSON fixa do `ContextRef`.
- Testes: ida e volta do JSON; cada caso de saída inválida vira `failed`.

### 3. Kepler
- Carga inicial com revisão: Galileo, trajetória, permissões (D3).
- Prompt do Kepler com mensagem de origem (só com `readMessages`) e tarefas abertas com id e projeto.
- Consumidor: Caixa geral explícita, duplicata apaga a tarefa intocada, `replaces` (D1) com pedido obrigatório.
- Testes dos critérios de aceite: tarefa cai no projeto do Kepler; sem correspondência, Caixa geral; duplicata some com o motivo no log; mover e mesclar só depois de aprovar; `replaces` vindo de agente em `act` não é aplicado sem aprovação.

### 4. Galileo
- `Prompts/galileo.md`, manifesto de partida, admissão só com `needsCode`.
- Contexto: repositório, stack, `CLAUDE.md`, árvore, pedido original; tudo o que é externo dentro de `<dados_nao_confiaveis>`.
- Consumidor de `codePrompt`: anexa à tarefa, versão, `generatingPrompt` → `promptReady`, volta a `open` na falha.
- Testes: replay Proxima → Kepler → Galileo com provedor de fixture; `CLAUDE.md` com tentativa de injeção entra escapado; agente sem `readRepository` não recebe o repositório.

### 5. Lacunas, gerar de novo e abrir no Claude Code
- `answerGap` (troca direta, D2), `regeneratePrompt` (leva as respostas já dadas), `openInClaudeCode` com o lançador do Terminal atrás de um protocolo.
- `updateTask`: sobe a versão quando o texto muda; recusa edição durante a geração.
- Testes: responder lacuna gera versão nova sem o marcador e sem chamar o provedor; gerar de novo manda as respostas no prompt; script gerado não contém o texto do prompt e cita a pasta entre aspas; modo plano liga e desliga a opção; sem repositório, falha com mensagem.

### 6. Design: `PromptEditor` e `GapCard`
- `PromptEditor` sobre `NSTextView`: mono 12/19, títulos `#` em ciano, marcadores `⟨…⟩` em âmbar, editável.
- `GapCard`, pílula de contexto, andamento de 4 passos, estado "◌ gerando prompt…" (ciclo em camada do Core Animation; parado com Reduce Motion).
- Prévias para cada estado.

### 7. Tela de Tarefas completa
- `TasksModel`: prompt em edição, salvar, responder lacuna, gerar de novo, copiar, abrir, modo plano.
- `TasksScreen` conforme `Tarefa.dc.html`: lista com "● prompt pronto" e "◌ gerando prompt…", detalhe com origem, andamento, prompt, lacunas, contexto usado.
- Editor de projeto com repositório e stack; link "Configurar projeto".
- `--demo` com os dados de `tarefa.png`; captura ao lado da imagem e lista de diferenças.

### 8. Fechar
- `CONTRACTS.md`, `AGENTS.md`, `ARCHITECTURE.md` e `fase-4.md` ("Herdado da fase 3") atualizados.
- `Scripts/test.sh`, revisão com o `spec-reviewer`, roteiro do teste manual (mensagem real → tarefa no projeto → prompt → Terminal).

## Riscos
- **Custo do Galileo.** Modelo mais capaz, com `CLAUDE.md` e árvore no prompt, a cada geração e a cada "Gerar de novo". Responder lacuna não chama o modelo (D2). Os limites da decisão 6 seguram o tamanho; o orçamento por agente só chega na fase 6.
- **`claude` fora do PATH do Terminal.** O script roda no shell de login; se o comando não existir, o Terminal mostra o erro e o prompt continua na tarefa. Entra no roteiro do teste manual.
- **Editor com cores sobre `NSTextView`.** É a peça de interface mais arriscada da fase (seleção, desfazer, VoiceOver). Se travar, o plano B é texto simples editável com a prévia colorida ao lado, e eu aviso antes de trocar.
- **Injeção por arquivo do repositório.** O `CLAUDE.md` de um projeto de terceiros é conteúdo externo. Fica em `<dados_nao_confiaveis>`, e a validação das 5 seções limita o que uma instrução plantada consegue mudar no prompt final.

## Roteiro do teste manual

Com o app empacotado (`Scripts/build-app.sh`), o WhatsApp conectado e a chave da Anthropic no Keychain.

1. **Projeto com repositório.** Em Proxima → Projetos, edite (ou crie) um projeto, ponha você mesmo (ou uma conversa de teste) em "Pessoas" e escolha a pasta de um repositório real em "Escolher pasta…". Deixe a stack em branco e salve: o cartão volta e, reabrindo, a stack aparece detectada. Uma pasta que não existe mostra "A pasta “…” não existe." e não salva.
2. **Mensagem real → tarefa no projeto.** De outra conta, numa conversa escutada que pertence ao projeto, mande um pedido de código ("consegue trocar o texto do botão de comprar da home pra ‘Finalizar pedido’?"). Em Tarefas, a tarefa aparece no projeto com `</> código` e, logo depois, "◌ gerando prompt…" pulsando (parado com Reduzir movimento ligado em Ajustes → Acessibilidade).
3. **Prompt.** Quando vira "● prompt pronto", abra a tarefa: origem "criada por Proxima → Kepler → prompt por Galileo", andamento em "Prompt pronto", as 5 seções na ordem, o contexto usado com repositório, CLAUDE.md (se o projeto tiver) e stack. No Log, as três decisões aparecem.
4. **Caixa geral e duplicata.** Mande um pedido de alguém que não está em nenhum projeto: cai na Caixa geral. Mande o mesmo pedido do passo 2 de novo: a tarefa repetida some e o Log mostra o Kepler com "ignorado" e o motivo.
5. **Lacuna.** Se o prompt tiver lacuna, responda por uma pílula e outra por "Outra resposta…": o marcador ⟨…⟩ some do texto e a versão sobe (v2, v3). Edite o texto, clique fora: a versão sobe de novo. "Gerar de novo" volta a "◌ gerando prompt…" e traz uma versão nova que usa as respostas.
6. **Copiar.** Sem nada selecionado, ⌘C e cole num editor: vem o prompt inteiro. Selecione um trecho no editor e ⌘C: vem só o trecho.
7. **Terminal.** Com "Começar em modo plano" ligado, clique em "Abrir no Claude Code": o Terminal abre na pasta do repositório (confira com `pwd`) e o `claude` começa em modo plano com o prompt carregado; a tarefa passa a "Em implementação". Desligue o modo plano numa outra tarefa e repita: o `claude` abre sem o modo plano. Confira que `~/Library/Application Support/Orbita/handoff/` fica vazio depois que o `claude` começa.
8. **`claude` fora do PATH.** Se o Terminal disser que o comando `claude` não foi encontrado, o script mostra o aviso e para; o prompt continua na tarefa para copiar. Corrija o PATH no `~/.zprofile` (o script roda no shell de login) e tente de novo.
9. **Sem repositório.** Num projeto sem pasta, o botão "Abrir no Claude Code" fica desligado com "Configure o repositório do projeto “…”"; "Configurar projeto …" abre a folha, e depois de salvar o botão liga.
