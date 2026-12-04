# Fase 8 — plano de implementação

## Situação (04/12/2026)

Fase 8 feita em código: as etapas 1 a 8, cada uma com commit. As decisões em aberto foram respondidas e a etapa 0 rodou em 04/12/2026. Ficam para o seu ok, porque gastam um pouco do plano ou da chave, a medição com o `claude` de verdade no app empacotado e a comparação com a chave. O roteiro do teste manual fica para o fim de todas as fases.

| Etapa | Estado |
| --- | --- |
| 1. Domínio, erros e contrato | Feita (04/12/2026) |
| 2. A chamada e o resultado | Feita (04/12/2026) |
| 3. O processo | Feita (04/12/2026) |
| 4. Plano esgotado | Feita (04/12/2026) |
| 5. Achar o `claude` e ler o estado | Feita (04/12/2026) |
| 6. A escolha no runtime | Feita (04/12/2026) |
| 7. Tela Modelos | Feita (04/12/2026) |
| 8. Fechar | Feita (04/12/2026), menos a medição com o `claude` de verdade, que espera o seu ok |

## Decisões (04/12/2026)

| Decisão | Resposta |
| --- | --- |
| 1. Busca de nomes de planetas | Lista de partida, como a spec propõe. No modo Claude Code o Lume não busca na web: usa a lista de partida e avisa, como já faz sem rede, e nada sai da chave. Nesse modo deixa de valer o critério da fase 4 "outro nome, mais ligado a música" |
| 2. Plano esgotado | Parar até a volta, como o orçamento do dia. Nenhuma chamada pelo Claude Code sai antes da hora de volta, de ninguém: agentes, Lume, prévia e teste. No agente, o 1º evento vira falha com o motivo ("Limite do plano do Claude Code até 15:00") e deixa o agente `failing`; os seguintes são contados, sem gravar. Na volta, o log ganha "37 eventos ficaram sem decisão enquanto o plano do Claude Code estava esgotado." |
| 3. Escolha única ou por agente | Uma só para o app. O objetivo da fase já diz que a escolha vale para todos os agentes e para o Lume e não mexe nos manifestos |
| 4. Concorrência e tempo-limite | 2 processos `claude` por vez; 120 s por chamada e 180 s no Lume |
| 5. Posição no roadmap | Sem efeito: as fases 6 (orçamento) e 7 (limites) estão feitas |
| Ambiente do processo (a etapa 0 contrariou a spec) | `HOME`, `USER`, `PATH` mínimo, `LANG`, `TMPDIR`, `CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1` e `DISABLE_AUTOUPDATER=1`. Sem `USER`, o `claude` não acha o próprio login. As duas variáveis tiram das chamadas do Órbita a telemetria, a sincronização de plugins e a atualização do Claude Code. As variáveis de chave continuam proibidas |

## Etapa 0 (04/12/2026)

Rodei à mão o `claude` 2.1.336 (`~/.local/bin/claude`, binário nativo de 410 MB) na pasta de trabalho prevista, com o ambiente montado do zero e um pedido mínimo no Haiku: SYSTEM de uma linha, entrada de duas e um schema de dois campos.
- Foram 8 processos pagos e 5 sem custo (sem login, modelo inexistente e três `auth status`): 16.730 tokens, US$ 0,002 pelo preço de tabela (estimativa do próprio `claude`).
- Para o "sem login" usei um `CLAUDE_CONFIG_DIR` vazio, sem tocar no seu login.
- A pasta de teste foi apagada depois.

| Pergunta | Resultado |
| --- | --- |
| O pedido vai só pela entrada padrão? | Sim. Sem argumento de prompt, o `-p` lê a entrada padrão inteira |
| `--max-turns` mínimo com `--json-schema` | 1. O resultado diz `num_turns: 2` (a chamada da ferramenta `StructuredOutput` e a resposta dela), mas 1 basta |
| Flags da spec | Todas existem. `--system-prompt-file` e `--max-turns` funcionam, embora não apareçam no `--help` desta versão |
| Ambiente | Só com `HOME`, `PATH`, `LANG` e `TMPDIR`: `loggedIn: false`, `authMethod: none`. Com `USER`: logado, `claude.ai`, plano `max` |
| `--safe-mode` tira o `CLAUDE.md`? | Sim. Sem a flag, o modelo viu o seu `~/.claude/CLAUDE.md` (disse que o contexto citava "graphify") e o prompt subiu de 1.274 para 2.028 tokens. Com ela, não viu |
| E os hooks? | Também. Dois hooks de teste, passados por `--settings` sem mexer na sua configuração, rodaram sem a flag e não rodaram com ela. A sua configuração não tem hooks |
| O que sobra com todas as flags | O `init` lista só a ferramenta `StructuredOutput`, nenhum servidor MCP (nem os conectores do claude.ai), nenhuma skill nem comando, e `apiKeySource: none`. Continuam listados o plugin `clangd-lsp` e os plugins internos do Claude Code, sem ferramenta nenhuma |
| Sessão e retenção | Nada novo em `~/.claude/projects`, e o `history.jsonl` ficou igual. Um marcador único posto no SYSTEM e na entrada não aparece em nenhum arquivo de `~/.claude`, de `~/.claude.json` nem do `TMPDIR`: só no arquivo do SYSTEM, que o adaptador apaga. O Claude Code mexe nos próprios caches (catálogo de modelos, plugins e skills sincronizados), sem o texto |
| `CLAUDE_CODE_MAX_OUTPUT_TOKENS` vale no `-p`? | Vale. Com 64, veio `api_error: "max_output_tokens"`. Mas o Claude Code tentou de novo sozinho antes de desistir (4 rodadas, 5.820 tokens), e o `--max-turns 1` não segura isso |
| Tokens a mais por chamada | ~1.100. O pedido mínimo (uns 150 tokens nossos, com o schema) deu 1.274 de entrada: são a identidade do Claude Code e a ferramenta `StructuredOutput`. Ele grava no cache de 1 h, e da segunda chamada parecida em diante 1.272 vêm do cache. Na saída, 150 a 200 tokens, dos quais 67 a 118 de raciocínio, mesmo com `--effort low` |
| Tempo | 2,6 a 4,6 s por processo (média 3,2 s); com as duas variáveis, 1,7 e 2,0 s. O pedido sai 165 a 418 ms depois de o processo subir, ou 24 a 29 ms com as variáveis |
| Memória | ~165 MB de pico por processo (`peak memory footprint`; ~250 MB residentes), ~150 MB com as variáveis. Só enquanto ele roda |
| Modelos do plano | O catálogo de modelos que o Claude Code guarda para a sua conta lista Haiku 5.5, Sonnet 5.5 e Fable 5.2, os três do Órbita, com os mesmos ids. Não chamei Sonnet nem Fable |
| Recusa | Não reproduzi: só um pedido nocivo provoca. Vale a regra da spec: sem `structured_output`, é erro |
| Plano esgotado, login vencido e modelo fora do plano | Não dá para provocar sem estragar o seu uso. O resultado tem um campo tipado, `api_error`, lido no binário (é marcado "@internal", e o texto fica de reserva). `usage_limit_reached` traz `api_error_params.rate_limit_info`, com `resetsAt` em segundos Unix e o tipo do limite (`five_hour`, `seven_day`, `seven_day_opus`, `seven_day_sonnet`…). `token_revoked` é o login revogado e `model_requires_usage_credits`, o modelo fora do plano |
| `stream-json` ajuda? | Traz, antes da resposta, o `init` e um `rate_limit_event` com o uso da sessão e da semana (58% e 66% na hora), mesmo sem erro. O `json` basta: o resultado já leva `api_error` e o `rate_limit_info` quando o plano acaba |

O resultado em JSON (só os campos que o adaptador lê; o resto vem junto e é ignorado):

```text
sucesso, saída 0:
{"type":"result","subtype":"success","is_error":false,"terminal_reason":"completed","stop_reason":"tool_use","num_turns":2,"duration_ms":3717,"api_error_status":null,"result":"{\"resposta\":\"ok\",\"viu_graphify\":false}","structured_output":{"resposta":"ok","viu_graphify":false},"usage":{"input_tokens":2,"cache_creation_input_tokens":376,"cache_read_input_tokens":896,"output_tokens":194},"modelUsage":{"claude-haiku-5-5":{"inputTokens":2,"outputTokens":194,"cacheReadInputTokens":896,"cacheCreationInputTokens":376}},"credential_expires_at":"2026-12-21T18:18:32.825Z"}

sem login, saída 1 (o subtype continua "success"):
{"type":"result","subtype":"success","is_error":true,"terminal_reason":"api_error","stop_reason":"stop_sequence","num_turns":1,"duration_ms":46,"api_error":"no_credential","api_error_status":null,"result":"Not logged in · Please run /login","usage":{"input_tokens":0,"cache_creation_input_tokens":0,"cache_read_input_tokens":0,"output_tokens":0},"modelUsage":{}}

modelo inexistente, saída 1 (no stderr: [claude-code:unrecognized_model]):
{"type":"result","subtype":"success","is_error":true,"terminal_reason":"api_error","stop_reason":"stop_sequence","num_turns":1,"duration_ms":784,"api_error_status":404,"api_error_type":"not_found_error","result":"There's an issue with the selected model (claude-modelo-inexistente-9). It may not exist or you may not have access to it. Run --model to pick a different model.","usage":{"input_tokens":0,"cache_creation_input_tokens":0,"cache_read_input_tokens":0,"output_tokens":0},"modelUsage":{},"credential_expires_at":"2026-12-21T18:18:32.825Z"}

teto de saída (CLAUDE_CODE_MAX_OUTPUT_TOKENS=64), saída 1:
{"type":"result","subtype":"success","is_error":true,"terminal_reason":"api_error","stop_reason":"stop_sequence","num_turns":4,"duration_ms":6903,"api_error":"max_output_tokens","api_error_status":null,"result":"API Error: Claude's response exceeded the 64 output token maximum. To configure this behavior, set the CLAUDE_CODE_MAX_OUTPUT_TOKENS environment variable.","usage":{"input_tokens":8,"cache_creation_input_tokens":2649,"cache_read_input_tokens":2907,"output_tokens":256},"modelUsage":{"claude-haiku-5-5":{"inputTokens":8,"outputTokens":256,"cacheReadInputTokens":2907,"cacheCreationInputTokens":2649}},"credential_expires_at":"2026-12-21T18:18:32.825Z"}
```

`claude auth status --json` sai com 0 com login e com 1 sem. Traz `loggedIn`, `authMethod` (`claude.ai`), `apiProvider` (`firstParty`), `loginExpiresAt`, `subscriptionType` (`max`) e `planTier` (`max_5x`), além de e-mail, organização e caminhos, que o Órbita não guarda nem mostra. Sem login: `loggedIn: false`, `authMethod: "none"`, `loginExpiresAt: null`.

## O que o código de hoje faz e o que isso muda no plano

- O runtime guarda um provedor por `ProviderID` e entrega o de `.anthropic` a cada `AgentRunner`, à prévia, ao teste e ao Lume (`providers[...]`). Um provedor-roteador com `id == .anthropic`, que olha o acesso a cada chamada, troca o caminho sem tocar em nenhum desses lugares e sem reiniciar nada. A chamada em andamento termina no acesso em que começou.
- "Há adaptador?" (`providers[...] != nil`) aparece em seis lugares e continua certo: o roteador sempre existe. "Há chave?" (`keyring.hasKey`) aparece em três: a lista de modelos do Lume, o `providerStatus` e a limpeza da falha no `setProviderKey`. Esses três passam a perguntar se o acesso escolhido está pronto.
- Toda chamada passa pelo `MeteredProvider`, que conta os tokens que a resposta diz. O `claude` dá os mesmos quatro números (`usage`), então o orçamento por agente continua valendo sem mudança. O custo em dólar que Modelos mostra é estimativa por tabela, e pelo plano não há custo por token: a nota da tela muda.
- O `AgentRunner` já tem o padrão do orçamento esgotado: o primeiro evento vai ao log com o motivo, os seguintes são contados e a volta registra quantos ficaram de fora. O plano esgotado reusa esse padrão.
- A busca de nomes (`PlanetNameSearch`) chama `searchWeb` e já trata `unavailable`: o Lume usa a lista de partida e avisa. Pelo Claude Code, o roteador responde `unavailable` com o motivo.
- A prévia roda 4 chamadas por vez, e o teste no histórico, até 20. Pelo Claude Code, passam pela fila de 2.
- O `AnthropicProvider` repete o erro transitório (`isTransient`). O `claude` já repete sozinho os erros da API, então o adaptador novo não repete: seriam duas camadas de novas tentativas.
- O `SystemTerminal` da fase 3 abre um `.command` no Terminal a partir do Helper. Serve para o `claude auth login`.
- `OrbitaDesign` já tem o `SegmentedControl` (uma parada de foco, ← → e Espaço), que vira o seletor do acesso.
- O bridge e o `security` rodam pelo `Process` da Foundation. Os processos do `claude` precisam de três coisas: o PID para cancelar, um registro para o Helper encerrar todos quando para, e ficar no grupo de processos do Helper, para o launchd encerrá-los se o Helper morrer. Confiro na etapa 3 se o `Process` cria um grupo novo. Se criar, uso `posix_spawn` sem grupo novo.
- A falha que o agente mostra (`failing`) é o texto do erro, e o inspetor e Modelos já o exibem: basta o `ProviderError` ter os textos em pt-BR.

## Decisões onde a spec é omissa (sigo assim se você não disser o contrário)

1. **Tipos e lugares.**
   - `OrbitaCore`: `AnthropicAccess` (`apiKey`, `claudeCode`), `ClaudeCodeStatus`, os prazos (`ClaudeCodeTimeouts`) e os campos novos de `ProviderStatus`. O `ClaudeCodeStatus` vai dentro do `ProviderStatus` da Anthropic (etapa 1): a tela Modelos tem uma fonte só para o acesso, o "pronto" e o estado do Claude Code.
   - `OrbitaProviders`: o `ClaudeCodeProvider` e, ao lado dele, a montagem da chamada (argumentos e ambiente num lugar só), a leitura do resultado, o processo, a fila de 2, o localizador e a leitura do estado. E o roteador `AnthropicAccessProvider`, que escolhe entre o `AnthropicProvider` e o `ClaudeCodeProvider` a cada chamada.
   - `OrbitaRuntime`: a escolha em `settings`, os pedidos, o plano esgotado nos agentes e a montagem no Helper.
2. **Esforço.** `CompletionRequest.effort` vira `--effort low|medium|high`, como o `output_config.effort` da API: decisão em `low`, Lume em `medium`, ou o que você escolheu em Modelos. Sem isso, toda chamada sairia no esforço padrão do Claude Code.
3. **O resto do pedido.**
   - O arquivo do SYSTEM leva o `fullSystem`, com a condição da trajetória no fim.
   - `cachesSystem` é ignorado: o Claude Code grava no cache sozinho (1 h).
   - `--model` recebe o id do manifesto (`claude-haiku-5-5`).
   - `--output-format json`, como na spec.
4. **Prazo do Lume.** `CompletionRequest` ganha um `timeout` opcional. O Lume pede 180 s; o resto usa os 120 s do adaptador. O `AnthropicProvider` continua com os 300 s dele.
5. **Erros.** Vale o `api_error` primeiro; sem ele, o código HTTP e o texto.

   | O que o `claude` diz | `ProviderError` | Texto |
   | --- | --- | --- |
   | o executável não existe ou não roda | `claudeCodeMissing` | "O Claude Code não está instalado neste Mac. Instale e toque em Verificar de novo, em Modelos." |
   | `no_credential` | `claudeCodeSignedOut` | "O Claude Code está sem login. Entre em Modelos › Entrar no Claude Code." |
   | `token_revoked`, `stored_login_refused`, 401 ou "OAuth session expired" | `claudeCodeLoginExpired` | "O login do Claude Code venceu. Entre de novo em Modelos." |
   | `usage_limit_reached` | `planExhausted(resetsAt:)` | "Limite do plano do Claude Code até 15:00" (ou "até amanhã às 09:00", "até terça às 09:00", "até 11/12 às 09:00", como o `DayLabel`; sem hora, "Limite do plano do Claude Code atingido") |
   | 429 sem `usage_limit_reached` | `planExhausted(resetsAt: nil)` | o de cima, sem hora: bloqueia 15 minutos em vez de insistir. Assim, transitórios ficam só a rede e o 5xx, como a spec pede |
   | `model_requires_usage_credits`, ou 404 com "issue with the selected model" | `modelNotInPlan(model)` | "O Fable 5.2 não está no seu plano do Claude Code. Troque o modelo em Modelos." |
   | `claude_code_version_too_old` | `claudeCodeOutdated` | "Atualize o Claude Code (claude update) e tente de novo." |
   | outro método de login ainda não aceito (decisão 7; o roteador recusa antes de subir o processo) | `claudeCodeOtherCredential` | "O Claude Code está entrando por outra credencial, não pelo plano. Confirme em Modelos para usar assim mesmo." |
   | `max_output_tokens` | `truncated` (já existe) | o de hoje |
   | `safety_monitor_blocked` | `refused` (já existe) | o de hoje |
   | `connection_failed`, `request_timeout`, `stream_idle_timeout`, `no_response`, `network_edge_blocked` | `network` (já existe; transitório) | o de hoje |
   | 5xx e 529 | `http` (já existe; transitório) | o de hoje |
   | passou do prazo | `claudeCodeTimeout(seconds)` | "O Claude Code não respondeu em 120 s." |
   | resposta sem `structured_output`, ou que não decodifica | `invalidOutput` (já existe) | o de hoje, sem conserto |
   | saída que não é o JSON do resultado | `invalidOutput` | "a resposta do Claude Code veio fora do formato esperado" |
   | erro sem código e de um tipo desconhecido (um `api_error` novo, `error_max_turns`) | `claudeCodeFailed(texto)` (etapa 2) | "O Claude Code falhou: " e a primeira linha da mensagem dele, com até 200 caracteres |
   | o `claude` recusa um argumento fixo (`error: unknown option '…'` na saída de erro, saída 1 e nada na padrão: medido na etapa 3) | `claudeCodeOutdated` (etapa 3) | "Atualize o Claude Code (claude update) e tente de novo." |
   | o processo sai sem resposta, com código diferente de 0 ou por um sinal | `claudeCodeFailed` (etapa 3) | "O Claude Code falhou: o processo saiu com o código 3, sem resposta" |
   | a saída padrão passa de 10 MB | `invalidOutput` (etapa 3) | "a resposta do Claude Code passou do tamanho máximo" |

   - O `stderr` é lido e descartado. Nunca vai ao log, porque pode repetir o pedido.
   - O consumo de uma resposta que terminou em erro entra no orçamento, como no `AnthropicProvider`.
   - Um erro de login faz o Helper ler o estado de novo.
6. **Quando o estado é lido.**
   - Quando o Helper sobe, só se "Claude Code" estiver escolhido.
   - Ao abrir Modelos com o Claude Code escolhido e ao trocar para ele.
   - Em "Verificar de novo" e depois de um erro de login.

   A spec manda ler sempre que o Helper sobe. Com a chave escolhida, seriam dois processos de ~150 MB a cada login, para nada.
7. **Outro método de login.** Com `authMethod` diferente de `claude.ai`, Modelos mostra "Entrando com chave de API: as chamadas seriam cobradas nela, não no plano" e o botão "Usar assim mesmo". O botão manda um pedido novo, `confirmClaudeCodeAuth`, que grava o método aceito em `settings`. Se o método mudar de novo, o acesso só fica pronto depois de outro clique. Até lá nenhuma chamada sai, com o erro `claudeCodeOtherCredential`.
8. **`settings`.** Ficam `anthropic.access` (`apiKey` por padrão), `claudeCode.path` e `claudeCode.acceptedAuthMethod`. O estado lido fica só em memória.
9. **O processo.**
   - O executável é o caminho gravado, conferido antes de cada chamada. Nunca passa por um shell.
   - O pedido vai pela entrada padrão, que fecha em seguida.
   - O arquivo do SYSTEM é `<uuid>.md`, `0600`, em `claude-code/` (`0700`), e é apagado quando o processo termina. A pasta é também a de trabalho: só guarda esses arquivos de passagem, sem `CLAUDE.md` nem `.claude/`.
   - A saída padrão é lida até 10 MB. Passou disso, o processo é encerrado e a chamada vira erro.
   - Cancelar ou passar do prazo manda SIGTERM pelo PID e, 3 s depois, SIGKILL. Nunca pelo nome.
   - A fila tem 2 vagas, por ordem de chegada. Quem é cancelado enquanto espera sai da fila sem rodar.
   - Quando o Helper para (`RuntimeService.stop` e o SIGTERM do launchd), ele encerra pelo PID os processos que ainda rodam.
   - As sobras com mais de um dia saem quando o Helper sobe.
10. **Plano esgotado** (decisão 2).
    - O bloqueio fica no `ClaudeCodeProvider`. Depois de um `usage_limit_reached`, toda chamada até `resetsAt` responde `planExhausted` sem subir processo. Sem hora, o bloqueio dura 15 minutos. Nos testes, o relógio é injetado.
    - Trocar para a chave encerra o bloqueio na prática: as chamadas passam a ir pela chave.
    - No agente vale o padrão do orçamento. O primeiro evento grava a falha e deixa o agente `failing`, e os seguintes são contados sem gravar. Na hora da volta, um temporizador do runtime registra no log quantos ficaram sem decisão e tira o `failing`.
    - O Lume responde "O Lume parou até 15:00: limite do plano do Claude Code." A prévia e o teste respondem `.failure` com o mesmo texto do agente.
11. **Entrar no Claude Code.** `claudeCodeLogin` grava em `claude-code/` um `.command` de texto fixo, `exec '<caminho do claude>' auth login`, e o abre pelo `SystemTerminal`. O login acontece no Claude Code. O Órbita lê o estado de novo quando você toca em "Verificar de novo" ou abre Modelos.
12. **Busca de nomes** (decisão 1). Pelo Claude Code, o roteador responde à busca com `unavailable` e o motivo "a busca de nomes não funciona pelo Claude Code". O Lume segue com a lista de partida e avisa, e a escolha dos candidatos nem roda.
13. **Tela Modelos.**
    - O cartão Anthropic ganha o `SegmentedControl` com "Chave de API" e "Claude Code". O selo do canto segue o acesso escolhido: "● Chave no Keychain", "● Claude Code conectado", "◐ Sem login" e assim por diante.
    - Com o Claude Code, a nota dos preços diz: "Pelo Claude Code, as chamadas não custam por token: contam no limite do plano (sessão de 5 h e semanal). O custo mostrado é o que elas custariam pela chave."
    - No menu de modelo de cada agente, o aviso passa a ser o do acesso: "Falta a chave da Anthropic" ou "O Claude Code não está pronto".
    - Modelos não tem `.dc.html`: sigo o padrão da tela de hoje e comparo as capturas com ela.
14. **Testes.** O `claude` falso é um script de shell que os testes gravam numa pasta temporária. Ele grava ao lado os argumentos, o ambiente, a entrada e o PID, devolve a fixture que estiver na pasta e, se pedido, espera antes de responder. Nenhum teste chama o `claude` de verdade.

## Mudanças de contrato (`CONTRACTS.md`, no mesmo commit do código)

| Onde | Mudança |
| --- | --- |
| Seção 2, custo de uma chamada | Pelo Claude Code, o schema vai em `--json-schema`, o esforço em `--effort` e o teto em `CLAUDE_CODE_MAX_OUTPUT_TOKENS` (com as novas tentativas dele). O cache é o do Claude Code (1 h), e o custo em dólar é só referência |
| Seção 7, pedidos | `setAnthropicAccess(AnthropicAccess)`, `refreshClaudeCode` e `confirmClaudeCodeAuth`, que respondem `.providers`; `claudeCodeLogin`, que responde `.ok`. Na etapa 1, o plano previa uma resposta `.claudeCode(ClaudeCodeStatus)`; com o estado dentro do `ProviderStatus`, ela não é preciso |
| Seção 7, avisos | `providers([ProviderStatus])` quando o estado muda sem a tela pedir: uma chamada falhou por acesso ou deu certo depois de um erro de acesso |
| Seção 7, tipos | `AnthropicAccess`; `ClaudeCodeStatus` (estado, versão, método, plano, vencimento do login, se outro método foi aceito e último erro; instalado, logado e pronto saem do estado; nunca e-mail nem organização); `ProviderStatus.access`, `claudeCode` e `isReady` (calculado) |
| Seção 7, texto | "Chaves de API" vira "Chaves e acesso": o processo do `claude`, os argumentos, o ambiente, a pasta, a fila, os prazos, o plano esgotado e as chaves em `settings` |
| Formas JSON | `AnthropicAccess` como string, e as chaves de `settings`. O `ClaudeCodeStatus` só vai pelo XPC, na codificação sintetizada, e não precisa de forma fixa |
| Seção 8 | Pelo Claude Code a busca de nomes é sempre "indisponível", sem chamar o modelo |

`ARCHITECTURE.md`: o adaptador, na seção dos provedores. `DESIGN.md`: Modelos com o seletor do acesso. `AGENTS.md`: a busca de nomes no modo Claude Code.

## Etapas

### 1. Domínio, erros e contrato
- Os tipos da decisão 1 em `OrbitaCore`, os casos novos de `ProviderError` com os textos da decisão 5, os pedidos e o aviso novos, e a seção 7 de `CONTRACTS.md`.
- Testes:
  - ida e volta em JSON dos tipos novos e dos pedidos e do aviso. O teste do `ProviderStatus` antigo saiu: o app registra o Helper de novo a cada montagem, e os dois são sempre da mesma versão, como diz a seção 7;
  - os textos, e quais erros são transitórios (só rede e 5xx);
  - a hora do plano esgotado: hoje, amanhã, outro dia e sem hora;
  - o `ClaudeCodeStatus` em JSON nunca tem e-mail nem organização.

### 2. A chamada e o resultado (sem processo)
- A montagem dos argumentos e do ambiente, e a leitura do resultado, com as fixtures da etapa 0.
- As quatro respostas reais da etapa 0 entram inteiras nos testes. Os erros que não dá para provocar (plano esgotado, login revogado, modelo fora do plano…) são montados sobre a resposta real de "sem login", trocando só o tipo, o código, o texto e o consumo.
- Testes:
  - critério de aceite: os argumentos têm sempre `--tools ""`, `--no-session-persistence` e `--safe-mode`, além das outras flags fixas, e nunca `--bare`, `--mcp-config` nem as de pular permissão;
  - critério de aceite: o texto do pedido e o do SYSTEM nunca estão nos argumentos;
  - critério de aceite: o ambiente tem só as chaves permitidas, mesmo quando o do Helper tem `ANTHROPIC_API_KEY`, `ANTHROPIC_AUTH_TOKEN`, `CLAUDE_CODE_OAUTH_TOKEN`, `ANTHROPIC_BASE_URL`, `ANTHROPIC_PROFILE` ou `CLAUDE_CODE_USE_BEDROCK`/`_VERTEX`/`_FOUNDRY`;
  - sucesso com `structured_output` (os tokens vão para `Completion`, e `total_cost_usd` não entra em nada), saída fora do schema e resposta sem `structured_output`;
  - cada linha da tabela de erros, com fixture;
  - o consumo de uma resposta que terminou em erro chega ao orçamento.

### 3. O processo
- Subir o `claude`, mandar a entrada, o prazo, o cancelamento, a fila de 2, o arquivo do SYSTEM e a limpeza das sobras (decisão 9). Aqui confiro se o `Process` cria um grupo novo.
- Testes, com o `claude` falso:
  - critério de aceite: o processo recebe o ambiente sem as variáveis de chave, e o texto pela entrada padrão, nunca nos argumentos;
  - critério de aceite: cancelar encerra o processo (o PID some), e parar o runtime encerra os que estão rodando;
  - o prazo esgotado encerra o processo e vira erro;
  - nunca mais de 2 ao mesmo tempo, e quem é cancelado enquanto espera não roda;
  - o arquivo do SYSTEM é `0600`, numa pasta `0700`, e some depois da chamada, inclusive quando ela falha;
  - as sobras com mais de um dia saem, e as novas ficam;
  - o executável sumido vira `claudeCodeMissing`.
- Feita em 04/12/2026:
  - O `Process` da Foundation cria um grupo de processos novo para o filho (o `pgid` é o PID dele), e o `posix_spawn` sem `POSIX_SPAWN_SETPGROUP` deixa o filho no grupo do pai, também com o pai numa sessão própria, como o launchd sobe o Helper. O `claude` sobe por `posix_spawn`.
  - O filho de um processo que ignora o SIGTERM também o ignora, e só sai com SIGKILL (medido). Como o Helper vai tratar o SIGTERM do launchd (etapa 6), o `claude` sobe com todos os sinais no padrão (`POSIX_SPAWN_SETSIGDEF`).
  - O fim do processo é esperado sem recolher: enquanto ele é zumbi, o PID não pode ser de outro, e é nesse intervalo que os sinais param. Assim o SIGKILL atrasado nunca acerta outro processo. (Na etapa 4 a espera passou do `waitid` com `WNOWAIT` para o kqueue, com a mesma garantia.)
  - A saída de erro é lida e descartada; só o começo dela fica em memória, para reconhecer "unknown option". A versão que não conhece um argumento fixo vira `claudeCodeOutdated`, e o processo que sai sem resposta diz o código (três linhas novas na tabela da decisão 5).
  - O executável é conferido de novo depois da fila, e o acesso (o caminho pronto, ou o erro de login) é perguntado antes dela: sem login, ninguém espera vaga para ouvir isso.
  - `CompletionRequest.timeout` existe; o Lume passa a pedir 180 s na etapa 6.
  - O `claude` falso dos testes roda uma vez ao ser criado: o macOS confere um executável novo na primeira execução (de 0,1 a mais de 1 s com os testes em paralelo, medido), e sem isso o teste do prazo de 0,3 s matava o script antes de ele começar.
  - A suíte caiu com sinal 11 depois de o `CompletionRequest` ganhar um campo: objetos do runtime compilados com o layout antigo. `swift package clean` resolveu, como na etapa 2.

### 4. Plano esgotado
- O bloqueio no adaptador e o padrão do orçamento no agente, no Lume, na prévia e no teste (decisão 10).
- Testes com relógio controlado:
  - critério de aceite: com o plano esgotado, nenhuma chamada nova sai antes da hora de volta, e a primeira depois dela sai;
  - sem hora, o bloqueio dura 15 minutos;
  - o agente grava a falha uma vez e conta o resto, e na volta registra o aviso e sai de `failing`;
  - trocar para a chave antes da hora libera as chamadas;
  - o Lume e o teste no histórico respondem com o motivo.
- Feita em 04/12/2026:
  - O `LLMProvider` ganhou `pause` (`ProviderPause`: o erro e até quando), `nil` por padrão. O `MeteredProvider` repassa o do provedor de baixo, e o roteador da etapa 6 vai repassar o do acesso escolhido.
  - O `ClaudeCodeProvider` confere a parada antes da fila e de novo depois dela: quem esperava vaga quando outra chamada bateu no limite não sobe processo. Uma hora de volta que já passou vale como sem hora (15 minutos), e o erro sai sem ela.
  - No agente, a parada é conferida depois do orçamento e antes de gravar o evento. A chamada que acha o limite é a do log; dali em diante os eventos são contados. Um despertador no runtime toca um segundo depois da hora de volta; se o bloqueio foi estendido, ele espera a hora nova, e quem chama `planResumed` de fora (a troca de acesso, na etapa 6) cancela a espera pendente.
  - O texto do Lume usa a hora como a conversa: "15:00" hoje, "amanhã às 09:00" depois (`ProviderError.returnText`).
  - O teste "trocar para a chave antes da hora libera as chamadas" fica para a etapa 6: a troca só existe com o roteador. Lá, `setAnthropicAccess` chama `planResumed`.
  - Com os testes novos, a suíte inteira passou a falhar por tempo em testes de outras fases (o prazo do `security` da fase 7 chegou a 5 s). A causa: cada processo do `claude` prendia uma thread da fila global em `waitid`, e o aquecimento do `claude` falso prendia uma thread do Swift Concurrency. A espera do fim passou para o kqueue (`DispatchSource.makeProcessSource`), que avisa com o processo ainda zumbi, e o aquecimento ficou assíncrono. A suíte caiu de 8,5 s para 2,9 s.
  - Com o fim avisado mais cedo, apareceu uma corrida da etapa 3: o resultado esperava a saída padrão e o fim do processo, mas não a saída de erro, e o "unknown option" às vezes chegava depois. A versão desatualizada virava "saiu com o código 1". Agora a resposta espera as duas saídas fecharem, e o prazo de 2 s depois do fim vale para as duas. O `claude` falso ganhou `late-stderr`, um neto que escreve na saída de erro 0,3 s depois de o processo sair: com o código da etapa 3, esse caso falha sempre.
  - O teste de tela "Mudança por fora durante a prévia" dormia 50 ms esperando o carregamento que o `start()` dispara em segundo plano. Com a suíte mais rápida, falhava uma vez em cinco: o pedido de prévia desse carregamento caía depois e entrava na conta das prévias seguradas. Agora o teste espera esse pedido sair.

### 5. Achar o `claude` e ler o estado
- O localizador, o `--version`, o `auth status --json`, o estado, a confirmação de outro método e as chaves em `settings` (decisões 6 a 8).
- Testes, com o `claude` falso:
  - critério de aceite: não instalado, sem login, login vencido e entrando com chave de API viram, cada um, um estado com texto;
  - a ordem da procura: o caminho gravado, as quatro pastas e, por último, o shell de login, com prazo de 5 s e o que ele devolve conferido;
  - a leitura usa o mesmo ambiente e a mesma pasta das chamadas;
  - outro método só fica pronto depois de `confirmClaudeCodeAuth`, e um método novo pede de novo;
  - critério de aceite: nenhum caminho de código lê a credencial do Claude Code para chamar modelo. Um teste lê o código do adaptador e do roteador e falha se aparecer o item do Keychain, o `.credentials.json`, o `security`, o `ClaudeCodeCredentials` da fase 7 ou um cabeçalho de chave.
- Feita em 04/12/2026:
  - `claude --version` responde "2.1.336 (Claude Code)" (rodado com o ambiente das chamadas, sem custo). Vale o começo da saída.
  - O `loginExpiresAt` do `auth status` é o mesmo `credential_expires_at` do resultado das chamadas, lido no código do `claude` 2.1.336: é a validade da renovação do login, que o uso não adia ("Renewing it does not move that date"), em ISO 8601 com milissegundos e `null` fora do plano. Com a data no passado, o próprio Claude Code diz que o login pode ter terminado. Por isso data no passado vira `loginExpired`.
  - O mesmo código avisa que o login pode terminar até três dias antes da data. Uma chamada recusada pelo login, então, marca o login visto (método e validade): enquanto o `auth status` mostrar o mesmo, o estado fica em login vencido e nenhuma chamada sai, em vez de cada evento subir um processo para ouvir a mesma recusa. Entrar de novo muda a validade e tira a marca. O runtime chama isso na etapa 6.
  - Sem versão (não abre, sai com erro ou não diz uma), o estado é não instalado. Um `auth status` que não responde ou não se lê conta como sem login: sem ele não há como saber se as chamadas iriam pelo plano.
  - A leitura não passa pela fila de 2: "Verificar de novo" esperaria até duas chamadas de 120 s. Usa os mesmos processos do adaptador, e parar o Helper a encerra sem mudar o estado. Uma leitura por vez; a que chega durante outra espera e lê de novo, porque pode vir depois de um login.
  - O estado fica numa `ClaudeCodeConnection`, que diz ao adaptador a cada chamada se ela sai e por qual caminho (`ClaudeCodeProvider(connection:)`). O erro da última chamada (`lastError`) sobrevive às leituras.
  - O texto de cada estado ficou em `ClaudeCodeStatus.text`. Além de "entrando com chave de API" (`api_key` e `api_key_helper`), `oauth_token` diz "Entrando com um token de acesso" e `third_party`, "Entrando por outro provedor de nuvem".
  - As chaves em `settings` ficam em `AnthropicAccessSettings`; os pedidos que as gravam chegam na etapa 6.

### 6. A escolha no runtime
- O roteador como o provedor `.anthropic` do Helper, `anthropic.access` em `settings`, os pedidos novos e o "pronto?" no lugar de "há chave?".
- Também: o login pelo Terminal, a busca de nomes pela lista de partida e o Helper encerrando os processos ao parar.
- Testes:
  - critério de aceite: trocar entre chave e Claude Code vale na próxima chamada, sem reiniciar o runtime, e a chamada em andamento termina no acesso antigo;
  - o padrão é a chave, e a escolha sobrevive a reiniciar o runtime;
  - a lista de modelos do Lume e o `providerStatus` seguem o acesso pronto;
  - trocar o acesso tira a falha guardada dos agentes da Anthropic;
  - pelo Claude Code, a busca de nomes cai na lista de partida, com o aviso;
  - `claudeCodeLogin` abre o Terminal com um script de texto fixo (com um Terminal de mentira).
- Feita em 04/12/2026:
  - O roteador (`AnthropicAccessProvider`) é o provedor `.anthropic` do Helper, sobre o `AnthropicProvider` e o `ClaudeCodeProvider(connection:)`. Ele escolhe o lado no começo de cada chamada, então a que está em andamento termina onde começou. A parada (`pause`), a busca e o stream seguem o acesso de agora: pela chave, o plano esgotado do Claude Code não segura nada.
  - O runtime fala com o Claude Code por um protocolo, `ClaudeCodeAccessing`, que a `ClaudeCodeConnection` cumpre e os testes do runtime imitam. Ao subir, o runtime lê a escolha, o caminho e o método aceito em `settings` e tira as sobras da pasta de passagem. Só com o Claude Code escolhido lê o estado, fora do caminho do `start`, e manda o resultado como `.providers`. Uma chamada que sai antes dessa leitura espera por ela.
  - `setAnthropicAccess`, `refreshClaudeCode` e `confirmClaudeCodeAuth` passam pela trava das mudanças do runtime, como os outros pedidos que mudam o sistema. A troca chama `planResumed`: trocar para a chave antes da volta do plano registra os eventos que ficaram de fora e tira o agente de `failing`. A falha de quem segue parado pelo plano não é limpa.
  - `setProviderKey` só limpa a falha guardada com a chave escolhida e pronta.
  - O adaptador conta à conexão o resultado de cada chamada que subiu o processo. A recusa que vem do próprio estado não conta.
    - Login recusado: marca o login, avisa e lê o estado de novo.
    - Sem login ou sem o executável: só lê de novo.
    - Plano esgotado, modelo fora do plano e versão velha: ficam em `lastError`, avisando só quando o texto muda.
    - Uma chamada certa tira o `lastError`.
    - Cada aviso vira `RuntimeUpdate.providers`.
  - A busca de nomes pelo Claude Code falha com `ClaudeCodeSearchUnavailable` ("a busca de nomes não funciona pelo Claude Code"), sem rodar nada. O aviso fixo do Lume "Sem acesso à internet" seria falso nesse modo, porque a rede não faltou. Por isso a mensagem termina com "Pelo Claude Code não há busca de nomes: escolhi da lista de partida.". O Lume pede 180 s em `CompletionRequest.timeout`.
  - O script do login é `entrar-<uuid>.command` (`0700`) na pasta de passagem: `#!/bin/sh`, apaga a si mesmo e faz `exec '<caminho>' auth login`. Um teste roda o script com o `claude` falso e confere que só sobe `auth login` e que o arquivo some. Sem um caminho que rode, o Helper procura o `claude` de novo antes de responder "não instalado".
  - O `LLMProvider` ganhou `shutdown()`, vazio por padrão. `RuntimeService.stop` chama o de cada provedor. O Helper trata o SIGTERM do launchd: encerra os processos do `claude` pelo PID, espera eles saírem e sai pelo mesmo sinal, como saía antes. O resto do `stop` (o bridge, os agentes) segue como antes da fase 8, no grupo de processos que o launchd encerra.
  - O teste da etapa 5 que lê o código à procura da credencial passou a ler também os arquivos do acesso no `OrbitaRuntime` (12 arquivos).
  - Em 8 rodadas da suíte inteira, o teste de prazo do `security` da fase 7 falhou uma vez: 3,39 s com limite de 3 s. Ele espera o fim do `/bin/sleep` com o prazo numa fila global de baixa prioridade, que atrasa quando a suíte satura a máquina. Não mexi nele.

### 7. Tela Modelos
- O seletor, o painel do Claude Code nos estados da spec, os botões, o aviso do limite do plano, "Usar assim mesmo", a nota dos preços, o aviso do menu de modelo e o texto do inspetor (decisão 13). A demonstração ganha os estados do Claude Code.
- Testes: o modelo da tela manda os pedidos certos e lê o estado depois de "Verificar de novo"; os textos de cada estado.
- Prévias de cada estado e capturas comparadas com a tela de hoje.
- Feita em 04/12/2026:
  - Os textos moram em `OrbitaDesign/AccessPresentation.swift`: o selo do cartão, o painel, o aviso do menu de modelo e a nota dos preços. Os testes leem o mesmo que a tela mostra.
  - O seletor é o `Segmented` compacto, embaixo do nome.
    - Enquanto o Helper grava a troca e lê o Claude Code, o seletor já mostra a escolha e fica desligado, e o selo diz "◐ Verificando o Claude Code".
    - Um "Verificar de novo" nesse meio-tempo não pede nada, porque a troca já lê.
    - Abrir Modelos com o Claude Code escolhido pede `refreshClaudeCode` (decisão 6). Com a chave escolhida, nada roda o `claude`.
  - O painel mostra o estado, a versão e até quando vale o login, o que fazer, o erro da última chamada, os botões e o aviso do limite compartilhado. O botão principal muda com o estado:
    - sem login e com login vencido, "Entrar no Claude Code";
    - com outra credencial, "Entrar no Claude Code" e "Usar assim mesmo" ficam lado a lado, sem principal;
    - sem o `claude` no Mac, "Verificar de novo".
  - "Entrar no Claude Code" responde que o Terminal abriu, e o texto sai quando a leitura seguinte chega. No app, o pedido ganhou o prazo da leitura, porque o Helper procura o `claude` de novo quando o caminho guardado não serve.
  - A demonstração responde aos quatro pedidos como o Helper:
    - a chave é o padrão;
    - o Claude Code só é lido ao trocar para ele;
    - o login aparece feito na leitura seguinte a "Entrar".
  - `--claude-code=<estado>` põe a demonstração no Claude Code: conectado, sem-login, vencido, nao-instalado, outra-credencial, aceita ou limite. As prévias de Modelos têm um estado do Claude Code cada.
  - O inspetor não mudou: a falha do agente (`failing`) e o erro guardado no painel vêm do mesmo `errorDescription` do `ProviderError`.
  - O prompt do Lume sem modelo pronto diz "nenhum provedor com o acesso pronto", e `AGENTS.md` diz o mesmo de `<modelos>`.
  - Comparação das capturas com a tela de hoje (Modelos não tem `.dc.html`):
    - o cartão da Anthropic ganha o seletor entre o nome e o campo, uns 60 pt a mais com a chave;
    - com o Claude Code, o painel toma o lugar do campo;
    - o selo, o aviso do menu de modelo e a nota dos preços seguem o acesso;
    - o resto da tela não mudou.

### 8. Fechar
- Documentos: `CONTRACTS.md` (seção 2), `ARCHITECTURE.md`, `DESIGN.md`, `AGENTS.md`, `README.md`, `fase-8.md` (as decisões respondidas e o ambiente que a etapa 0 mudou) e a situação neste arquivo.
- Com o app empacotado e o seu ok, porque gasta um pouco do plano:
  - uma decisão pelo Claude Code, com `~/.claude/projects` listado antes e depois;
  - o tempo médio por chamada e a memória do Helper com 2 processos `claude`;
  - um `kill -9` no Helper no meio de uma chamada não deixa `claude` para trás.
- A comparação com a chave gasta da chave: peço antes, ou fico com os números da etapa 0.
- `Scripts/test.sh`, a revisão do `spec-reviewer` contra a fase 8 (e a regressão das fases 1 a 7) e o roteiro do teste manual.
- Feita em 04/12/2026:
  - Documentos atualizados:
    - `CONTRACTS.md`: na seção 2, o custo, o cache e o orçamento pelo Claude Code; na seção 7, quando o estado é lido e o aviso;
    - `ARCHITECTURE.md`: o protocolo de hoje e a seção "Acesso pelo Claude Code (fase 8)";
    - `DESIGN.md`, na etapa 7;
    - `AGENTS.md`: o aviso da busca de nomes pelo Claude Code;
    - `README.md`;
    - `fase-8.md`: o ambiente, o teto, os prazos e a busca, como a etapa 0 e as decisões fixaram.
  - A revisão do `spec-reviewer` contra a fase 8, com a regressão das fases 1 a 7, não achou defeito de correção nem divergência de contrato. Corrigi o que ela apontou:
    - O caminho que a conexão acha sozinha não ia para `settings`, como o contrato pede. Isso acontece depois de um erro de login, no login e antes da primeira chamada. Agora toda leitura da conexão avisa o runtime, que grava o caminho e conta às telas.
    - Cada chamada que chegava antes da primeira leitura fazia uma leitura inteira, com dois `claude` de ~150 MB. Agora as chamadas esperam a leitura em andamento e fazem uma só.
    - Testes novos: sem chave no Keychain, o Proxima decide, o Lume conversa e o teste no histórico roda, tudo pelo Claude Code. Parar o runtime manda o Claude Code encerrar o que tem em andamento.
  - O tratamento do SIGTERM no Helper não tem teste, porque fica no alvo executável. O revisor rodou à parte o mesmo padrão (`SIG_IGN`, `DispatchSource`, `Task.detached`, `SIG_DFL` e `raise`): o processo sai pelo SIGTERM, com o código 143, em 0,75 s.
  - Diferenças da spec que o contrato registra:
    - as leituras do estado não passam pela fila de 2, então abrir Modelos durante um teste no histórico pode somar um terceiro `claude`, curto;
    - o Helper só lê o estado ao subir se o Claude Code estiver escolhido (decisão 6).
  - Para a medição: conferir os prazos do app com a fila de 2. Uma proposta de regra (45 s) atrás de um teste no histórico em andamento pode passar do prazo.
  - Um teste da fase 7 (`PlanUsageModelTests`) falhou uma vez em três rodadas, por uma corrida na montagem dele. Com o estado desligado, a conferência podia vir antes do pedido que a conexão dispara. Corrigido no commit 0f1409c.
  - Ficam para o seu ok: a medição com o `claude` de verdade, que gasta um pouco do plano, e a comparação com a chave, que gasta da chave.

## Herdado da fase 7

Nada da lista de `fase-8.md` entra no escopo. O token do login continua servindo só aos limites: o teste da etapa 5 garante que o adaptador novo não chega a ele.

## Roteiro do teste manual

Fica para o fim de todas as fases. Com o app empacotado, o Helper de verdade e o Claude Code logado.

1. Em Modelos, troque para "Claude Code": o estado diz "conectado, plano Max" e mostra a versão. Volte para "Chave de API": a chave continua salva.
2. Com "Claude Code", deixe o Proxima decidir uma mensagem de uma conversa que ele escuta. A decisão aparece no log, `~/.claude/projects` não ganha nada, e o console da Anthropic não mostra uso da chave.
3. Converse com o Lume até lançar um agente: ele avisa que usou a lista de partida para o nome. Rode o teste no histórico de um rascunho.
4. Volte para "Chave de API" sem fechar nada: a próxima decisão sai pela chave.
5. Toque em "Entrar no Claude Code": o Terminal abre com `claude auth login`. Pode fechar sem entrar.
6. No Monitor de Atividade, durante o teste no histórico: no máximo 2 processos `claude`, e nenhum depois que ele termina. Abrir Modelos nesse meio-tempo soma a leitura do estado, um terceiro processo de poucos segundos que não passa pela fila.
7. Para o critério literal "sem chave no Keychain": remova a chave em Modelos, repita o passo 2 e cole a chave de novo.
8. Com "Claude Code", confira em Modelos o aviso de que as chamadas contam no mesmo limite do seu uso e, embaixo de "Modelo de cada agente", a nota de que o custo é o que seria pela chave.

## Riscos

- **Flags e campos internos.** `--system-prompt-file` e `--max-turns` não aparecem no `--help`, e `api_error` é marcado "@internal": uma versão nova pode mudar isso. Os argumentos ficam num lugar só e testados, o leitor trata valor desconhecido como ausente e cai no texto, e Modelos mostra a versão instalada.
- **Termos.** É uso pessoal. Se o app for distribuído, a opção sai (spec).
- **Cota dividida.** As chamadas dos agentes saem do mesmo plano do seu Claude Code. Valem o orçamento por agente (fase 6), o Haiku nos agentes de alto volume e o bloqueio da decisão 2, e a leitura dos limites da fase 7 mostra quanto já foi.
- **Memória.** Cada processo usa ~150 MB no pico. Com 2, são ~300 MB durante uma rajada, que somem quando ela acaba. O Helper em repouso não muda.
- **Novas tentativas do Claude Code.** Numa resposta cortada, ele tenta até 4 vezes antes de desistir, e repete sozinho os erros da API. Os tetos de saída são folgados (4.000 e 8.000), e o prazo de 120 s segura o resto.
- **Tokens a mais.** São ~1.100 por chamada, quase todos lidos do cache de 1 h depois da primeira. E a saída tem raciocínio mesmo no esforço baixo.
- **Processo órfão.** Se o Helper morrer à força, um `claude` no meio da chamada termina sozinho em até 120 s, e a resposta se perde. Na etapa 3 os processos ficam no grupo do Helper, que o launchd encerra junto; a etapa 8 confere isso com o Helper de verdade.
- **Shell de login.** O `$SHELL -lc` roda o seu `.zprofile` e o `.zshrc`. Só acontece quando o caminho gravado sumiu e as quatro pastas não têm o `claude`, com prazo de 5 s.
- **Caches do Claude Code.** A cada chamada ele mexe nos próprios caches (catálogo, plugins), sem o texto. As duas variáveis do ambiente reduzem isso.
