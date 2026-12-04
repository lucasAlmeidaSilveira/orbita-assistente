# Fase 8 — Acesso pelo Claude Code

## Objetivo
Na tela Modelos, escolher como o Órbita chega aos modelos da Anthropic: pela chave de API (como hoje) ou pelo Claude Code já logado no Mac, usando o plano dele (Pro/Max). A escolha vale para todos os agentes e para o Lume, muda sem reiniciar nada e não mexe nos manifestos: eles continuam com `provider: anthropic` e o mesmo id de modelo.

## Como funciona
- Com "Claude Code" escolhido, o Helper roda o `claude` instalado em modo não interativo (`claude -p`), um processo por chamada de modelo. Quem fala com a Anthropic é o próprio Claude Code, com o login dele; o Órbita só entrega o pedido e lê o resultado em JSON.
- O Órbita nunca lê, copia, guarda ou repassa a credencial do Claude Code. Ler o token (Keychain ou `~/.claude/.credentials.json`) e chamar a API Messages com ele é proibido: os termos não deixam um app "coletar, guardar ou intermediar" credenciais do Claude.ai, e há relatos de a API recusar esse token fora do Claude Code. O leitor de credencial da fase 7 serve só para ler os limites, nunca para chamar modelo.
- É uso pessoal. A Anthropic não permite que um app ofereça o login do Claude.ai aos usuários dele: se o Órbita um dia for distribuído, essa opção sai.
- Pelo plano, as chamadas dos agentes saem da mesma cota do seu uso do Claude Code (sessão de 5 h e semanal). A tela avisa isso, e as proteções das fases 6 e 7 valem aqui.
- O texto das mensagens não é confiável, então o `claude` roda sem nenhuma ferramenta: uma mensagem que tente mandar o modelo agir não tem com o que agir.
- Sem o `agent-bridge`: o Agent SDK também roda o binário do Claude Code, mas pede o Node e um sidecar a mais, e a documentação dele pede chave de API. Chamar o `claude` direto do Swift é mais leve.

Fontes lidas em 02/12/2026: `code.claude.com/docs/en/legal-and-compliance` (Authentication and credential use), `headless`, `cli-reference`, `authentication` (Authentication precedence) e o artigo 15036540 do `support.claude.com` (o `claude -p` consome os limites do plano).

## Ler antes
`CLAUDE.md`, `docs/ARCHITECTURE.md` (Provedores de LLM e sidecars; Persistência, segurança e testes), `docs/CONTRACTS.md` seções 1 (`ModelRef`) e 7 (Modelos e chaves de API), `docs/AGENTS.md` (dados não confiáveis), o código de `Sources/OrbitaProviders` (`LLMProvider`, `AnthropicProvider`, `SecretStore`), `Sources/OrbitaRuntime/ClaudeCodeHandoff.swift` (`SystemTerminal`) e `Sources/Orbita/Screens/ModelsScreen.swift`, e a saída de `claude --help` e `claude auth status --help` da versão instalada.

## Depende de
- Fase 4: o Lume, a prévia e o teste no histórico também chamam o modelo.
- Fase 6, item 4 (orçamento por agente): sem ele, um agente em laço pode gastar a semana inteira do plano e travar o seu uso do Claude Code.
- Fase 7 (limites do plano): mostra quanto do plano já foi e dá a leitura para a decisão em aberto 2.

Só a fase 4 é obrigatória para o código. Puxar esta fase para antes da 6 pede resposta à decisão em aberto 5.

## Escopo
1. **Escolha do acesso.** `AnthropicAccess` em `OrbitaCore` (`apiKey`, `claudeCode`), gravado na tabela `settings` do Helper. Padrão `apiKey`: quem já tem chave não vê mudança. Trocar não apaga a chave salva (dá para voltar) e vale a partir da próxima chamada; a decisão em andamento termina no acesso antigo.
2. **`ClaudeCodeProvider` em `OrbitaProviders`.** Implementa `LLMProvider` com `id == .anthropic`. O runtime resolve `.anthropic` para este adaptador ou para o `AnthropicProvider` conforme o acesso escolhido; nenhum outro código sabe qual dos dois respondeu. Cada `complete` roda o `claude` assim:
   - **Argumentos fixos**, montados num lugar só e testados: `-p`, `--output-format json`, `--json-schema <schema>`, `--model <ModelRef.model>`, `--effort` com o esforço do pedido, `--system-prompt-file <arquivo>`, `--tools ""`, `--strict-mcp-config` (sem `--mcp-config`), `--disallowedTools "mcp__*"`, `--disable-slash-commands`, `--safe-mode` (sem `CLAUDE.md`, hooks, skills e plugins do usuário), `--no-session-persistence`, `--permission-mode dontAsk` e `--max-turns 1`, o mínimo que a saída estruturada aceita (medido na etapa 0). `--bare` não serve: nele o Claude Code não lê o login do plano.
   - **Pedido pela entrada padrão**, nunca na linha de comando: argumentos aparecem no `ps` para qualquer processo do usuário e têm limite de tamanho. Se a versão instalada exigir um argumento de prompt, ele é uma frase fixa ("Responda ao pedido da entrada padrão."), nunca texto vindo de mensagem.
   - **Prompt de sistema** num arquivo `0600` dentro de `~/Library/Application Support/Orbita/claude-code/` (`0700`), apagado quando o processo termina. Sobra com mais de um dia sai quando o Helper sobe, como no `handoff` da fase 3.
   - **Pasta de trabalho**: essa mesma pasta, vazia, para nenhum `CLAUDE.md` ou configuração de projeto entrar.
   - **Ambiente montado do zero**: `HOME`, `USER`, `PATH` mínimo, `LANG`, `TMPDIR`, `CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1` e `DISABLE_AUTOUPDATER=1`. A etapa 0 mostrou que sem `USER` o `claude` não acha o próprio login. Nunca `ANTHROPIC_API_KEY`, `ANTHROPIC_AUTH_TOKEN`, `CLAUDE_CODE_OAUTH_TOKEN`, `ANTHROPIC_BASE_URL`, `ANTHROPIC_PROFILE` nem `CLAUDE_CODE_USE_BEDROCK`/`_VERTEX`/`_FOUNDRY`. Com uma chave no ambiente, o `claude -p` usa a chave sem perguntar e a conta vai para ela em vez do plano.
   - **Limite de tokens**: `maxTokens` do pedido vira `CLAUDE_CODE_MAX_OUTPUT_TOKENS`, que a etapa 0 confirmou valer no `-p`. Com o teto estourado, o Claude Code tenta de novo sozinho antes de desistir, e as rodadas contam no orçamento.
   - **Resultado**: vem do JSON da saída padrão, não só do código de saída, porque falha dentro da rodada (login ausente, por exemplo) sai como resultado. `structured_output` passa pelo mesmo `OrbitaJSON.decode` do `AnthropicProvider`, sem conserto. Faltar `structured_output` (numa recusa, por exemplo) é erro. Os tokens de `usage` vão para `Completion`. `total_cost_usd` é estimativa e não entra em nada.
   - **Tempo-limite** por chamada: 120 s, e 180 s para o Lume (decisão 4). Cancelar a `Task` encerra o processo pelo PID (SIGTERM e, 3 s depois, SIGKILL), nunca pelo nome.
   - **No máximo 2 processos `claude` ao mesmo tempo** no Helper; o resto espera na fila. A prévia ao vivo (hoje 4 por vez) e o teste no histórico (até 20 chamadas) passam por essa fila.
   - `stream` não tem uso hoje e responde `unavailable`. `searchWeb` falha sem rodar nada, e o Lume usa a lista de partida (decisão 1).
3. **Erros.** `ProviderError` ganha os casos do Claude Code, com texto em pt-BR: não instalado (ou caminho que sumiu), sem login ou login vencido, plano esgotado (com a hora de volta, se o Claude Code disser) e modelo fora do plano. Continuam transitórios só os de rede e 5xx que o Claude Code repassar. Plano esgotado não é transitório: o agente fica `failing` com o texto "Limite do plano do Claude Code até 15:00" e não chama o modelo de novo antes dessa hora. Os eventos que chegam nesse tempo são contados sem virar decisão, e a volta registra quantos foram (decisão 2).
4. **Estado da conexão.** O Helper acha o `claude` assim: primeiro o caminho gravado em `settings`; na primeira vez, procura em `~/.local/bin`, `/opt/homebrew/bin`, `/usr/local/bin` e `~/.claude/local` e, por último, pergunta ao shell de login (`$SHELL -lc 'command -v claude'`), porque o Helper sobe pelo launchd sem o `PATH` do Terminal. Depois roda `claude --version` e `claude auth status --json` (sai com 0 se há login e 1 se não há), com o mesmo ambiente e a mesma pasta das chamadas, e guarda: se está instalado, a versão, se há login, `authMethod`, `subscriptionType` e `loginExpiresAt`. E-mail e organização não são guardados nem vão para a interface. A leitura se repete quando o Helper sobe, quando Modelos abre e depois de um erro de login. Não há leitura periódica.
   - Se `authMethod` não for `claude.ai` (`api_key`, `api_key_helper`, `oauth_token`, `third_party`), o Claude Code está entrando por outra credencial e as chamadas seriam cobradas nela, não no plano. A tela mostra isso, e o acesso só fica pronto depois de você confirmar.
5. **Contrato XPC (`CONTRACTS.md` seção 7).**
   - `ProviderStatus` ganha o acesso escolhido e se ele está pronto.
   - O estado do Claude Code vai num tipo próprio, `ClaudeCodeStatus`: instalado, versão, logado, método, plano, vencimento do login e último erro.
   - Pedidos novos: `setAnthropicAccess(AnthropicAccess)`, `refreshClaudeCode` (lê o estado de novo) e `claudeCodeLogin`. Este abre o Terminal com `claude auth login` pelo `SystemTerminal` da fase 3. O login acontece no próprio Claude Code, e o Órbita só lê o estado depois.
   - Tudo o que hoje pergunta "há chave?" passa a perguntar "o acesso escolhido está pronto?": os modelos oferecidos ao Lume, o `providerStatus` e a limpeza da falha guardada dos agentes.
6. **Tela Modelos.** O cartão Anthropic ganha um seletor de duas opções, "Chave de API" e "Claude Code".
   - Em "Chave de API", o campo de hoje.
   - Em "Claude Code":
     - o estado em texto: não instalado · sem login · login vencido · conectado, plano Max · entrando com chave de API;
     - a versão instalada;
     - os botões "Entrar no Claude Code" (abre o Terminal) e "Verificar de novo";
     - o aviso de que as chamadas dos agentes contam no mesmo limite do seu uso do Claude Code.
   - Um agente que falha por causa do acesso mostra o mesmo texto no inspetor.
   - Visual com os tokens de `DESIGN.md`, no padrão da tela atual (não há `.dc.html` de Modelos).
7. **Testes.** Com um `claude` falso (script dos testes que confere os argumentos, lê a entrada e devolve fixtures), sem rede e sem gastar o plano, cobrir:
   - os resultados do `claude`: sucesso com `structured_output`, saída fora do schema, resposta sem `structured_output`;
   - o estado do acesso: sem login, login vencido, plano esgotado, modelo fora do plano, não instalado;
   - o processo: tempo esgotado, cancelamento que encerra o processo, no máximo 2 ao mesmo tempo;
   - a troca de acesso entre duas chamadas sem reiniciar;
   - o que o processo recebe: ambiente sem as variáveis de chave, texto das mensagens fora dos argumentos, argumentos sempre com `--tools ""`, `--no-session-persistence` e `--safe-mode`.

## Etapa 0 (antes de escrever o adaptador)
Rodar à mão o `claude` instalado, com um pedido pequeno no Haiku (gasta um pouco do plano), e registrar no plano:
- o JSON exato do resultado em sucesso, recusa e sem login;
- se o pedido pode ir só pela entrada padrão;
- o `--max-turns` mínimo com `--json-schema`;
- se `--safe-mode` tira mesmo o `CLAUDE.md` do usuário e os hooks;
- se `CLAUDE_CODE_MAX_OUTPUT_TOKENS` vale no `-p`;
- quantos tokens o Claude Code põe a mais por chamada;
- o tempo de subida e a memória de um processo.

Se algo contrariar o escopo, parar e perguntar.

## Fora de escopo
- Ler, copiar, renovar ou gravar a credencial do Claude Code, ou chamar a API com o token dele.
- `claude setup-token` e `CLAUDE_CODE_OAUTH_TOKEN`: o token de um ano seria uma credencial do Claude.ai guardada pelo Órbita, o que os termos não permitem.
- Ferramentas do Claude Code (Bash, arquivos, web, MCP) nas chamadas dos agentes.
- Acesso por assinatura para OpenAI ou provedor local: continuam por chave ou HTTP.
- Distribuir o app com essa opção.

## Herdado da fase 7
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

## Decisões em aberto (responder antes de implementar)
Respondidas em 04/12/2026, na seção Decisões de `fase-8-plano.md`, com a etapa 0 já rodada. Em resumo:
- busca de nomes pela lista de partida;
- com o plano esgotado, parar até a volta, como o orçamento do dia;
- uma escolha só para o app;
- 2 processos, com 120 s (180 s no Lume);
- o roadmap não muda: as fases 6 e 7 estão feitas;
- a etapa 0 mudou o ambiente: sem `USER` o `claude` não acha o login, e entram também `CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1` e `DISABLE_AUTOUPDATER=1`.

1. **Busca de nomes de planetas.** No modo Claude Code não há a ferramenta de busca da API. Proposta: o Lume usa a lista de partida e avisa, como já faz sem rede. Nesse modo deixa de valer o critério da fase 4 "outro nome, mais ligado a música". Alternativas: ligar só o `WebSearch` do Claude Code nessa chamada e conferir em código que cada fonte é de um domínio permitido (pede `stream-json` para ver as fontes); ou usar a chave de API só para a busca, se houver uma.
2. **Plano esgotado.** Proposta: o agente para e avisa até a hora de volta; os eventos que chegarem nesse tempo viram falha no log, como hoje com erro de provedor. Alternativa: cair para a chave de API, se houver uma, com aviso. Com a fase 7 dá também para pausar os agentes antes, num limiar do plano (ex.: 90% da sessão).
3. **Escolha única ou por agente.** Proposta: uma só para o app. Por agente (Proxima na chave, Lume no plano) pede um campo a mais no manifesto ou uma tabela à parte.
4. **Concorrência e tempo-limite.** Proposta: 2 processos e 120 s (180 s para o Lume), revistos com os números da etapa 0.
5. **Posição no roadmap.** A fase ficou depois da 6 e da 7 por causa do orçamento e da leitura dos limites. Se vier antes, decidir que proteção mínima entra junto (ex.: teto de chamadas por hora no modo Claude Code).

## Critérios de aceite
- Com "Claude Code" escolhido, logado no plano e sem chave de API no Keychain, o Proxima decide uma mensagem, o Lume conversa e o teste no histórico roda.
- Trocar entre chave e Claude Code vale na próxima chamada, sem reiniciar o app ou o Helper (teste).
- Nenhum caminho de código lê a credencial do Claude Code para chamar modelo, e o processo filho nunca recebe variável de chave (testes).
- A chamada roda sem ferramentas, sem MCP, sem hooks e sem `CLAUDE.md`, e não grava sessão: depois de uma decisão, nada novo em `~/.claude/projects` (teste dos argumentos e conferência manual). Isso protege a retenção: uma mensagem do WhatsApp não pode sobrar numa sessão do Claude Code depois de sair do Órbita.
- O texto das mensagens nunca aparece nos argumentos do processo (teste).
- Não instalado, sem login, login vencido, entrando com chave de API e plano esgotado viram, cada um, um estado com texto em Modelos e no agente (testes).
- Com o plano esgotado, nenhuma chamada nova sai antes da hora de volta (teste com relógio controlado).
- Cancelar uma decisão ou fechar o Helper encerra os processos `claude` dele, sem deixar nenhum para trás (teste).

## Verificação
- `swift build && Scripts/test.sh`.
- `Scripts/run.sh`; em Modelos, trocar para Claude Code e conferir o estado; testar um rascunho no histórico.
- Listar `~/.claude/projects` antes e depois de uma decisão.
- Registrar no relatório, comparando com a chave de API: tempo médio por chamada, memória do Helper com 2 processos `claude` e tokens que o Claude Code põe a mais por chamada.

## Prompt sugerido (sessão nova, modo plano)
> Leia `docs/phases/fase-8.md` e os arquivos citados em "Ler antes". Confirme comigo as decisões em aberto, rode a etapa 0 e proponha um plano em etapas pequenas em `docs/phases/fase-8-plano.md`.
