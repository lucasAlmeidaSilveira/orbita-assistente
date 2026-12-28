# Órbita — Arquitetura

O Órbita é uma empresa de agentes de IA que roda no Mac. Cada agente é um planeta, com cargo, contexto e habilidades; o Lume, a estrela, é o agente principal: a recepção, e quem aciona a equipe quando o usuário pede algo a ele. Os agentes conversam entre si, dividem demandas e fazem propostas ao usuário. Tudo sai pelo Claude Code instalado no Mac, no limite do plano: não há chave de API. Com a reserva ligada nos Ajustes, quando o plano acaba as chamadas saem pelo login do `ant` (o CLI da plataforma da Anthropic), cobradas no crédito da organização do Console, até o plano voltar.

Os nomes, campos e protocolos exatos estão em `CONTRACTS.md`, que prevalece em caso de conflito. Os prompts estão em `AGENTS.md` e o visual em `DESIGN.md`.

## Visão geral

```
┌ Orbita.app (SwiftUI) ┐   XPC (JSON)   ┌ OrbitaHelper (LaunchAgent) ─────────────┐
│ telas, barra de      │ ─────────────▶ │ OrbitHub (actor): uma Company por       │
│ menus, painel de     │ ◀───────────── │ órbita, com a equipe e os turnos dela   │
│ comando              │    avisos      │ um SQLite por órbita · Keychain         │
└──────────────────────┘                │   ├─ claude -p  (um processo por turno) │
                                        │   ├─ git, gh    (fora do sandbox)       │
                                        │   ├─ portaria do Docker (um por turno)  │
                                        │   ├─ whatsapp-bridge (Node, só leitura) │
                                        │   └─ db-query (Node, só leitura)        │
                                        └─────────────────────────────────────────┘
```

- **App.** Só interface. Não abre o banco, não chama o modelo e não fala com o bridge: tudo passa pelo `CompanyClient`, por XPC.
- **Helper.** Processo em segundo plano que o launchd sobe no login e quando o app conecta. É o único que abre o banco, roda o `claude`, o `git` e o `gh`, e toca no Keychain (pela chave que cifra a sessão do WhatsApp, pelas chaves das APIs e pelos logins dos conectores). É também quem chama as rotas de API e os servidores dos conectores, com a chave ou o login: o modelo só pede. Aceita conexão só do executável do app do mesmo pacote.
- **Bridge do WhatsApp.** Sidecar em Node (Baileys), somente leitura por construção: a interface dele não tem método de envio.
- **Conector de banco de dados.** `db-query`, um processo do Node que vive só durante as consultas de um agente a um banco MySQL. Somente leitura por construção: a sessão é aberta só para leitura, e sem isso a consulta não roda.
- **Claude Code.** Quem fala com a Anthropic é o `claude`. O Órbita nunca lê, copia, renova nem guarda a credencial dele para chamar a API. Nem a do `ant`: a reserva passa ao `claude` só o nome do perfil (`ANTHROPIC_PROFILE`) e o caminho da pasta do `ant` (`ANTHROPIC_CONFIG_DIR`), e o login fica com o `ant`.

Regras que valem para tudo:

- o modelo só escreve mensagens e propõe; o que muda a empresa é executado em código, no Helper, depois de conferido;
- permissão é conferida em código, nunca só no prompt;
- texto de fora (WhatsApp, páginas, arquivos de repositório, linhas de banco de dados) entra como dado não confiável;
- nada chama o modelo por efeito de tela (abrir, digitar, buscar);
- não há limite de consumo: o runtime só mede. O freio é o limite do plano e, na reserva, o saldo do Console.

## Módulos

| Módulo | O que tem | Depende de |
| --- | --- | --- |
| `OrbitaCore` | Tipos de domínio (`Agent`, `Demand`, `Conversation`, `Proposal`, `Pending`, `TurnOutput`…), o contrato XPC, `CronExpression`, `OrbitaJSON`, `EnvDatabases` (a conexão de um banco lida do `.env`), `ImageNormalizer` (o formato único das imagens) | — |
| `OrbitaStore` | `OrbitaDatabase` (GRDB/SQLite), as lojas da empresa, `ChatMessageStore`, `ImageStore` (as imagens das mensagens, em arquivos), `SettingsStore`, `UsageStore` | Core |
| `OrbitaProviders` | `LLMProvider`, o `ClaudeCodeProvider` (pasta `ClaudeCode/`), `ToolRun`, `SecretStore` (Keychain) | Core |
| `OrbitaConnectors` | `WhatsAppSource`, `BridgeClient`, `ListenFilter`, `AudioInbox`, `ImageInbox`, `LocalTranscriber`, `PlanUsageClient`, `ClaudeCodeCredentials`, `ApiHTTPClient` (as chamadas às rotas de API), `McpHTTPClient` (os servidores dos conectores), `ConnectorOAuth` e `LoginCallback` (o login deles), `DockerGate` e `DockerPolicy` (o Docker dos comandos dos agentes) | Core |
| `OrbitaRuntime` | `Company` e as extensões dela, `TurnAssembler`, `CodeWorkspace`, `PullRequestService`, `ReadOnlySQL`, `NodeDatabaseRunner`, `PlanUsageMonitor`, `UsageMeter`, `RuntimeXPCServer`, os prompts | Core, Store, Providers, Connectors |
| `OrbitaDesign` | `Tokens`, componentes e textos de apresentação; o SVG das falas virando imagem (`SVGRenderer`, com o WebKit do sistema) | Core |
| `Orbita` | O app: casca, telas, modelos, barra de menus, painel de comando, notificações | Core, Design |
| `OrbitaHelper` | O executável do Helper: monta a `Company` e o servidor XPC | Runtime |

Swift 6 com concorrência estrita, SwiftPM, macOS 14+, sem projeto Xcode.

## As peças

### Órbita (ambiente)

Uma órbita é uma empresa inteira, separada das outras: o trabalho numa, os projetos pessoais em outra. O usuário cria, edita e apaga na tela Órbitas (nome, descrição, cor e símbolo; até 12). Todas ficam no ar ao mesmo tempo: a que não está na tela continua atendendo, e os avisos dela chegam.

No Helper, o `OrbitHub` abre uma `Company` e um banco por órbita, leva cada pedido à dela e junta os avisos, cada um com o id da órbita. Uma que não abre fica na lista com o motivo, e as outras seguem.

| De cada órbita | De todas |
| --- | --- |
| Equipe, conversas, demandas, propostas, liberações de código | O Claude Code, a reserva e os limites do plano |
| Manual, expediente e o horário dele, aprendizados, consumo | A vez dos turnos com ferramentas (o teto é do Mac, não da órbita) |
| Skills instaladas, APIs e conectores, com as chaves deles | A conexão do WhatsApp, "Nunca ler", a retenção e a transcrição |

- **A original.** A empresa que já existia vira a primeira órbita, no banco de sempre, com o nome "Minha órbita" até o usuário trocar. Ela guarda a lista das outras e as preferências de todas, cuida do Claude Code por todas, e não pode ser apagada.
- **WhatsApp.** Uma sessão só. O `WhatsAppSwitchboard` soma quem escuta o quê e entrega cada mensagem só às órbitas em que alguém escuta aquela conversa, com os agentes dela. Desconectar numa apaga o que todas leram.
- **Pastas de trabalho.** Fora da original, a pasta da liberação leva um pedaço do id da órbita no nome: o mesmo planeta, numa demanda de mesmo número, pode trabalhar no mesmo repositório em duas.
- **Prompt.** O nome e a descrição vão aos agentes e ao Lume dela em `<orbita>`.
- **Apagar.** A equipe para, as liberações de código terminam, as chaves dela saem do Keychain e a pasta vai para o Lixo do Mac. As branches e os PRs ficam.

### Agente (planeta)

| Campo | O que é |
| --- | --- |
| Nome | Nome de corpo celeste, único na equipe. Dele sai o `AgentID` |
| Cargo | Uma linha: "Tech lead", "Engenharia de prompt" |
| Contexto | Texto livre: responsabilidade, como trabalha, com quem fala, o que decide sozinho. É o que define o agente |
| Habilidades | Lista curta do catálogo abaixo, conferida em código |
| Skills | Até 4 skills do skills.sh, das instaladas nos Ajustes: guias de trabalho de terceiros, que entram como texto no prompt, a maior só quando o agente abre (ver "Skills do skills.sh") |
| Modelo | Um do `ModelCatalog` (Haiku 5.5, Sonnet 5.5, Opus 5.5 ou Fable 5.2) |
| Esforço | Opcional: Baixo, Médio, Alto, Muito alto ou Máximo, o `--effort` do `claude`. Sem escolha, vale o padrão do Claude Code |
| Memória | Texto que o próprio agente reescreve ao fim de um turno. O usuário lê e edita na ficha. É só dele: o que serve à equipe vai para os aprendizados (ver "Aprendizados, passo a passo") |
| Escuta | Só com Ler WhatsApp: as conversas que ele recebe (até 30) |
| Modelo da triagem | Só com Ler WhatsApp: o modelo do turno que só traz mensagens novas do WhatsApp. Vazio, é o da ficha |
| Repositórios | Só com Código: as pastas que ele pode ler, cada uma a raiz de um repositório git |
| Rotina | Opcional: um horário de cron em que ele acorda sozinho |
| Cor | A cor da esfera (ciano, violeta, verde, âmbar) |

O agente é dado, nunca código: não existe tipo, tela nem regra por agente. A equipe começa vazia.

**Quem cria e muda.** Criar é só pelo Lume, com proposta aprovada (ou pela proposta de um agente com a habilidade Prompts). Editar é pela ficha, na tela, ou por proposta. A versão da ficha sobe quando o usuário decide (tela ou proposta aprovada) e é ela que expira as propostas antigas; a memória que o agente grava não mexe na versão.

### Manual da empresa

Um texto só (até 8.000 caracteres), que todo agente lê: quem é o usuário, os projetos, as prioridades da casa. Ele edita nos Ajustes ou pede ao Lume, que propõe.

### Demanda

O quadro de trabalho, compartilhado por todos.

| Campo | O que é |
| --- | --- |
| Título e descrição | O que precisa ser feito |
| Origem | Quem criou: o usuário, o Lume ou um agente |
| Citação | Se nasceu de um pedido no WhatsApp: a mensagem, a conversa, quem pediu, as palavras e a hora |
| Prioridade | Urgente, alta, normal ou baixa |
| Responsável | Um agente, ou ninguém |
| Estado | Nova (sem responsável), na fila, em andamento, pede você, concluída, descartada |
| Ligações | A conversa da demanda (uma só: a que nasce com ela, ou a conversa de equipe em que o assunto começou) e os PRs, um por repositório |

Quem pode o quê (em código, `Company+Demands.swift`):

- criar e comentar é livre, e quem cria escolhe a prioridade;
- atribuir, repriorizar, descartar e devolver ao quadro pedem a habilidade Coordenar;
- sem Coordenar, o responsável muda só o estado da própria demanda;
- o usuário e o Lume, que age por ele, podem sempre.

A criação e cada mudança viram um aviso do Órbita na conversa da demanda, escrito em código. Demanda nova sem responsável acorda quem tem Coordenar; sem ninguém com Coordenar, ela fica na lista para o usuário.

**Uma conversa por demanda.** Tudo de uma demanda acontece na conversa dela: quem trabalha junto é chamado ali, e não numa conversa à parte. Quando um agente cria a demanda a partir de uma conversa de equipe do turno, ela adota essa conversa (`newDemands.conversation`), e os colegas que vão trabalhar junto entram por `newDemands.with`, num aviso com menção. Na tela de Demandas, a coluna de agentes mostra o responsável e todos que entraram na conversa da demanda (`CompanyPresentation.demandAgents`).

### Conversa

- **Com o Lume:** uma só.
- **Direta:** o usuário e um agente. Sempre responde, com o expediente ligado ou não. Cada agente tem a **Geral** (uma só, criada na primeira vez), que recebe os pedidos do Lume pelo usuário, as pendências do WhatsApp e a rotina, e as **de assunto**, quantas o usuário abrir na página do agente. A de assunto nasce com a primeira mensagem (sem mensagem, não há conversa) e ganha o título que o agente dá na primeira resposta (`TurnOutput.titles`); o turno vê `sem_titulo="sim"` no cabeçalho dela. O usuário renomeia qualquer direta, e o título dele vale sobre o do agente, mesmo no meio do turno. Excluir a de assunto leva as mensagens, as propostas sem resposta e as pendências que esperavam por ela (o que já foi aprovado continua valendo); a Geral não sai, só esvazia, e o WhatsApp e a rotina guardados continuam. Com o agente num turno pela conversa, excluir ou limpar espera a resposta. O pedido do Lume que esperava na Geral limpa vira aviso na conversa com o Lume, que conclui com o que tem. Como cada turno é uma chamada nova ao `claude`, abrir um assunto novo é o jeito de o agente começar sem o histórico do anterior.
- **De equipe:** um tema e os participantes chamados. A conversa de uma demanda é de equipe também.

**Conversa longa.** O turno leva as últimas 30 mensagens de cada conversa (40 na do Lume). Para o que sai dessa janela não se perder, a conversa guarda um resumo (`Conversation.digest`): com 10 mensagens fora da janela que ele ainda não cobre, o turno seguinte as mostra pela última vez, acima de uma linha que pede o resumo novo, e quem responde o escreve na própria saída, sem chamada a mais ao modelo. O resumo abre a conversa nos turnos seguintes, para qualquer agente que entre nela. Limpar a conversa o apaga.

Quem é chamado com `@nome` entra na conversa e acorda. Mensagem sem `@` não acorda ninguém: é o que impede o "obrigado" → "de nada" sem fim. Um agente não acorda a si mesmo. Na conversa direta, a menção de um agente a um colega é recusada: ele abre uma conversa de equipe.

A mensagem do usuário sem `@` numa conversa de equipe acorda o responsável da demanda dela; sem demanda (ou sem responsável), quem abriu; sem um nem outro, o primeiro que foi chamado. Sem ninguém, a conversa avisa "Ninguém foi chamado". Abrir uma conversa de equipe pela tela exige um `@`.

### Proposta

O que precisa do usuário, em cartão na conversa e na tela Propostas.

| Tipo | Quem propõe | O que o Aprovar faz (em código, no Helper) |
| --- | --- | --- |
| Criar agente | O Lume, ou um agente com Prompts | Cria o agente com a ficha proposta |
| Mudar agente | O Lume | Grava a ficha nova |
| Mudar o manual | O Lume | Grava o texto novo |
| Mudar o contexto de um agente | Um agente com Prompts | Grava o texto novo (o cartão mostra a diferença) |
| Decisão | Qualquer agente | Só registra a resposta; serve para "posso seguir assim?" |
| Alteração de código | O responsável da demanda, com Código | Um cartão só, com uma parte por repositório: cria as liberações, todas ou nenhuma (ver "Código, passo a passo") |

A resposta é **Aprovar**, **Recusar** ou **Comentar**. O comentário fecha a proposta e vira fala do usuário na conversa. Quem propôs fica sabendo de qualquer resposta por uma pendência; o Lume responde ao comentário na hora.

**Aprovar as recomendadas.** A chave fica na tela Propostas, é de cada órbita e nasce desligada. Quem propõe diz em `recommendation` por que recomenda aprovar, ou deixa vazio; não há outra chamada ao modelo para julgar. Com a chave ligada, a recomendada que nasce podendo valer é aprovada na hora (`Company+Automatic.swift`), em qualquer tipo, pelo mesmo código do Aprovar e com as mesmas conferências. O cartão fica na conversa com o motivo e "APROVADA SEM VOCÊ", não notifica, e quem propôs fica sabendo que o usuário não a leu. Continuam esperando o usuário: a que saiu de um turno com mensagens do WhatsApp, a de uma conversa pausada, as que já esperavam quando a chave foi ligada e a que passa da trava (10 aprovadas seguidas na mesma conversa sem o usuário escrever nem responder nela, com um aviso). O merge não é proposta: continua só no clique do usuário.

Uma proposta que não pode valer (nome repetido, ficha inválida, falta a habilidade, nada muda) nasce como "não deu", com o motivo, e fica na conversa para quem propôs corrigir. Uma proposta nova com o mesmo alvo expira a que esperava, e mudar a ficha ou o manual por outro caminho também.

### Expediente

A chave geral do trabalho da equipe, no cabeçalho e na barra de menus. Nasce desligada.

- **Desligado:** ninguém trabalha por conta própria. O que chega fica guardado como pendência de cada agente. O Lume e as conversas diretas respondem, e o que o Lume pede a um agente pelo usuário roda também; o turno de uma conversa direta leva só essa conversa, e o resto continua guardado.
- **Ligado:** cada agente com pendência ganha um turno com tudo o que acumulou (não um turno por mensagem) e segue com o que vier.

**Ligar sozinho.** O usuário pode marcar, nos Ajustes, os dias e a hora em que o expediente liga sem ninguém clicar (`Company+Shift.swift`, com os horários simples da `Routine`, no fuso do Mac). Quem liga é o Helper, com a janela aberta ou não: uma tarefa dorme até a hora, em trechos de até 15 min, e refaz a conta a cada trecho. Com o Mac desligado ou dormindo na hora, o expediente liga quando ele volta, se ainda for o mesmo dia; a hora de um dia anterior não vale mais. O Helper grava até quando o horário já foi atendido (`since`): o que o usuário desliga depois da hora fica desligado até o próximo dia do horário, mesmo que o Helper reinicie. Marcar uma hora que já passou vale só da próxima vez. Desligar é sempre do usuário.

### Trava contra conversa em círculo

A contagem de uma conversa de equipe sobe a cada fala de agente e zera com proposta ou mudança de demanda. Em 20 a conversa pausa, ganha um aviso, e o app recebe `conversationPaused`. Pausada, ela recusa fala de agente, e as pendências dela esperam. Destrava com a fala do usuário, a resposta dele a uma proposta dela, uma mudança dele na demanda dela ou o Continuar (`resumeConversation`). Não é limite de consumo.

## Habilidades

| Habilidade | O que dá | Conferido em código como |
| --- | --- | --- |
| Conversar (todos) | Mandar mensagem, chamar colegas, abrir conversa, criar e comentar demanda, propor decisão, reescrever a própria memória | O Helper valida cada item da saída do turno: a conversa e a demanda existem e são do turno, quem foi chamado existe |
| Coordenar | Priorizar, atribuir, concluir e descartar demandas; recebe o quadro inteiro e as demandas novas sem responsável | O Helper recusa essas mudanças sem a habilidade |
| Ler WhatsApp | Recebe as mensagens das conversas que escuta | Só é guardada a mensagem de conversa escutada e fora de "Nunca ler"; o bridge não tem envio; as mensagens entram como dados não confiáveis |
| Web | Pesquisar e ler páginas | O turno roda com `WebSearch` e `WebFetch`; os comandos seguem sem rede |
| Código | Ler os repositórios da ficha e os logs do GitHub Actions deles; alterar só com proposta aprovada | Ferramentas de leitura sem liberação; os logs, lidos pelo Helper com o `gh`, só dos repositórios da ficha; edição, `Bash` e commit só na pasta de trabalho da liberação, no sandbox, com os registros de pacotes, as portas deste Mac e o Docker da portaria |
| Revisar | Conferir o código que um colega fez com o que foi pedido, antes de o PR chegar ao usuário | O Helper só aceita o veredito de quem tem a habilidade, para a demanda que o turno pediu para revisar; o veredito não muda nada sozinho: é o Helper que leva a demanda ao usuário ou chama quem fez; sem merge e sem aprovação no GitHub |
| Banco de dados | Consultar, só para ler, os bancos MySQL apontados na ficha | A consulta sai na saída do turno e o Helper a confere (`ReadOnlySQL`); a conexão vem do `.env` da ficha e o modelo nunca a vê; o conector abre a sessão só para leitura |
| Rotas de API | Chamar, direto e sem Aprovar, qualquer rota das APIs marcadas na ficha | A chamada sai na saída do turno; o Helper confere que é de uma API marcada e que o endereço fica no dela, e chama com a chave do Keychain, que o modelo nunca vê; fora do turno com mensagem do WhatsApp; cada chamada vira um aviso na conversa |
| Conectores | Usar, direto e sem Aprovar, as ferramentas dos conectores (servidores MCP, como o do Supabase) marcados na ficha | O uso sai na saída do turno; o Helper confere que o conector é da ficha, que a ferramenta existe e, se a ficha só deixa consultar, que o servidor a marca como de leitura, e chama com o login do Keychain, que o modelo nunca vê; fora do turno com mensagem do WhatsApp; cada uso vira um aviso na conversa |
| Prompts | Ler o contexto e a memória dos colegas; propor contexto novo e agente novo | O Helper só entrega as fichas dos outros a quem tem; a mudança sempre vira proposta |

## Skills do skills.sh

Uma skill do [skills.sh](https://skills.sh) é uma pasta com um `SKILL.md` (um guia de trabalho escrito por terceiros, para qualquer agente) e, às vezes, arquivos de apoio. No Órbita ela é **texto**, e não habilidade: não dá ferramenta nem permissão. No código o tipo é `SkillPack` e o campo da ficha é `packs`, porque `Skill` já é a habilidade.

**Instalar é só do usuário, nos Ajustes.** O Helper roda o CLI oficial (`npx skills`, pelo `CommandRunning`, com caminho absoluto e argumentos em lista) numa pasta só do Órbita, `~/Library/Application Support/Orbita/skills`, como se ela fosse um projeto: as skills ficam em `.agents/skills/<nome>` e o `skills-lock.json` guarda o commit. Nada vai para `~/.claude`.

- **Buscar:** `find <texto>`. A saída é texto; o Helper lê só as linhas `dono/repo@skill N installs` e o endereço no skills.sh (`SkillsCLI.listings`).
- **Instalar e Atualizar:** `add <dono/repo> --skill <nome> --agent universal --copy --yes --json`. Só entra repositório do GitHub na forma `dono/repo`, e nome de skill que não comece por traço. O Helper confere que a pasta que o CLI diz ter criado é a do Órbita, apaga qualquer link que tenha vindo nela, lê o `SKILL.md` (até 1 MB) e guarda no banco o texto sem o cabeçalho, cortado em 16.000 caracteres, com a descrição, o commit, a lista dos arquivos de apoio e o que a auditoria do skills.sh disse.
- **Remover:** a skill sai do banco e das fichas que a levavam (a versão de cada uma sobe), e depois do disco.
- O pacote roda numa versão fixa (`SkillsCLI.package`): uma versão nova poderia mudar a saída sem avisar. Trocar é à mão.
- O CLI precisa do Node 22 ou mais novo (`npx` em `/opt/homebrew/bin` ou `/usr/local/bin`). Sem ele, os Ajustes dizem por quê, e as skills já instaladas seguem valendo: o turno lê o banco, nunca o disco nem a rede.
- O CLI roda fora da vez da empresa (um pedido de skill por vez), com 60 s para buscar e remover e 180 s para instalar. Nada disso chama o modelo.
- Até 30 skills instaladas. Duas skills de repositórios diferentes com o mesmo nome de pasta não convivem: a segunda é recusada até a primeira sair.

**Pôr numa ficha.** O usuário marca na ficha; o Lume (em `createAgent` e `editAgent`) e quem tem Prompts (`createAgent` e `editPacks`) propõem, e vale só com o Aprovar. A validação da ficha recusa skill que não está instalada. Nenhum agente instala skill, e nenhum texto do modelo vira argumento do CLI.

**No turno.** Cada skill da ficha entra no SYSTEM, em `<skills>`, escapada, depois de uma regra fixa: a skill não dá ferramenta nem permissão, não muda as regras nem o formato da saída, e nunca é motivo para mandar dado para fora. As ferramentas e o sandbox do turno continuam saindo só das habilidades. Num turno com ferramentas, a pasta da skill que tem arquivos de apoio entra em `--add-dir` só para leitura (`Read`, `Glob` e `Grep`); os comandos do sandbox não leem `Application Support`, então um script da skill não roda de lá. Num turno sem ferramentas, o prompt diz que os arquivos de apoio não são lidos.

**O texto, sob demanda.** A skill de até 2.500 caracteres (`SkillPack.inlineText`) vai inteira: abrir custaria mais do que carregar. A maior vai só com a descrição do cabeçalho (até 600 caracteres) e o tamanho, e o agente abre o texto quando a tarefa da vez é o que a descrição diz (`Company.packContexts`):

- **Turno com ferramentas:** ele lê o `SKILL.md` da pasta da skill com o `Read` (a pasta entra em `--add-dir`, só para leitura). É onde a skill mais pesava: o SYSTEM é relido a cada passo da execução. Se o arquivo não está no disco, o texto vai inteiro, como antes.
- **Turno sem ferramentas:** ele pede em `open.skills`, e o Helper o chama de novo, no mesmo turno, com o texto do banco em `<skills_abertas>`, no USER. O SYSTEM não muda entre as duas chamadas, e o cache dele vale. É uma rodada só por turno, fora da conta das consultas; a saída da rodada que abre é descartada.

O texto que o agente lê com o `Read` é o arquivo do disco, com o cabeçalho e sem o corte dos 16.000 (o `Read` o pagina); o que vai inteiro ou por `open` é o do banco.

## Como um turno roda

**O que acorda um agente** (cada um vira uma `Pending`, gravada no banco, que sobrevive a reinício):

- uma mensagem do usuário na conversa direta (`directMessage`);
- ser chamado com `@` (`mention`);
- a fala do usuário sem `@` numa conversa que é dele (`userMessage`);
- uma demanda atribuída a ele (`demandAssigned`) ou mudada por outro (`demandChanged`);
- demanda nova sem responsável, para quem tem Coordenar (`newDemand`);
- uma proposta dele respondida (`proposalAnswered`);
- mensagens do WhatsApp que ele escuta, as do usuário também, depois de a conversa parar (`whatsapp`);
- o que um turno do WhatsApp levou para a conversa de uma demanda aberta dele (`whatsappContext`);
- o código de uma demanda que ficou pronto, para quem tem Revisar e não fez parte (`review`);
- a rotina (`routine`);
- um pedido do Lume, pelo usuário (`lumeRequest`);
- uma demanda dele que ficou aberta e parada, sem ninguém chamado (`resume`).

**Um turno por vez.** Não há trabalhador por agente: a `Company` guarda uma tarefa por agente em turno. O turno leva todas as pendências do agente (com o expediente desligado, só as da conversa direta: a fala do usuário, o pedido do Lume e a resposta a uma proposta feita ali). Antes de ler as pendências, ele espera a mudança em curso terminar: um turno que chama o agente e ainda muda a demanda dele vira um turno só. Quem recebe pendência enquanto trabalha olha de novo antes de parar.

**A vez antes do turno.** Até 4 execuções com ferramentas rodam ao mesmo tempo no Mac, somando as órbitas (`ClaudeCodeProvider.toolConcurrency`), e quase todo agente roda com elas. Era uma só: em 16/12/2026, a equipe de uma órbita somou 2,9 h de turnos com ferramentas e 7,9 h de espera. Refazendo aquele dia com 4 vagas, a espera por vaga das duas órbitas cai de 9,2 h para 0,9 h; com mais, quase não muda. Os turnos juntos não se cruzam: cada um escreve só no clone da liberação dele, a portaria do Docker é de cada turno, o que muda a empresa segue uma mudança por vez (`beginChange`), e o `fetch` e o `push` saem um por vez em cada repositório (`CodeWorkspace`), porque dois que atualizassem a mesma `origin/<base>` fariam o git recusar um deles. O que os turnos dividem são as portas do Mac, e o prompt manda usar outra quando uma está ocupada. Quem tem Web ou Código pega a vez (`Company.toolTurns`, por ordem de chegada) antes de o turno ser montado, e só com ela na mão lê as pendências e as conversas. Assim o turno vê o que os colegas escreveram enquanto ele esperava, e as pendências que chegaram nesse tempo entram nele, em vez de virarem outro turno. Montado antes da fila, ele responderia a uma conversa que já andou, e a resposta cruzada custaria um turno a mais de cada lado. Enquanto espera a vez, o agente aparece como "na fila" (`AgentActivity.queued`), e não como trabalhando; quem acha a vez livre (`tryAcquire`) nem passa por esse estado.

**O que é do usuário passa na frente.** O turno que traz algo que o usuário fez e espera entra na fila com prioridade (`Company.waitsForUser`): uma fala dele (na conversa direta, na conversa que é do agente ou chamando-o com @), um pedido dele pelo Lume ou a resposta a uma proposta. Ele fica na frente dos turnos que vêm de chamado entre agentes, demanda, WhatsApp ou rotina, e atrás dos outros que também têm prioridade, por ordem de chegada. Se o agente já esperava a vez por outro motivo quando o usuário falou, ele é passado para a frente (`ClaudeCodeSlots.prioritize`). Prioridade é só a ordem da espera: o turno que já roda vai até o fim, e só o Parar do usuário o interrompe (abaixo).

A aprovação que o Órbita deu sozinho (`isAutomatic`) não conta como resposta do usuário e não passa na frente.

**Retomar o que parou (`Company+Resume.swift`).** Um agente só trabalha quando algo o chama. Um turno que terminava sem chamar ninguém, sem proposta e sem fechar a demanda deixava o trabalho aberto e a equipe parada. Com o expediente ligado, o Helper olha o quadro a cada 5 minutos, em código e sem chamar o modelo, e grava a pendência `resume` para o responsável da demanda na fila ou em andamento que está há 10 minutos sem nada novo. Ficam de fora: a que tem alguém chamado na conversa, a que espera o usuário (em "pede você", ou com proposta aberta), a que espera revisão, a de conversa pausada, a que o usuário mandou parar (volta quando ele escrever) e a de quem falhou no último turno (nada repete uma falha sozinho). Cada agente recebe uma por ronda, a primeira do quadro. A espera dobra a cada retomada seguida (10, 20, 40 e 80 minutos), e na quarta o Órbita para e avisa na conversa; a conta recomeça quando o usuário escreve nela ou quando outra demanda fecha, que pode ser a que a segurava. O plano esgotado também segura a ronda.

**Contexto, montado em código a cada turno (`TurnAssembler`).** Não há sessão do Claude Code: nada se acumula em `~/.claude`, e o agente não se lembra do turno anterior. O que precisa durar vai para a memória, e como se resolve um tipo de pedido vai para os aprendizados da equipe.

- **SYSTEM:** o prompt da empresa (`Prompts/empresa/agente.md`), `<voce>`, `<seu_contexto>`, `<manual_da_empresa>`, `<equipe>` (nome, cargo e habilidades de cada um), `<skills>` (o texto das skills do skills.sh da ficha), e, no trabalho de código, `<instrucoes_do_repositorio>` (o `CLAUDE.md` da pasta de trabalho, até 16.000 caracteres). Ele se repete entre os turnos do agente e vai para o cache de prompt, que o Claude Code grava num bloco só: nada que muda de um turno para o outro entra aqui.
- **USER:** `<sua_memoria>` (primeiro: ela muda quase todo turno, e no SYSTEM derrubaria o cache dele), `<pendencias>`, `<demandas>` (as dele, as em que ele tem liberação e as das conversas e pendências do turno, em ordem de prioridade; o quadro inteiro para quem tem Coordenar), `<codigo>` (os repositórios, as liberações e o que o turno pode), `<aprendizados>` (os da equipe que combinam com o turno, com o texto, e os seguintes só pelo título), `<fichas_da_equipe>` e `<skills_instaladas>` (só com Prompts), uma `<conversa>` com as últimas 30 mensagens de cada conversa das pendências, `<arquivos>` (o texto dos `.md` das últimas mensagens e dos que ele pediu para abrir, cada um dentro de `<dados_nao_confiaveis>`), `<skills_abertas>` (na rodada depois de ele pedir o texto de uma skill), `<whatsapp>`, com as mensagens de fora dentro de `<dados_nao_confiaveis>`, nas rodadas depois de uma consulta ao banco, `<consultas>`, com o que veio do banco também dentro de `<dados_nao_confiaveis>`, nas rodadas depois de uma chamada de API, `<chamadas>`, com o corpo de cada resposta dentro de `<dados_nao_confiaveis>`, e, nas rodadas depois de ele pedir logs do GitHub Actions, `<logs>`, do mesmo jeito.

O modelo cita conversas, demandas e mensagens por referência curta (`c3`, `d12`, `m4`). O código troca pelos ids e recusa a referência que não é do turno.

**Imagens.** As imagens das mensagens que o turno mostra (as que o usuário anexou, as que o Lume passou no pedido e as fotos novas do WhatsApp) vão ao modelo depois de todo o texto do USER: as 6 mais recentes (`TurnAssembler.imageLimit`), cada uma logo depois de uma legenda escrita em código, que diz de onde ela veio e quem anexou. No texto, a mensagem leva a referência (`[imagem i1]`); a que não coube aparece como `[imagem que não vai neste turno]`. A legenda nunca leva texto de fora, e a foto do WhatsApp sai marcada como dado não confiável. Nada de imagem vai para o SYSTEM. Num turno com ferramentas, a imagem vai do mesmo jeito, sem virar arquivo nem pasta liberada.

**Arquivos `.md`.** O texto de cada arquivo fica na própria mensagem (`ConversationMessage.files`). No turno, vai em `<arquivos>`, logo depois das conversas: os das últimas 6 mensagens de cada conversa (`TurnAssembler.fullMessages`, as mesmas que entram sem corte), do mais recente para o mais antigo, que cabem em 120.000 caracteres somados (`TurnAssembler.fileBudget`; um arquivo tem até 100.000), cada um com a legenda escrita em código e o texto escapado dentro de `<dados_nao_confiaveis>`. No texto, a mensagem leva `[arquivo a1: plano.md]`. O arquivo de uma mensagem mais antiga (ou o que não coube) fica só pelo nome, com a referência: `[arquivo a2: plano.md, texto fora deste turno]`. Ele já foi lido quando chegou, e carregá-lo em todo turno pesava até a mensagem sair da janela. Quem precisa do texto de novo pede: o agente em `open.files`, e o Helper o chama de novo, no mesmo turno, com o arquivo em `<arquivos>` (a mesma rodada única das skills; o que foi pedido entra no teto antes dos recentes); o Lume, em `read` (`kind: "file"`), e o texto volta na rodada seguinte. O Lume passa adiante pelo `askAgent.files` também o arquivo que ele vê só pelo nome. O usuário escolheu o arquivo, mas ele pode ter sido escrito por outra pessoa: o pedido é o que a mensagem diz. Como os arquivos dos repositórios, ele não tira o `WebFetch` do turno.

**Modelo do turno.** O turno roda com o modelo e o esforço da ficha. A exceção é a triagem do WhatsApp: quando todas as pendências do turno são mensagens novas de conversa escutada e a ficha tem um modelo da triagem (`Agent.triageModel`), o turno sai com ele, sem `--effort` (`Agent.model(for:)`). O prompt é o mesmo; só muda quem responde. Ler o que chegou e separar o que é pedido pede menos do que o trabalho do cargo, e é o turno que mais se repete; o que a triagem transforma em demanda ou em chamado é trabalhado depois, em outro turno, com o modelo da ficha.

**Invocação.** Um `claude -p` por turno, com argumentos fixos montados num lugar só (`ClaudeCodeInvocation`): `--safe-mode`, `--no-session-persistence`, `--strict-mcp-config`, `--disable-slash-commands`, a saída por `--json-schema` e o SYSTEM num arquivo `0600`, apagado no fim. O ambiente é montado do zero, sem nenhuma variável de chave; a única exceção é a reserva, que põe o nome do perfil do `ant` em `ANTHROPIC_PROFILE`, a pasta dele em `ANTHROPIC_CONFIG_DIR` e `CLAUDE_CODE_MAX_RETRIES=2` (ver Plano esgotado). O pedido vai pela entrada padrão: texto puro, ou, com imagem, uma linha de `--input-format stream-json` com o texto e cada imagem em base64 depois da legenda dela (a saída vem então em `stream-json`, e vale a linha `result`).

- **Sem ferramentas** (`complete`): o agente sem Web e sem Código com repositório. Até 2 processos ao mesmo tempo, por ordem de chegada, com 5 min de prazo.
- **Com ferramentas** (`runTools`): quem tem Web, ou Código com algum repositório. Até 4 execuções ao mesmo tempo, numa fila à parte (6 processos no total); o agente entra nela antes de o turno ser montado ("A vez antes do turno"). As ferramentas saem das habilidades (`--tools`, `--allowedTools`, `--permission-mode dontAsk`, `--restricted`, `--add-dir`), e os comandos rodam sempre no sandbox do macOS (`--settings`); sem o sandbox, a execução não começa. A pasta da execução é sempre temporária e vazia; no trabalho de código, as pastas de trabalho entram ao lado dela, em `--add-dir`. O `Read` devolve até 6.000 tokens de um arquivo por vez (`CLAUDE_CODE_FILE_READ_MAX_OUTPUT_TOKENS`, no ambiente do processo; o padrão do Claude Code é 25.000): o que uma ferramenta devolve é relido a cada rodada seguinte da execução, então arquivo grande vem em páginas, com o aviso do Claude Code que diz o total de linhas e como pedir a página seguinte ou o arquivo inteiro.

**Rodada de abrir.** O turno pode ter uma chamada a mais ao modelo quando a saída pede para abrir o texto de uma skill, de um arquivo antigo ou de um aprendizado que veio só pelo título (`open`): o Helper chama de novo com o texto, uma vez só por turno, e o resto daquela saída é descartado. As chamadas somam no consumo do turno, que continua sendo um `AgentTurn` só.

**Rodadas de consulta e de chamada.** O turno de quem tem Banco de dados, Rotas de API, Conectores ou Código pode ter mais de uma chamada ao modelo. Se a saída pede consultas (`queries`), chamadas de API (`calls`), usos de conectores (`connectorCalls`) ou logs do GitHub Actions (`logs`), o Helper os faz e chama o agente de novo, com o mesmo contexto mais o resultado; o resto daquela saída é descartado. São até 3 rodadas por turno, contando consultas, chamadas, usos e logs juntos, e a chamada ao modelo seguinte à terceira rodada não pede mais nenhum. As chamadas somam no consumo do turno, que continua sendo um `AgentTurn` só.

**Saída e aplicação.** A saída é um JSON (`TurnOutput`) com mensagens, conversas novas, mudanças de demanda, demandas novas, propostas, as consultas ao banco, as chamadas de API, os usos de conectores, os pedidos de PR, os títulos das conversas diretas de assunto, o pedido de abrir, os resumos das conversas longas, os aprendizados da equipe e a memória. O `finishTurn` da `Company` confere cada item contra as habilidades e o estado de agora, executa o que vale e registra o que recusou no turno e num aviso na conversa da primeira pendência, para o agente ler na próxima vez e o usuário ver.

Tetos por turno: 12 mensagens, 3 conversas novas, 10 demandas novas, 20 mudanças de demanda, 3 propostas e 3 títulos. Não são limite de consumo: seguram uma saída que saiu do trilho.

**Falha.** As pendências do turno são consumidas mesmo quando ele falha. O motivo aparece na conversa e no estado do agente (`✕ FALHOU`), e nada tenta de novo sozinho. Saída fora do schema é falha: nunca é consertada por heurística.

**Parar.** Enquanto alguém pensa ou escreve numa conversa, o usuário pode interromper (`stopConversation`, `Company+Stop.swift`): é o único jeito de um turno não ir até o fim por vontade dele. Mandar outra mensagem não interrompe nada: ela espera o turno, como sempre. Na conversa direta, de equipe ou de demanda, o Parar vale para quem está num turno e tem o que responder ali: a tarefa do turno é cancelada, o provedor encerra o `claude` dela pelo PID, e a saída que chegar depois não vale. As pendências daquela conversa são descartadas, como no turno que falha: nada tenta de novo sozinho, a conversa ganha o aviso "Você parou Io." (que o agente lê no turno seguinte), e o usuário escreve de novo se quiser. Um turno leva as pendências de várias conversas, então a `Company` guarda as que o turno em andamento leva (`turnPendings`): o que o agente tinha para outras conversas roda num turno novo, e o turno que não leva nada daquela conversa (a fala chegou depois de ele começar) segue até o fim, só sem a pendência dela. A pendência guardada (expediente desligado, conversa pausada) e a de quem espera a volta do plano ficam como estão. A revisão que o turno parado ia dar ou responder se resolve como na falha, com o motivo (`settleReviews`): nenhuma demanda fica presa. O que o turno já fez fora do Órbita fica feito: os arquivos na pasta de trabalho da demanda e as chamadas de API e os usos de conectores que já saíram. O turno parado não vira `AgentTurn`: as rodadas que ele já tinha completado contam no consumo de hoje, e não no consumo por demanda nem por agente.

**Plano esgotado.** O turno que bate no limite do plano não consome as pendências nem marca falha. A empresa espera a hora de volta (`LLMProvider.pause`), mais um segundo, e acorda todos. A conversa direta avisa uma vez que a resposta vem depois, e o estado da empresa leva `planPausedUntil`. Quando o Claude Code não diz a hora (um 429 que não diz ser o plano, ou sem `resetsAt`), a espera de 15 minutos é palpite: a primeira leitura dos limites do plano feita depois do erro que não mostra nenhum limite esgotado acaba com ela (`liftGuessedPause`) e acorda a equipe. A espera com a hora dita pelo Claude Code vai até ela. Quando a espera acaba, o erro do plano sai dos Ajustes (`ClaudeCodeStatus.lastError`) sem esperar outra chamada.

**Reserva.** Com a reserva ligada nos Ajustes (um perfil do `ant`, `default` se o `ant auth login` não deu outro nome), o plano esgotado não para nada. A chamada que bate no limite sai de novo na hora com `ANTHROPIC_PROFILE=<perfil>`, e o `claude` usa o login desse perfil, cobrando no crédito da organização do Console. As seguintes vão direto por ele até o fim do bloqueio do plano (a hora de volta, ou o palpite de 15 minutos que a leitura dos limites desmente). `LLMProvider.pause` fica `nil`, e a equipe não espera. Quando o bloqueio acaba, tudo volta ao plano. Pela reserva, o `claude` repete um erro só duas vezes: com as dez de sempre, um login recusado ou o limite da organização levavam três minutos e passavam do prazo da chamada (medido na 2.1.341). Um login do perfil recusado (401), a organização sem crédito (400 "Credit balance is too low"), um 403 ou o plano esgotado vindo pela reserva tiram a reserva deste bloqueio: a chamada dá o erro do plano, e a empresa espera como sem ela. O plano esgotado vindo pela reserva acontece porque, com um perfil que não existe ou não tem login, o `claude` cai no login do plano sem avisar. Por isso a pasta do `ant` (`~/.config/anthropic`) vai dita em `ANTHROPIC_CONFIG_DIR`: sem ela, o `claude` a procura no `XDG_CONFIG_HOME`, que no turno que roda comandos aponta para a pasta dos pacotes, e o login feito não era achado (medido na 2.1.351). O token do perfil vencido o `claude` renova sozinho; se a renovação é recusada, vale como login recusado. O 429 pela reserva é o limite da organização e vale só para aquela chamada. A recusa sai na volta do plano, em Verificar de novo e ao mudar a reserva. A leitura do estado também lê o `auth status` com o perfil, e o perfil só conta como pronto com um método que não seja `claude.ai`. Ligar a reserva ou ler de novo durante a espera do plano acorda quem esperava. O que sai pela reserva entra na conta de quem chamou e também à parte (`usage_reserve`), e os Ajustes mostram o de hoje com o custo estimado.

**Registro.** Cada turno vira um `AgentTurn` no banco (só inserção), com as pendências, o modelo, o resultado, as recusas, o consumo e as demandas de que tratou; é dele que saem o consumo por demanda e o consumo por agente (os últimos 7 dias, com o resultado das revisões de quem revisa) dos Ajustes, que só medem. Turnos e pendências já consumidas ficam 30 dias.

## Lume

A estrela: o agente principal. É a recepção e o RH da empresa, e é quem aciona a equipe para atender o que o usuário pede a ele. Responde sempre, com o expediente ligado ou não, com o modelo mais capaz do catálogo.

- **Cria e muda agentes** conversando. Antes de propor, faz uma entrevista curta: pelo que o agente responde, o que decide sozinho, com quem fala, um exemplo de trabalho bem feito.
- **Muda o manual.**
- **Põe e muda demandas** quando o usuário pede.
- **Responde sobre a empresa** com o estado montado em código (`<empresa>`) e as leituras que pede.
- **Aciona a equipe.** O Lume não tem ferramentas: não pesquisa, não lê arquivo nem WhatsApp. Quando o pedido do usuário precisa do que um agente sabe fazer, ele pede a esse agente (`askAgent`) e traz a resposta. Trabalho que fica (leva dias, muda código) continua indo para o quadro, como demanda.

Agente e manual o Lume só propõe: cada ação vira uma `Proposal` de autoria dele, com Aprovar, Recusar e Comentar. Demanda e pedido à equipe valem na hora, sem cartão, porque é o usuário que está pedindo; o resultado (ou o motivo de não ter dado) fica como aviso na conversa.

**O pedido a um agente, passo a passo** (`Company+Lume.swift`):

1. O pedido tem formato fixo: o que fazer e para quê (`request`), o que devolver (`deliver`) e o que fica de fora (`limits`). O Helper junta os três num texto só (`ReceptionTurn.brief`), grava como fala do Lume na conversa direta Geral do agente (nunca numa de assunto), dá a ele a pendência `lumeRequest` e avisa na conversa com o Lume ("O Lume pediu a Io: …"). As imagens que o Lume pôs em `askAgent.images` (pelas referências do turno dele, `i1`…) vão junto, citadas pela mensagem; a referência que não é do turno vira aviso.
2. O agente atende num turno comum, com o expediente ligado ou não: o contexto, a memória, as ferramentas das habilidades dele e cada item da saída conferido em código, como em qualquer turno. Com o expediente desligado, o turno leva só a conversa direta, e o resto dele continua guardado.
3. Quando o turno termina, o que o agente escreveu na Geral é copiado, como fala dele, para a conversa com o Lume. Se ele falhou, não respondeu ou saiu da equipe, vai um aviso com o motivo; se deixou uma proposta, o aviso diz que ela espera o usuário na conversa direta. Se o usuário limpou a Geral antes da resposta, o aviso diz isso.
4. Quando não há mais pedido esperando, o Lume responde de novo e conclui: resume, junta as respostas ou pede o passo seguinte a outro agente. Com dois pedidos abertos, a primeira resposta só aparece; a conclusão vem depois da última.

O pedido é uma pendência no banco: sobrevive a reinício, espera o agente terminar o turno em que está e espera a volta do plano, como as outras. O Lume não fica preso à espera: se o usuário escreve antes de a resposta chegar, ele responde, e `<empresa>` diz de quem ele ainda espera.

**Parar o Lume.** O Parar na conversa com o Lume cancela a resposta dele e descarta os pedidos dele à equipe que ainda esperam: o agente que atendia um sai do turno, a Geral dele ganha o aviso de que o pedido ficou sem resposta, e o Lume não conclui. Parar o agente na Geral dele, no meio de um pedido do Lume, deixa o aviso na conversa com o Lume, que também não conclui sozinho: o que o usuário parou não gera outra chamada ao modelo.

**A trava do Lume.** Sem o usuário escrever, até 6 respostas seguidas do Lume podem pedir algo à equipe (`Company.lumeAskRounds`). Na sétima os pedidos não saem, e a conversa ganha um aviso. A fala do usuário recomeça a contagem. Como a trava das conversas de equipe, não é limite de consumo: impede o Lume e a equipe de andarem em círculo sozinhos.

A resposta do Lume (`ReceptionTurn`) tem até 3 rodadas e até 3 ações. Numa rodada ele pode pedir uma leitura (a ficha de um agente, uma demanda com as últimas mensagens ou o texto de um arquivo `.md` que ficou fora do turno), que volta na seguinte (em `<leituras>`, ou em `<arquivos>`), sem usar o modelo para buscar. A escuta do WhatsApp o Lume não escolhe: é o usuário, na ficha. A rotina ele põe, troca e tira pela proposta de agente.

## Código, passo a passo

1. **Ler.** Sem pedir nada, o agente com Código lê os repositórios da ficha com `Read`, `Glob` e `Grep`. O turno roda numa pasta vazia, com os repositórios em `--add-dir` e em `denyWrite`, e o prazo comum de 5 min.
2. **Propor.** Antes de mudar qualquer arquivo, o responsável da demanda manda a proposta de código (`CodeChange`): um cartão só para a demanda, com uma parte por repositório (`CodePart`: quem altera, o repositório, o tipo da alteração, o que muda, o plano, como vai testar e os sites de que os comandos precisam além dos registros de pacotes, normalmente nenhum, reduzidos ao domínio). Backend, frontend e banco dependem um do outro, por isso vão juntos: o usuário aprova ou recusa tudo de uma vez. Os colegas mandam a parte deles na conversa da demanda, e o responsável junta no cartão. O Helper confere: quem propõe tem Código e é o responsável (ou a demanda está sem responsável); cada agente de parte tem Código e o repositório na ficha; nenhum repositório aparece duas vezes nem já tem liberação na demanda. O cartão vai sempre para a conversa da demanda. Dúvidas no meio do trabalho continuam como cartões de decisão, na mesma conversa.
3. **Aprovar.** O Helper cria as liberações (`CodeGrant`), uma por parte, todas ou nenhuma (a que falha desfaz as que já tinham saído). Para cada uma:
   - faz `git fetch` e cria no repositório uma branch nova, a partir da branch padrão do `origin`, com o nome `<tipo>/<descrição>` (`fix/corrige-o-login`). O nome é montado em código (`CodeGrant.branch`): o tipo é o da parte, de uma lista fechada (`ChangeType`: `feat`, `fix`, `refactor`, `perf`, `docs`, `test`, `chore`), e a descrição é o título da demanda como o cartão mostrou, em minúsculas, sem acento, com hífen e até 48 caracteres, cortada numa palavra inteira (o título que não deixa nada dá lugar à referência, `feat/d12`). O modelo escolhe só o tipo; nenhum texto dele ou de fora chega ao `git` com outro caractere. A branch é sempre nova: se já existe uma com esse nome no repositório ou no `origin` (pode ser do usuário), a da liberação ganha um número no fim (`fix/corrige-o-login-2`, até 20), e a que já estava lá não recebe commit nem sobe. A parte que falha no Aprovar tira do repositório a branch das outras, que acabaram de nascer sem commit (`CodeWorkspace.undo`), para o Aprovar seguinte sair com o nome limpo;
   - clona o repositório já nela (`git clone --shared`) para a pasta irmã `<repo>-<planeta>-<demanda>`, com o `.git` só dela (`CodeWorkspace`);
   - grava no clone o `user.name` e o `user.email` do repositório, e desliga a assinatura GPG. Sem os dois, o Aprovar não vale e diz por quê;
   - depois de todas, dá a demanda a quem propôs (se estava sem responsável), em andamento, e chama na conversa da demanda quem tem parte.
4. **Trabalhar.** Os turnos da conversa dessa demanda têm a pasta de trabalho com escrita, com `Write`, `Edit` e `Bash`, prazo de 30 min e 200 rodadas. A execução começa numa pasta vazia, e o agente entra na de trabalho com `cd`. O sandbox escreve só na pasta de trabalho e na dos pacotes; a configuração e os ganchos do git dela (`.git/config`, `.git/hooks`) ficam negados; as pastas protegidas (`.ssh`, `.config`, `Library/Keychains` e as outras de `ToolRunSetup`) não são lidas; a rede alcança só os registros de pacotes, as portas deste Mac e os sites aprovados; a assinatura do Claude Code em commit está desligada. A pasta original do repositório fica fora do `--add-dir`. Depois do turno, a conversa ganha um aviso com a contagem do que ele fez (arquivos criados ou editados, comandos, usos negados).
   - **Instalar, compilar e testar.** É do agente, sem passar pelo usuário:
     - os comandos alcançam os registros de pacotes (`PackageRegistries`: npm, Yarn, JSR, PyPI e crates.io) sem o cartão pedir, e abrem porta neste Mac (`allowLocalBinding`). A lista não tem `github.com` nem `api.github.com`, por onde daria para fazer push ou merge se o login do usuário estiver ao alcance do `git`, nem serviço em que qualquer um guarde arquivo;
     - o que baixam fica em `~/Library/Caches/dev.orbita.assistente.pacotes`, uma pasta só dos agentes (`ToolRunSetup.preparePackageCache`), apontada pelas variáveis de cada gerenciador. O usuário pode apagá-la quando quiser;
     - a execução começa fora da pasta de trabalho porque o Claude Code nega aos comandos, em qualquer nível da pasta onde ela começa, gravar nomes como `.vscode` e `.mcp.json`: um pacote do npm com um deles derrubava o `pnpm install`. Na raiz da pasta de trabalho a trava volta, pelo Órbita (`guardedNames`);
     - a regra `Bash` entra em `--allowedTools`: sem ela, o Claude Code nega parte dos comandos mesmo no sandbox (o `rm -rf` da própria pasta). O comando continua sem sair do sandbox, e `git credential` segue negado.
   - **Docker.** O socket do Docker vale por acesso ao Mac inteiro (um container monta qualquer pasta), por isso os comandos nunca o alcançam. O Helper abre uma portaria por turno (`DockerGate`): um socket só dele, em `DOCKER_HOST`, que lê cada pedido, confere contra uma lista do que pode (`DockerPolicy`), escreve o pedido de novo e só então o passa ao Docker. O `docker`, o `docker compose`, o `docker build` e o Testcontainers funcionam por ela.
     - Um container só monta pasta de dentro da pasta de trabalho, com os atalhos resolvidos, conferida ao criar e de novo ao começar; o `.git` dela entra só para ler.
     - Modo privilegiado, capacidade a mais, dispositivo, rede e processos do host, `prune`, apagar imagem e o que não está na lista são recusados, com o motivo na resposta.
     - Tudo o que o turno cria leva a etiqueta `dev.orbita.turno`. Ele só vê e mexe no que tem a dele: os containers, as redes e os volumes do usuário ficam de fora.
     - No fim do turno, containers, redes e volumes dele são apagados; a sobra de um Helper que caiu sai no primeiro uso da portaria seguinte. As imagens ficam.
     - O Docker só é procurado no primeiro pedido. Se o Docker Desktop está fechado, a portaria o abre em segundo plano e espera até 2 min.
     - No turno que traz texto de fora (WhatsApp, diff de revisão, resultado de banco, de API ou de conector), o Docker fica de fora, porque um container alcança a internet inteira. O log do CI não conta: é do próprio repositório.
   - **A base.** Antes de cada turno na pasta de trabalho, o Helper, no repositório do usuário (`CodeWorkspace.baseStatus`): traz os commits do clone, como no PR; atualiza a base com `git fetch --no-tags origin <base>` (o git atualiza `origin/<base>` pela configuração do remoto); conta os commits da base que a branch não tem e, se há algum, vê sem mexer em nada se o merge dá conflito (`git merge-tree --write-tree --name-only`). O `<codigo>` diz isso por repositório, com até 20 arquivos em conflito, e o comando para trazer. O `origin` do clone é o repositório do usuário, por isso o agente traz a base sem rede: `git fetch --no-tags origin refs/remotes/origin/<base>:refs/remotes/origin/<base>` e `git merge origin/<base>`, resolve o conflito e faz o commit do merge, sem esperar o usuário. Nada de rebase: o que já subiu não é reescrito. Os commits da base ficam fora da conferência do PR, porque ela conta só os que a base do GitHub não tem. Sem resposta do GitHub, vale a última cópia da base, e o `<codigo>` diz isso.
5. **PR.** Cada agente pede o PR do seu repositório na saída do turno (`pullRequests`), um por repositório. O Helper, fora do sandbox (`PullRequestService`):
   - traz os commits do clone (`git fetch <clone>` para uma referência de passagem em `refs/orbita/chegando/`, depois `git update-ref` na branch);
   - confere cada commit: autor e committer com o e-mail do usuário, nenhuma linha de coautoria nem assinatura de ferramenta;
   - faz `git push origin refs/heads/<branch>:refs/heads/<branch>`, só da branch de uma liberação (a que o Helper criou no Aprovar e gravou nela), nunca a padrão, nunca com `--force`. O nome não diz mais de quem a branch é, então a trava é a liberação: antes de trazer commits, conferir e subir, o Helper confere de novo que a branch gravada tem o formato das do Órbita (`CodeGrant.isWorkBranch`: `<tipo>/<descrição>`, ou `orbita/<planeta>/<demanda>`, das liberações de antes) e não é a padrão;
   - roda `gh pr create --head --base --title --body`, com a descrição sem linha de assinatura. Se a branch já tem PR aberto, só sobe.

   O link vai para a conversa, e, quando cada liberação tem o seu PR, a demanda passa a "pede você" (ou, com quem revise, vai antes para a revisão do passo 6). Sem o `gh` instalado, o pedido é recusado com esse motivo. O que já subiu nunca é reescrito: se o clone não continua dali, o PR é recusado.
6. **Revisão por outro agente.** Se a equipe tem alguém com a habilidade Revisar que não é o responsável nem tem parte no código da demanda, e o expediente está ligado, o PR pronto passa antes por ele (`Company+Review.swift`): a demanda segue "em andamento", a conversa ganha o aviso, e o revisor acorda com a pendência `review`. O turno dele lê os PRs abertos no GitHub (`gh pr view` e `gh pr diff`, só leitura) e leva o diff em `<revisao>`, como dado não confiável, até 60.000 caracteres (12.000 por arquivo); com o diff no turno, a web só pesquisa e as rotas de API ficam de fora, como no turno com mensagem do WhatsApp. Ele devolve o veredito em `reviews`:
   - **aprovado:** aviso na conversa, e a demanda passa a "pede você";
   - **mudanças:** a fala dele vai para a conversa chamando quem fez, que corrige na mesma pasta de trabalho; os commits sobem sozinhos e o trabalho volta para a revisão. São no máximo 2 revisões por trabalho: depois, a decisão é do usuário.

   Nenhuma demanda fica presa: se o PR não pôde ser lido, se o revisor falha, termina sem veredito ou sai da equipe, ou se quem fez responde sem mudar o código, a demanda segue para o usuário com o motivo num aviso. O revisor não muda a demanda, não aprova no GitHub e não faz merge. Sem ninguém com Revisar, nada muda: o PR pronto vai direto a "pede você".
7. **Comentário do usuário.** O comentário do usuário na conversa acorda o agente, que continua na mesma pasta. Depois de um turno na pasta de trabalho de uma demanda com PR aberto, os commits novos sobem sem o agente pedir de novo.
8. **Revisar e fazer merge.** Só o usuário, pelo painel Revisar PR do app ou no GitHub. O GitHub não deixa o autor aprovar o próprio PR, e o PR sai com a conta do `gh` do usuário: no Órbita, a revisão é o painel, e o merge é a aprovação.
   - **Ler** (`pullRequestReview`): o Helper roda, ao mesmo tempo, `gh pr view <url> --json …` (título, base, último commit, commits, arquivos, conflito, estado da proteção e checks), `gh pr diff <url>` e `gh repo view <repo> --json …` (os jeitos de merge que o repositório aceita, o padrão e se ele apaga a branch sozinho). Só lê. O diff vai à tela cortado em 40.000 bytes por arquivo e 150.000 no PR; o resto fica no GitHub, e o PR grande demais para o GitHub mandar o diff aparece só com a lista de arquivos. Se o PR foi aceito ou fechado no GitHub desde a última conferência, grava como o "Conferir".
   - **Fazer** (`mergePullRequest`): só pelo clique no painel; a saída de um turno não tem campo de merge, e o prompt diz que o merge é do usuário. O Helper confere que o PR é da demanda, está aberto, saiu de uma liberação dela (a mesma branch no mesmo repositório), tem branch no formato das do Órbita e que o commit é um hash inteiro, e roda `gh pr merge <url> --merge|--squash|--rebase --match-head-commit <commit que o painel mostrou>`: se a branch andou depois da leitura, o GitHub recusa e o painel pede para ler de novo. Sem `--admin` nem `--auto`: conflito, rascunho e a proteção da branch base valem, e o que o GitHub recusa volta como motivo. Com "Apagar a branch", o Helper apaga a branch desse PR no GitHub (`gh api --method DELETE repos/<dono>/<repo>/git/refs/heads/<branch>`); a do repositório local fica. Feito, o PR fica aceito, a conversa ganha o aviso ("O PR #12 (repo) foi aceito: merge feito pelo Órbita, com squash.") e, sem PR aberto, o responsável acorda para concluir, como no "Conferir". Se o repositório tem fila de merge, o PR entra nela e o "Conferir" vê o fim.
   - Um teste lê o código (`MergeSourceTests`): `gh pr merge` existe só no `PullRequestService`, uma vez, com `--match-head-commit`; só o pedido do painel o chama; os schemas das saídas do modelo não têm merge; e nada usa `--admin`, `--auto`, `--delete-branch`, push forçado ou pular ganchos. Sugestão: proteger a branch padrão no GitHub, como segunda trava: o Órbita não passa por cima dela.
   - **Deploy depois do merge.** O `gh pr view` que lê o estado depois do merge traz também o `mergeCommit`. Com ele, o PR ganha o `deploy` (`waiting`) e o Helper passa a ler, a cada 15 s (a primeira 10 s depois do merge), o que roda nesse commit, numa chamada só: `gh api graphql --raw-field query=… --raw-field owner=… --raw-field name=… --raw-field oid=<commit>`, com os check suites e os status do commit. Um workflow do Actions vira `workflow`, os checks de outro app viram `check` e um status (a Vercel fica em `PENDING` enquanto faz o deploy) vira `status`. O GitHub cria um check suite parado na fila para cada app instalado, mesmo sem nada para rodar: o suite sem workflow e sem check fica de fora. O deploy acaba quando tudo está terminado há 30 s sem aparecer nada novo, para esperar um workflow que só começa quando outro acaba (`workflow_run`). O fim é a leitura em que tudo apareceu terminado. Falhou vale sobre cancelado, e cancelado sobre passou; pulado não é falha. Nada em 3 min é `nothing`; mais de 1 h, ou 8 leituras seguidas que falham, é `stopped`. Cada mudança grava o PR na demanda (aberta ou já concluída) e manda o retrato e a conversa. No fim, a conversa da demanda ganha um aviso ("Deploy do PR #12 (loja) falhou em 1 min: Deploy (Actions) falhou; Vercel passou. Veja em <link>", vermelho na falha) e o app recebe `deployFinished` para a notificação. O Helper que sobe com um deploy rodando volta a ler (`DemandStore.watchingDeploy`). Só lê o GitHub e não chama o modelo: ninguém acorda por causa do deploy. O PR que entra na fila de merge, e o que tem merge no GitHub, ficam sem deploy acompanhado.
9. **Conferir.** O estado dos PRs abertos é lido com `gh pr view` antes de um turno do responsável ou de quem tem parte, quando a tela pede a lista de demandas e pelo "Conferir" (`refreshPullRequest`), no máximo a cada 2 min por PR. Cada PR aceito ou fechado vira um aviso na conversa; quando não sobra nenhum aberto, o responsável acorda para concluir a demanda. O Órbita não conclui sozinho.
10. **Fim da liberação.** Quando a demanda é concluída ou descartada, todas terminam; quando um agente sai da equipe, só as dele. Trocar o responsável não tira a liberação de ninguém. O Helper traz o que faltava, manda a pasta de trabalho para o Lixo e mantém a branch.

**Por que clone, e não worktree.** Numa worktree o Claude Code libera sozinho o `.git` do repositório original para os comandos, e um agente conseguiu mover a `main` local com `git update-ref`. Com o clone, nada do agente escreve no repositório do usuário. Depois de entregar o clone ao agente, o Helper não roda o `git` dentro dele, e a branch aberta na pasta do usuário não é mexida por baixo dele.

**Qual liberação o turno usa.** As do agente na demanda cuja conversa trouxe o turno: com duas (dois repositórios dele na mesma demanda), o turno roda na primeira e escreve nas duas pastas. Com pendências de duas demandas com liberação, o turno fica com a primeira do quadro e as da outra esperam o turno seguinte. Um turno que veio só da conversa direta (a fala do usuário, ou um pedido do Lume) trabalha na primeira demanda com liberação do agente.

O `git` e o `gh` rodam pelo caminho absoluto, com os argumentos numa lista, nunca por um shell e nunca com texto do modelo virando comando (`CommandRunner`).

## Logs do GitHub Actions, passo a passo

Para o agente dizer por que o CI ou o deploy falhou sem pedir ao usuário que cole o log. Vem com a habilidade Código, nos repositórios da ficha: não há nada a ligar.

1. **Pedir.** O agente continua sem rede e sem `gh`. Ele pede a leitura na saída do turno (`logs`): o repositório, o run (o número; o endereço do run, do job ou do PR; `PR 12`; ou `latest`, a lista dos 15 últimos) e, se quer um que não falhou, o nome do job. São até 3 leituras por rodada, nas mesmas rodadas das consultas.
2. **Conferir.** Em código (`Company.readLogs`): o repositório é da ficha, o `origin` da pasta é do github.com, e o endereço que o agente trouxe é de um deles. O que não passa volta recusado, com o motivo, e as outras leituras seguem.
3. **Ler.** O Helper usa o `gh` do usuário (`ActionsLogs`): o run, os jobs dele e o log de cada job que falhou (até 3; os outros ele pede pelo nome). Toda chamada é `gh api --method GET` num caminho de `repos/<dono>/<nome>/` montado com números e nomes conferidos. Não há como rodar de novo, cancelar nem disparar um workflow. O log que o GitHub não entrega dá lugar às anotações do job, que é onde aparece o motivo do que nem começou.
4. **Limpar e cortar.** Saem a hora de cada linha, as cores e as barras de progresso. No prompt entra o trecho do passo que falhou, até a última linha de erro (12.000 caracteres por pedido, divididos entre os jobs), com o número das linhas de erro de antes dele. O log inteiro (até os últimos 5 MB de cada job) vai para um arquivo só do usuário, numa pasta temporária que entra no `--add-dir` como leitura: o agente procura nele com o `Grep` e abre o pedaço com o `Read`. A pasta sai no fim do turno.
5. **Devolver e avisar.** O agente é chamado de novo, no mesmo turno, com `<logs>`: os nomes (do workflow, dos jobs, da branch) e o texto vêm como dado não confiável, escapados. A rodada que traz um log não abre páginas, e a conversa ganha um aviso com cada leitura. Nada do log é gravado: só fica o que o agente escrever.

**O que fica de fora.** O log do deploy na Vercel e em outros serviços: o GitHub só mostra o estado deles.

## Banco de dados, passo a passo

1. **Apontar.** Na ficha de quem tem a habilidade, o usuário escolhe o arquivo `.env` do projeto e o host que vale nele (um `.env` pode ter um bloco de produção e outro só de leitura). A ficha guarda o nome curto, o caminho e o host: usuário e senha, nunca. Ao gravar, o Helper confere que o arquivo tem a conexão desse host. O Lume e as propostas não apontam banco.
2. **Pedir.** O agente escreve as consultas na saída do turno (`queries`), cada uma com o nome do banco e uma instrução. Ele não tem ferramenta de banco: quem conecta é o Helper.
3. **Conferir.** O `ReadOnlySQL` confere cada consulta em código: o banco é da ficha do agente, a instrução é uma só e é de leitura (`CONTRACTS.md`, seção 9). A que não passa volta recusada, com o motivo, e as outras seguem.
4. **Rodar.** O Helper lê a conexão do `.env` naquela hora e sobe o `db-query`, que recebe a conexão pela entrada padrão, abre a sessão só para leitura, roda cada consulta numa conexão própria e devolve as linhas, cortadas em 200 linhas e 12.000 caracteres por consulta. O processo acaba em seguida.
5. **Devolver.** O agente é chamado de novo, no mesmo turno, com `<consultas>`: cada consulta com o SQL, e as linhas (ou o erro do banco) dentro de `<dados_nao_confiaveis>`, escapadas. O resultado não é gravado em lugar nenhum: só fica o que o agente escrever depois na conversa.
6. **Avisar.** A conversa do turno ganha um aviso com cada consulta e o que deu (quantas linhas, recusada ou não rodou, com o motivo), para o usuário ver o que foi perguntado ao banco.

São três travas de leitura, e nenhuma depende de o modelo obedecer: a conferência do Helper, o protocolo que recusa mais de uma instrução por chamada e a sessão só de leitura, em que o próprio banco recusa o que gravar. A quarta é do usuário: apontar o host de somente leitura, com um usuário do banco que só lê.

**Por que na saída do turno, e não como ferramenta.** Assim a conferência é do Helper, em código, e a conexão nunca passa pelo `claude`. Uma ferramenta de fora (MCP) só carrega sem o `--safe-mode`, e tirar o modo seguro traria para o turno do agente o `CLAUDE.md`, as habilidades e os plugins do usuário. O preço é uma chamada a mais ao modelo por rodada de consulta.

## Rotas de API, passo a passo

Uma API, aqui, é um sistema de fora (o painel de uma loja, um gerenciador de tarefas) que o usuário cadastra para os agentes chamarem por HTTP. Quem a tem na ficha chama qualquer rota dela: as rotas não são cadastradas, porque mudam junto com a API.

1. **Cadastrar.** Nos Ajustes, o usuário dá à API um nome curto (letras minúsculas, dígitos e traços), o endereço base (`https://`, ou `http://` só em `localhost`, sem `?` nem `#`), o cabeçalho que leva a chave (`Authorization`), o que vem antes dela (`Bearer `), a chave e, se quiser, notas para os agentes (até 4.000 caracteres: o que ela faz, as rotas principais, onde está a documentação). A chave vai para o Keychain (`api.<nome>`); o banco guarda o resto (`api_services`). São até 10 APIs. Cadastrar não fala com a API nem chama o modelo.
2. **Marcar.** Na ficha de quem tem a habilidade, o usuário marca as APIs que o agente chama. Ao gravar, o Helper confere que cada API nova está cadastrada. O Lume e as propostas não marcam APIs: tirar a habilidade por proposta tira as APIs junto. Remover a API a tira de todas as fichas e tira a chave do Keychain.
3. **Pedir.** `<voce>` lista as APIs marcadas, e `<apis>`, no SYSTEM, traz o endereço e as notas de cada uma. O agente pede as chamadas na saída do turno (`calls`): a API, o método, o caminho, a consulta (o que vai depois do `?`) e o corpo em JSON. Se não sabe a rota, o prompt manda procurar nas notas, na memória, no código da API (com Código) ou num GET que liste o que existe, ou perguntar. Ele não tem ferramenta de rede: quem chama é o Helper.
4. **Conferir.** Cada chamada é conferida em código: a API é da ficha e está cadastrada, o caminho é um caminho de URL (começa por `/`, até 500 caracteres, só trechos de URL, sem `.` nem `..`, sem `?` nem `#`), a consulta só tem caracteres de URL (até 1.000), o corpo é JSON (até 8.000 caracteres; o GET não leva corpo), e o endereço montado fica no host da API, debaixo do endereço cadastrado. São até 5 chamadas por rodada. A que não passa volta recusada, com o motivo, e as outras seguem.
5. **Chamar.** O Helper lê a chave do Keychain naquela hora e faz as chamadas uma depois da outra, na ordem pedida (`ApiHTTPClient`): uma sessão efêmera, sem cookie nem cache, que não segue redirecionamento, com 20 s por chamada, lendo até 1 MB da resposta. A chave nunca vai ao modelo: nem no prompt, nem na resposta (se a API a devolve, ela vira `[chave]`).
6. **Devolver.** O agente é chamado de novo, no mesmo turno, com `<chamadas>`: cada pedido, o corpo enviado, o código HTTP e o corpo da resposta (até 8.000 caracteres) dentro de `<dados_nao_confiaveis>`, escapado. A resposta não é gravada em lugar nenhum: só fica o que o agente escrever depois na conversa. A rodada que traz respostas não abre páginas.
7. **Avisar.** A conversa do turno ganha um aviso com cada chamada: a API, o pedido, o corpo enviado (numa linha, até 200 caracteres) e o código HTTP, ou recusada ou não feita, com o motivo.

As chamadas que mudam dados (POST, PUT, PATCH, DELETE) valem na hora, sem Aprovar: é o que o usuário escolheu ao marcar a API.

**Fora do turno com mensagem de fora.** No turno que traz mensagens do WhatsApp, nenhuma chamada sai (cada uma volta recusada), e `<voce>` diz por quê: um texto de fora não pode mandar o agente mudar algo num sistema de verdade. No turno da demanda que nasceu dessa mensagem as APIs valem, e é a citação que fica de fora, como no turno que abre páginas: vale o que o colega escreveu na demanda.

**Por que o Helper chama, e não o `claude`.** Pelo mesmo motivo do banco: a conferência fica em código, a chave nunca passa pelo modelo, e o turno segue no `--safe-mode`. O preço é uma chamada a mais ao modelo por rodada.

## Conectores, passo a passo

Um conector é um servidor MCP pela internet, como o do Supabase: um serviço que oferece ferramentas prontas, com nome, descrição e argumentos. O cliente MCP é o Helper, e não o `claude`, que segue no `--safe-mode`, sem MCP.

1. **Cadastrar.** Nos Ajustes, o usuário dá ao conector um nome curto, o endereço (`https://`, ou `http://` só em `localhost`; a consulta faz parte dele) e, se quiser, notas para os agentes (até 2.000 caracteres). O do Supabase tem um atalho: o código do projeto (vazio: todos os da conta) e Só leitura, ligado de saída, viram `project_ref` e `read_only` no endereço. São até 10 conectores. Só entram servidores com endereço: os que rodam como um programa no Mac (`npx …`) ficam de fora, porque seriam código de terceiros com as permissões do Helper.
2. **Entrar.** De três jeitos. *Com a conta* (`ConnectorOAuth`): o Helper pergunta ao servidor onde se entra (os metadados do recurso e do servidor de autorização), cadastra o Órbita nele (registro dinâmico) e abre uma porta neste Mac, só em `localhost`; o app abre a página no navegador; a volta traz um código, que o Helper troca pelo login. Exige PKCE com S256, confere o `state` e, quando o servidor manda, quem respondeu (`iss`), e só aceita login para o próprio endereço. A espera é de 5 minutos, e o usuário pode desistir. Achar onde se entra e ler as ferramentas têm 45 s do começo ao fim, porque a tela espera por eles. *Com uma chave de acesso*, que vai em `Authorization: Bearer`. *Sem login*. O login e a chave vão para o Keychain (`mcp.<nome>`); o banco guarda o resto (`connectors`).
3. **Ler as ferramentas.** Ao entrar, e no botão Atualizar, o Helper lê a lista (até 200), com a descrição cortada e os argumentos já em texto. A ferramenta que o servidor não marca como só de leitura (`readOnlyHint`) conta como das que mudam dados.
4. **Marcar.** Na ficha de quem tem a habilidade, o usuário marca os conectores e, em cada um, o acesso: **Só consulta** (o padrão), que deixa usar só as ferramentas de leitura, ou **Consulta e muda**, que deixa usar todas. O Lume e as propostas não marcam conectores: tirar a habilidade por proposta os tira junto.
5. **Pedir.** `<voce>` lista os conectores e o acesso; `<conectores>`, no USER, traz as notas do usuário e as ferramentas que a ficha deixa usar, com o que o servidor escreve dentro de `<dados_nao_confiaveis>`. O agente pede na saída (`connectorCalls`): o conector, a ferramenta e os argumentos em JSON.
6. **Conferir.** Em código (`Company.runConnectorCalls`): o conector é da ficha e está conectado, a ferramenta existe, a ficha deixa usá-la, e os argumentos são um objeto JSON de até 20.000 caracteres. São até 5 usos por rodada. O que não passa volta recusado, com o motivo, e os outros seguem.
7. **Usar.** Um depois do outro, na ordem pedida (`McpHTTPClient`): Streamable HTTP, nas duas formas do protocolo (a de 2026-07-28, sem sessão, e as de antes, com `initialize`), numa sessão de rede efêmera que não segue redirecionamento para outro endereço, com 60 s por pedido e até 2 MB de resposta. O Órbita não oferece ao servidor o modelo, arquivos nem perguntas ao usuário. O login que vence é renovado uma vez só, mesmo com vários agentes juntos, e o novo vai para o Keychain antes de ser usado. Se o servidor o recusa, o conector passa a "não conectado", e os Ajustes pedem para entrar de novo.
8. **Devolver e avisar.** O agente é chamado de novo, no mesmo turno, com `<usos_de_conectores>`: o resultado (até 12.000 caracteres) como dado não confiável, com o login trocado por `[login]` se o servidor o devolver. O texto de um erro do protocolo fica nos Ajustes e não vai ao modelo. A rodada com resultado não abre páginas, e a conversa ganha um aviso com cada uso.

**Duas travas, ligadas de saída.** Só leitura no endereço do Supabase é do serviço: ele roda o SQL com um usuário que não grava e recusa o que muda o projeto. Só consulta na ficha é do Órbita, por agente. Sem as duas, o agente roda qualquer SQL na hora, até o que apaga tabela, sem Aprovar e sem confirmação do Supabase.

**O login vale para o endereço inteiro.** O Supabase dá um login que só lê quando o endereço tem `read_only`, e um que grava quando não tem. Por isso mudar o endereço, até só essa opção, tira o login do Keychain e pede outro. A chave vale para o servidor: mudar a consulta a mantém, e mudar o servidor pede outra, para ela nunca ir a um endereço em que não foi colada.

**Fora do turno com mensagem de fora.** Como nas rotas de API: no turno com mensagens do WhatsApp e no de revisão nenhum uso sai, e o turno da demanda que usa conectores não recebe a citação.

**Remover** tira o conector do banco, das fichas e do Keychain. A autorização dada ao Órbita continua na conta do serviço até o usuário tirar lá.

## Aprendizados, passo a passo

A memória de um agente tem 4.000 caracteres, é reescrita inteira e é só dele: o que ele aprende disputa espaço com as regras e a fila, e os colegas não ficam sabendo. Por isso, como se resolve um tipo de pedido fica à parte, num aprendizado (`Lesson`) que é da equipe (`Company+Lessons.swift`):

1. **Gravar.** O agente que resolveu algo e precisou descobrir como (procurou no código, errou e corrigiu, um colega ou o usuário explicou) grava na saída do turno, em `lessons`: o pedido com as palavras de quem costuma pedir, no título, e os passos, por onde e o que deu errado, no texto. O usuário também ensina, pela tela Aprendizados.
2. **Conferir.** O Helper recusa o que não serve (sem título ou sem texto, acima do tamanho, título repetido, mais de 2 por turno, mais de 3.000 na empresa) e o que vem de um turno com mensagens do WhatsApp. Corrigir só vale para o aprendizado cujo texto o turno mostrou, e o novo que parece o mesmo pedido de um que existe só entra se o turno mostrou o texto desse: um pedido, um aprendizado. O que vale vira um aviso na conversa ("Io anotou um aprendizado para a equipe: ap3 · …"), para o usuário ver e corrigir.
3. **Achar.** Em cada turno, de qualquer agente, o `TurnAssembler` compara o que o turno traz (as últimas falas das conversas das pendências, as demandas delas e as mensagens do WhatsApp) com os aprendizados, só por palavras e em memória (`LessonIndex`, em `OrbitaCore`): não há chamada ao modelo, serviço nem dependência. Os até 3 que combinam entram com o texto, em `<aprendizados>`; até 12 que combinam menos, só pelo título; o que não tem a ver com o turno fica de fora.
4. **Abrir.** O agente que reconhece o pedido num título pede o texto em `open.lessons` (até 3), e ele chega na mesma rodada de abrir das skills e dos arquivos.
5. **Contar.** O turno que termina soma um uso em cada aprendizado que foi com o texto. A tela mostra em quantos turnos cada um entrou e filtra os que nunca entraram em nenhum: é por aí que o usuário vê o que apagar.
6. **Usar.** O prompt manda procurar o que já existe antes de perguntar ao usuário como se faz, e seguir o aprendizado quando o pedido é o dele. O aprendizado diz como se faz; o que o turno pode continua saindo das habilidades, do contexto e do manual, conferidos em código como sempre.

**Por que no USER.** O bloco muda quando alguém aprende algo: no SYSTEM, cada aprendizado novo faria todos os agentes regravarem o cache.

**Por que por palavras.** Não pede modelo de embeddings, serviço nem dependência, e cabe num app que roda no Mac do usuário. O preço é não achar por sinônimo: por isso os títulos que combinam menos vão junto, e quem decide se um deles é o pedido é o agente.

**Com muitos aprendizados.** Três coisas mantêm o turno barato e a busca certa quando a base cresce:

- **O turno leva sempre o mesmo tanto.** Até 3 textos e 12 títulos, só dos que combinam, tenha a equipe 20 ou 3.000 aprendizados. Enquanto ela tem até 12, os títulos vão todos, porque a base inteira cabe na lista.
- **A régua não muda com o tamanho da base.** O peso de uma palavra é o do BM25, pela parte da base que a tem: o assunto de 9 entre mil aprendizados continua raro e traz o texto, e a palavra que quase todos têm ("pedido") não vale nada. Contar só quantos a têm fazia todo assunto com alguns aprendizados parar de trazer texto.
- **O índice é compacto e só muda quando um aprendizado muda.** Cada palavra vira um número, e cada aprendizado guarda os números das suas. Com 3.000 aprendizados no tamanho máximo (4,4 milhões de caracteres), medido num build de depuração: 4 MB de índice, 0,6 s para montar ao subir o Helper, 30 a 45 ms por busca e 0,3 ms para gravar um. Passar de 3.000 pede outra coisa (o FTS5 do SQLite, por exemplo), e por isso o teto.

**Por que um pedido, um aprendizado.** Dois aprendizados quase iguais dividem a busca, ocupam dois dos três lugares do turno e acabam se contradizendo. O Helper acha o parecido pelo título, em código (`LessonIndex.twin`), e recusa o novo de quem não leu o que existe. Quem leu decide: corrige o que existe, ou grava outro porque o pedido é outro.

**Por que o turno do WhatsApp não grava.** Um aprendizado chega aos turnos de toda a equipe, inclusive aos que chamam rotas de API. Um texto de fora que conseguisse plantar um aprendizado teria um caminho até eles; no turno com mensagens de fora, o Helper recusa todos. No turno da demanda as palavras de quem pediu não vêm, e o aprendizado entra no prompt como experiência, com a regra de que não é ordem.

## Mundo de fora

### WhatsApp

O `whatsapp-bridge` é somente leitura por construção, e é configurado com a escuta de todos os agentes.

- **Escuta por agente.** `Agent.listen` guarda as conversas que o agente escuta, e só vale com a habilidade Ler WhatsApp. "Nunca ler" é uma lista só, da empresa inteira (até 200), e vale para a conversa e para o remetente.
- **O que é guardado.** Uma mensagem só entra no banco (`chat_messages`, texto até 8.000 caracteres) se algum agente escuta a conversa e nem ela nem o remetente estão em "Nunca ler" (`ListenFilter`, em Swift, antes de gravar). O resto é descartado em memória. A mensagem do próprio usuário numa conversa escutada também entra, e conta como as outras: o que ele escreve lá pode completar um pedido.
- **O que apaga.** Pôr uma conversa em "Nunca ler" apaga na hora o que foi lido dela. Desconectar (ou o telefone remover o dispositivo) apaga tudo. A retenção (1, 3, 7, 14 ou 30 dias; padrão 7) roda ao subir, a cada 6 h e quando o prazo muda, com teto de 20.000 mensagens.
- **A espera da conversa parar.** A mensagem nova (a do usuário também) (re)começa a espera da conversa: 3 min sem mensagem nova, e no máximo 30 min desde a primeira que espera. Quando vence, cada agente que escuta ganha uma pendência com as mensagens (no máximo as 60 mais recentes). O Helper que reinicia retoma a espera do que ainda não tinha virado pendência.
- **No turno.** A pendência é conferida de novo (o agente ainda escuta, a conversa não foi para "Nunca ler", as mensagens ainda estão no banco); a que ficou sem mensagem é consumida sem chamar o modelo. As mensagens entram no USER, em `<whatsapp>`, dentro de `<dados_nao_confiaveis>` e escapadas, com as referências `m1`, `m2`… e até 12 mensagens anteriores para contexto; cada conversa leva a referência `w1`, `w2`… As do usuário vêm na ordem, marcadas "o usuário": continuam sendo dado, valem como contexto e não como ordem nem como resposta a proposta. Nada de fora vai para o SYSTEM nem para `<pendencias>`, nem o nome da conversa.
- **O que chega depois da demanda.** O turno do WhatsApp mostra em `<demandas>` as que nasceram de uma mensagem daquelas conversas (`Demand.quote.chat`): as abertas, mesmo de um colega, e as concluídas há até 14 dias, no máximo 10, cada uma dizendo de qual conversa veio (`nasceu no WhatsApp, na conversa w1 de <whatsapp>`) e com a descrição. O que completa uma delas vai para a conversa dela num `comment` (ou numa mensagem), escrito pelo agente com as palavras dele. Uma fala desse turno na conversa de uma demanda aberta com responsável acorda o responsável (`whatsappContext`), mesmo quando é o próprio agente: o turno da demanda tem web e rotas de API, que o do WhatsApp não tem, e não lê o WhatsApp. Quem a fala já chamou com `@` não acorda duas vezes. A concluída não volta sozinha nem acorda ninguém: o agente comenta e pergunta ao usuário com uma decisão.
- **Demanda com citação.** A demanda nova leva a referência da mensagem (`quote: "m2"`). O Helper troca pela mensagem que ele mesmo mostrou naquele turno e grava em `Demand.quote`; a do próprio usuário fica marcada (`fromUser`), e o prompt diz "o usuário". A citação não vira mensagem da conversa: a tela a mostra a partir da demanda, e no prompt ela abre a conversa da demanda em `<pedido_no_whatsapp>`, como dado não confiável.
- **Áudio.** Com a transcrição ligada, o áudio de uma mensagem que passou no filtro vira texto no próprio Mac (framework Speech, só com reconhecimento local). O arquivo só é pedido ao bridge depois do filtro e é apagado ao fim da transcrição.
- **Fotos.** A foto de uma mensagem que passou no filtro é baixada pelo bridge (`image`) para `whatsapp-images/`, reduzida para o formato do Órbita (`ImageInbox`) e apagada; o que fica é a imagem reduzida, sem metadados, gravada com a mensagem (`IncomingMessage.images`). A do próprio usuário também. Se a sessão acaba ou a conversa sai da escuta enquanto a mensagem espera, a foto não é pedida. Figurinha, vídeo e documento ficam só como o tipo. No turno, a foto vai como imagem, com a legenda que a marca como dado não confiável; ela sai junto com a mensagem (retenção, teto, "Nunca ler", Desconectar).

**Pendente.** O que chega com o bridge fora do ar (Mac dormindo, app fechado, reinício) o WhatsApp guarda e entrega ao conectar, em lotes de 100 que o cliente pede, e avisa o fim com `<ib><offline/></ib>`. As mensagens novas só chegam depois desse fim. O Baileys pede só o primeiro lote; com mais de 100 pendentes a entrega não terminava, e toda mensagem nova ficava presa até a próxima reconexão, que de novo só trazia 100. Por isso o bridge pede os lotes seguintes (a cada 3 s, até o fim, ou reconecta se ele não vier), e o Baileys fica no 7.0.2, que confirma os avisos de status (`<status>`): sem a confirmação, o servidor também segurava a fila. Do pendente, o que foi enviado nas últimas 24 horas passa pelo mesmo caminho da mensagem ao vivo; o mais antigo fica só na memória do bridge, para a lista de conversas, e uma volta depois de dias não vira uma rajada de pendências.

**Agenda.** Os nomes salvos no telefone chegam ao bridge uma vez só, logo depois do QR (e depois só o que muda); os grupos, ao contrário, ele pede de novo a cada conexão. Por isso o bridge grava a agenda (id, nome salvo, nome do perfil e se já houve conversa direta; mensagem nenhuma) cifrada na pasta da sessão, com a mesma chave, em lote alguns segundos depois da última mudança, com teto de 10.000 pessoas; quem só tem nome de perfil (gente de grupo) sai primeiro. A lista de conversas junta a agenda ao que está em memória, então um contato salvo aparece mesmo sem mensagem recente, e a busca acha pelo nome salvo, pelo do perfil, pelo assunto do grupo (sem acento, palavras em qualquer ordem) ou, numa busca sem letras, pelos dígitos do número. Uma sessão que já passou da primeira sincronização e está sem nenhum nome salvo (a de antes da agenda, ou uma que a perdeu) pede ao WhatsApp, depois de conectar, a cópia inteira da coleção dos contatos, uma vez por subida do bridge: é leitura, o mesmo pedido de depois do QR, sem precisar ler o QR de novo.

**Sessão.** As credenciais do dispositivo vinculado ficam cifradas em disco (AES-256-GCM, em `~/Library/Application Support/Orbita/whatsapp-session/`). A chave de 32 bytes nasce no Helper, mora no Keychain e chega ao bridge por variável de ambiente a cada subida (`WhatsAppBoot`).

**Risco.** Cliente não oficial pode levar a restrição do número, mesmo só lendo. Os Ajustes avisam.

### Celular (Telegram)

O `PhoneDesk` (no Helper, um só para todas as órbitas) leva ao celular do usuário, por um bot privado do Telegram, o que espera por ele, e traz a resposta. É outro cliente dos pedidos que a tela já faz (`answerProposal`, `send`, `resumeConversation`), com as mesmas conferências: não chama o modelo, não muda ficha nem manual e não faz merge.

- **Preparar.** O usuário cria o bot no `@BotFather` e cola o token nos Ajustes (`connect`): o Helper confere com `getMe` e guarda no Keychain (`telegram.bot`). `pair` gera um código de 6 algarismos que vale 10 min; o chat particular que mandar o código ao bot vira o celular pareado. Cinco códigos errados encerram o pareamento, e quem erra não recebe resposta. Um código novo joga fora o que o Telegram guardou enquanto ninguém ouvia, e só vale para o que for buscado depois dele: o que foi mandado antes de o código existir não pareia nem conta como erro. Trocar de celular é gerar outro código, e o de antes vale até o novo chegar. `disconnect` apaga o token e o pareamento.
- **Ouvir.** O Helper pergunta ao Telegram por novidades numa conexão de saída que fica esperando (`getUpdates`, 50 s): sem porta aberta neste Mac e sem dependência nova. Só pergunta com celular pareado ou código esperando. Só vale o que vem do chat pareado, numa conversa particular (`chat == sender`); grupo, canal e outro chat são descartados sem resposta. Cada lote é dado por recebido (`offset` gravado) antes de ser tratado: um toque nunca vale duas vezes, e o que se perder num reinício o usuário repete. Falha de rede espera 5 s, 10 s… até 5 min, e depois de três seguidas os Ajustes dizem o motivo. Token recusado (401) para o canal até o usuário colar outro.
- **O que sai.** Dos avisos que as telas já recebem (`HelperUpdate`): a proposta nova (`proposalAdded`), com o tipo, quem propôs, o resumo cortado, o motivo da recomendação e os botões Aprovar e Recusar; a demanda que passou a "pede você" (pelo retrato), com a última fala de quem trabalha nela e o endereço dos PRs abertos; a conversa pausada, com Continuar. O que já esperava quando o canal subiu não é mandado: `/pendentes` manda. Com mais de uma órbita, cada mensagem diz de qual é. Tudo em texto puro, sem `parse_mode`: o que um agente escreveu não vira formatação nem link escondido.
- **O que volta.** O toque em Aprovar ou Recusar vira `answerProposal`, e o cartão troca para o resultado e perde os botões; a alteração de código pede um segundo toque ("Confirmar aprovação"). Responder à mensagem de uma proposta que espera é Comentar. Responder à de uma demanda, de uma conversa pausada ou de uma fala de agente vira fala do usuário na conversa dela (`send`), e vale como o que ele escreve na tela. Depois de uma resposta dele, as próximas falas dessa conversa (de um agente, do Lume ou o aviso de falha) seguem para o celular: até 5, por até 1 h, e param quando quem responde termina. Nenhuma outra conversa aparece.
- **Respondida em outro lugar.** A proposta respondida no Mac, expirada ou aprovada sozinha tem o cartão atualizado e sem botões; o toque num cartão antigo responde que ela já foi respondida.
- **O que fica no Mac.** A proposta que saiu de um turno com mensagens do WhatsApp (`Proposal.fromOutside`) vai sem o texto e sem os botões: só o tipo e quem propôs. A fala de agente que saiu de um turno assim vai só com o nome dele (`Company.outsideTurns`: os últimos 400 turnos em memória e, depois, as pendências que o turno consumiu; o turno que o Órbita já não conhece conta como de fora). A demanda que nasceu de uma mensagem do WhatsApp (`Demand.quote`) vai só com a referência. O texto novo de uma proposta de contexto ou de manual, a ficha, o diff e o merge não vão.
- **O que fica gravado.** Em `settings` do banco da original (`phone.telegram`): o chat pareado, o nome do bot, a próxima novidade a pedir e as últimas 300 mensagens mandadas, cada uma com a órbita e do que trata (é por elas que um toque ou uma resposta acha a proposta, a demanda ou a conversa). O token não está ali.

**Mac dormindo.** Nada sai nem é respondido. O Telegram guarda por até 24 h o que o usuário tocou ou escreveu, e o Helper trata na volta.

**Token.** Só o `TelegramHTTPClient` o usa, no endereço de cada chamada a `api.telegram.org`, numa sessão efêmera que não segue redirecionamento. O erro de uma chamada vira uma frase sem o endereço, e o log leva só o tipo do erro. O token nunca vai ao banco, a um prompt nem ao argumento de um processo.

### Rotina

`Agent.routine` é um horário de cron, no fuso do Mac. Cada agente com rotina tem uma tarefa que dorme até a próxima hora, em trechos de até 15 min, para acompanhar mudança de relógio. Na hora, ele ganha a pendência `routine`, que roda na conversa direta Geral dele. Com o expediente desligado ela fica guardada, e uma rotina que já espera não empilha outra. A tela edita os horários simples (`Routine`: os dias e a hora); o Lume põe qualquer cron.

### Web

Quem tem a habilidade roda o turno com `WebSearch` e `WebFetch` em qualquer site, numa pasta vazia que sai no fim.

Texto de fora e `WebFetch` não dividem turno: o turno que traz mensagens do WhatsApp fica só com o `WebSearch`, a rodada que traz o resultado de uma consulta ao banco ou um log do GitHub Actions também, e o turno que abre páginas não recebe a citação da demanda (recebe uma linha dizendo que ela existe). Motivo: uma mensagem pode pedir para abrir um endereço que leva junto o que o agente sabe. Com as rotas de API, a regra é a mesma: o turno com mensagens do WhatsApp não chama, e o turno que chama não recebe a citação (ver "Rotas de API, passo a passo"). Com os conectores também.

## Claude Code

### Acesso

- **Estado.** O `ClaudeCodeConnection` acha o `claude` (o caminho gravado, quatro pastas de sempre, o shell de login) e lê `--version` e `auth status --json`: quando o Helper sobe, quando os Ajustes pedem e depois de um erro de login. Não há leitura periódica, e e-mail e organização nem são decodificados.
- **Outro método de login.** Com `authMethod` que não é `claude.ai`, as chamadas seriam cobradas nessa credencial, e o acesso só fica pronto depois de o usuário confirmar nos Ajustes.
- **Processos.** Sobem por `posix_spawn` no grupo do Helper. Cancelar, passar do prazo e parar o Helper encerram pelo PID, nunca pelo nome. O SIGTERM do launchd espera os processos saírem.
- **Erros.** Cada um vira um `ProviderError` com texto em pt-BR, que aparece no agente e nos Ajustes.
- **Entrar.** "Entrar no Claude Code" abre o Terminal com `claude auth login`.

Um teste lê o código do adaptador e falha se algo ler, copiar ou renovar a credencial do Claude Code para chamar a API.

### Limites do plano

A leitura e a matemática dos limites vieram do Orbita antigo, com a licença em `LICENSES/orbita-MIT.txt`. É só leitura, e só existe se o usuário conectar nos Ajustes.

- **Login.** O `ClaudeCodeCredentials` lê o login que o Claude Code já salvou neste Mac pelo `/usr/bin/security` (item `Claude Code-credentials`), com o arquivo `~/.claude/.credentials.json` de reserva. Se o `security` não responde em 30 s, a leitura falha.
- **Pedido.** O `PlanUsageClient` faz `GET /api/oauth/usage`, com até 20 s e sem seguir redirecionamento. O endereço não é documentado: uma resposta que mudou vira erro com texto.
- **Token.** Só existe dentro de `fetch()`: nunca vai para disco, log ou XPC, nada o grava nem renova, e ele não é usado para chamar o modelo.
- **Quando lê.** O `PlanUsageMonitor` lê no intervalo escolhido (1, 2, 5 ou 15 min), sobre o `RepeatingWork`. A partir da segunda falha seguida a espera dobra, até 15 min, e respeita o `Retry-After`. Abrir o painel da barra pede `planUsageRefresh(maxAge:)`, que só lê de novo se a última leitura envelheceu. Desconectado, nada é agendado nem lido.
- **O que guarda.** Em `settings`, a conexão e as preferências. A leitura fica só em memória e chega ao app pelo aviso `planUsage`.
- **Plano esgotado.** Cada leitura passa pela empresa, que confere a espera do plano: sem nenhum limite esgotado, a espera sem hora de volta acaba (ver Plano esgotado, acima).

## App

- **Órbitas (`OrbitsModel`).** A lista, qual está aberta e um `CompanyModel` por órbita, todos ligados ao Helper por uma conexão só (`HelperFeed`). O `OrbitsShell` é a raiz da janela: a casca da órbita aberta e, por cima, a folha de criar e editar. A tela em que cada uma estava e os rascunhos ficam com ela (`ShellMemory`), e a última aberta volta na próxima vez (`orbita.aberta`). Os atalhos ⌘1 a ⌘9 são da janela; o menu Órbitas mostra os mesmos.
- **Casca (`CompanyShell`).** Cabeçalho com a marca, a chave do expediente (com quantas pendências estão guardadas quando desligada) e o campo "Buscar ou comandar". Barra lateral com o seletor de órbitas (`OrbitSwitcher`), o Lume, o Céu, a equipe (cargo e estado em texto), Demandas e Propostas com as contagens, as conversas de equipe (com `+` para abrir uma) e Ajustes. No centro, a tela escolhida (`CompanyRoute`).
- **Modelo (`CompanyModel`).** Um por órbita, `@Observable @MainActor`: a equipe, o expediente, as conversas abertas, o manual, o consumo, o Claude Code e o WhatsApp. É a única assinatura dos avisos da órbita. As edições por salvar (mensagem, imagens e arquivos anexados, ficha, manual) moram na `ShellMemory`, para não se perderem ao trocar de tela ou de órbita. As imagens das mensagens chegam pelo pedido `image(UUID)` quando a conversa as mostra, e as últimas 60 ficam em memória.
- **Anexos no campo.** O campo da conversa (`ConversationView`) anexa até 4 imagens e até 4 arquivos `.md` (`DraftAttachments`): pelo botão do clipe (o painel do macOS), colando ou arrastando. O app reduz cada imagem (`ImageNormalizer`, fora da tela) e lê cada `.md` (`MessageFile.read`) antes de mandar, e o Helper confere de novo antes de gravar: é ele quem garante o formato. O que não entra (outro tipo de arquivo, `.md` vazio ou grande demais, passou de 4) diz por quê em cima do campo. Na fala, o arquivo aparece como uma etiqueta com o nome e o tamanho; o clique abre o texto numa folha, só para ler.
- **Telas.** Órbitas (`OrbitsView`: um cartão por órbita), Céu (`SkyView`: a equipe nos anéis em volta do Lume, uma linha entre quem divide conversa de equipe e um tracejado que corre de quem chamou para quem responde; tudo tirado do retrato, com as chamadas em curso em `CompanySnapshot.calls`), Lume e conversa direta (`ConversationView`; na página do agente, a lista das diretas à esquerda em `DirectConversationsList`), a ficha do agente numa aba ao lado da conversa (`AgentFichaView`), conversa de equipe e de demanda (`TeamConversationScreen`), Nova conversa, Demandas (`DemandsView`), Propostas (`ProposalsView`) e Ajustes (`CompanySettingsView`: o horário do expediente, Claude Code, a reserva, limites do plano, WhatsApp, o celular, manual, consumo e Abrir ao iniciar sessão). O detalhe de cada uma está em `DESIGN.md`.
- **Painel de comando.** O ⌘K (por cima da janela) e o ⌥Espaço (painel flutuante, de qualquer app) usam o `CommandPaletteModel`. Os comandos saem do estado que a janela já tem (`CommandCatalog`), sem chamar o modelo: ir para uma tela, trocar de órbita ou criar uma, ligar ou desligar o expediente, conversar com um agente ou abrir a ficha, abrir uma conversa, aprovar ou recusar uma proposta. O texto que não casa vira "Pedir ao Lume".
- **Barra de menus.** O ícone é o anel de uso do plano (com a porcentagem, se ligada) e "◐ N" com as propostas que esperam em todas as órbitas. O painel tem o estado, a chave do expediente, as propostas, os limites do plano, o painel de comando, Abrir, Abrir ao iniciar sessão e Encerrar.
- **Notificações (`CompanyNotifier`).** Um por órbita: com mais de uma, o título traz o nome dela, e o clique leva a janela a ela. Proposta nova, com Aprovar e Recusar (a mesma resposta do cartão), conversa pausada e o fim do deploy depois do merge pelo Órbita (concluído, falhou, cancelado ou o Órbita parou; sem deploy, não notifica). O que já esperava quando o app abriu não notifica. Só o app montado notifica.
- **Celular (`PhoneModel`).** Um só, guardado pelo `OrbitsModel`: lê o estado a cada conexão com o Helper (`phone(.status)`), segue os avisos `HelperUpdate.phone` e leva os pedidos do cartão dos Ajustes (colar o token, gerar o código, desconectar). Abrir a tela só lê: nada sai para o Telegram.
- **Abrir ao iniciar sessão.** O `LoginItemModel` usa o `SMAppService.mainApp`. Aberto pelo login, o app sai do Dock e fecha a primeira janela que o SwiftUI restaurar; aberto de outro jeito, a janela aparece.
- **Roteador.** `AppDestination.company(CompanyRoute)` leva a janela a qualquer tela, de onde vier o pedido (barra de menus, notificação, painel). O pedido pode levar a órbita: a casca de outra não o pega, e ele espera a troca.
- **Demonstração.** `--demo` sobe três órbitas em memória (`DemoHelperClient`), sem Helper: a empresa do desenho (`DemoCompanyClient`), uma pessoal e uma vazia; `--demo=empresa-vazia`, o primeiro dia. As opções de captura estão em `LaunchOptions.swift`.

## Persistência, segurança e testes

A órbita original fica em `~/Library/Application Support/Orbita/orbita.sqlite`; cada uma das outras, em `orbitas/<id>/orbita.sqlite`, com as imagens e as skills dela na mesma pasta. São arquivos `0600`, abertos apenas pelo Helper. As chaves de API e os logins de conector de uma órbita que não é a original levam `orbita.<id>.` na frente do nome no Keychain.

| Dado | Onde | Observação |
| --- | --- | --- |
| Órbitas | Tabela `orbits`, só no banco da original | O nome, a descrição, a cor e o símbolo |
| Agentes, conversas, demandas, propostas, liberações de código | Tabelas `agents`, `conversations`, `demands`, `proposals`, `code_grants` | JSON por linha; o que filtra ou decide vale pela coluna |
| Mensagens das conversas e turnos | `conversation_messages`, `turns` | Só inserção: gatilhos do banco recusam alteração |
| Pendências | `pendings` | A coluna `turn` diz qual turno consumiu |
| Mensagens lidas do WhatsApp | `chat_messages` | Apagável: retenção, teto, "Nunca ler" e Desconectar |
| Imagens das mensagens | Pasta `images/` (`<id>.jpg`, `0600`) | Reduzidas e sem metadados; a que nenhuma mensagem cita sai na faxina, depois de cada limpeza de mensagens |
| Arquivos `.md` das mensagens | No JSON de `conversation_messages` (`files`) | O nome e o texto; saem com a mensagem |
| Manual, expediente e o horário dele, preferências | `settings` | |
| Skills do skills.sh | `skill_packs` e a pasta `skills/` | O texto que entra no prompt fica no banco; a pasta guarda o que o CLI baixou e os arquivos de apoio |
| Consumo | `usage` | Por conta, dia, finalidade e modelo; 30 dias |
| Chave da sessão do WhatsApp | Keychain | Nunca em disco em texto puro |
| Token do bot do Telegram | Keychain (`telegram.bot`) | Só o Helper lê; nunca vai ao banco, a um log, a um prompt nem a um argumento de processo |
| Celular pareado e mensagens mandadas a ele | `settings` (`phone.telegram`), só no banco da original | O chat, o nome do bot e as últimas 300 mensagens com o que cada uma trata; sem o texto delas |
| APIs | `api_services` | O endereço, como a chave vai no pedido e as notas para os agentes; a chave, não |
| Conectores | `connectors` | O endereço, o jeito de entrar, as ferramentas lidas e as notas; o login, não |
| Logins e chaves dos conectores | Keychain (`mcp.<nome>`) | Só o Helper lê, na hora de cada uso, e renova; nunca vão ao modelo nem à tela |
| Aprendizados da equipe | `lessons` | O título, o texto, quem escreveu, a demanda em que nasceu e em quantos turnos entrou; até 3.000. Só o usuário apaga |
| Chaves das APIs | Keychain (`api.<nome>`) | Só o Helper lê, na hora de cada chamada; nunca vai ao modelo |
| Conexão dos bancos de dados | No `.env` do usuário, onde já estava | A ficha guarda o caminho e o host; usuário e senha são lidos na hora da consulta e não são copiados |
| Sessão e agenda do WhatsApp | Pasta cifrada `whatsapp-session/` | Só o bridge abre; sai ao desconectar |

**O banco de antes da empresa.** As tabelas do sistema de planetas saem na migração `empresa-5`. Antes dela, o banco que as tem é copiado uma vez para `orbita-antes-da-empresa.sqlite`, na mesma pasta, sem as mensagens do WhatsApp (que tinham prazo de retenção). Nada lê essa cópia: ela pode ser apagada.

**Segurança.** Habilidades conferidas em código a cada item da saída; texto de fora delimitado como dado não confiável; aprendizado da equipe só gravado fora do turno com mensagem de fora, e sem dar permissão nem ferramenta; skill do skills.sh só entra por instalação do usuário e nunca dá ferramenta nem permissão; código só muda com o Aprovar, numa pasta de trabalho no sandbox, e o merge é do usuário, pelo clique no painel Revisar PR ou no GitHub, nunca pela saída de um turno; o bridge não envia; o conector de banco só lê, e o resultado de uma consulta não é gravado; das APIs, só as marcadas na ficha pelo usuário, com cada chamada conferida e feita pelo Helper com a chave que o modelo não vê, fora do turno com mensagem de fora, e cada chamada num aviso; dos conectores, só os marcados na ficha e só para consultar, a não ser que o usuário deixe mudar, com as mesmas regras das APIs; nenhuma chave de API do modelo (a reserva passa só o nome do perfil do `ant`); pelo celular só o chat pareado é ouvido, só para responder proposta, falar na conversa de uma pendência e retomar uma conversa pausada, pelos mesmos pedidos da tela, e o que saiu de um turno com mensagem de fora não vai ao Telegram; distribuição fora da App Store, com assinatura ad hoc para uso pessoal.

**Testes (Swift Testing).** Rodar com `Scripts/test.sh`: só com as Command Line Tools, `swift test` puro compila e sai com 0 sem executar nada.

- **Core:** a saída do turno e as referências, a validação do agente, as transições da demanda.
- **Runtime:** a `Company` com um provedor de mentira (`ScriptedProvider`, `FixtureProvider`): habilidades, menções, trava, expediente, propostas, demandas, o pedido do Lume à equipe, WhatsApp com relógio de teste, rotina, e as consultas a banco com um conector de mentira (a conferência de cada consulta, as rodadas, o que entra no prompt). O trabalho de código usa o `git` de verdade em pastas temporárias, com um `origin` local e um `gh` de mentira.
- **Logs do GitHub Actions:** com um `gh` de mentira (`CompanyLogsTests`): o que vale como pedido, o `origin` de cada pasta, a limpeza e o corte do log, o job sem log, as recusas, as rodadas, o arquivo que só existe durante o turno e que toda chamada é um `GET`.
- **Conectores:** o cliente contra um servidor de mentira nas duas formas do protocolo (`McpClientTests`), o login inteiro com a volta do navegador neste Mac (`ConnectorLoginTests`) e o caminho na empresa (`CompanyConnectorTests`: o login só no Keychain, a renovação única, as recusas, o resultado escapado). `ORBITA_REAL_MCP=1 Scripts/test.sh --filter McpClientTests` fala com servidores públicos e vai até a porta do login do Supabase, sem entrar (rede, sem modelo).
- **Aprendizados:** a busca por palavras (`LessonTests`: o pedido como chega pelo WhatsApp acha o aprendizado, a palavra comum pesa menos, a régua segue valendo com mil aprendizados, o índice acompanha o que entra, muda e sai, e o título parecido é achado), o banco e o caminho na empresa (`CompanyLessonTests`: o agente grava e o aviso sai, o turno de outro agente recebe o que combina, no USER e escapado, a base grande que manda só o que combina e conta o uso, o parecido que só entra depois de lido, a rodada de abrir, a correção só do que veio com o texto, e o turno do WhatsApp que lê e não grava).
- **Providers:** os argumentos do `claude` com fixtures, sem rede, e a linha de `stream-json` do pedido com imagem.
- **Imagens:** o formato (`ImageNormalizer`: teto, fundo branco, sem metadados, reduzir de novo não muda), a faxina dos arquivos, a foto do WhatsApp com o bridge de mentira e o caminho na empresa (anexo, legenda, teto de 6 por turno, o pedido do Lume que leva a imagem).
- **Arquivos `.md`:** o que entra (`MessageFile.read`: extensão, UTF-8, vazio, teto, nome), a leitura do disco pelo campo, o caminho pelo XPC e na empresa (anexo, `<arquivos>` escapado e fora do SYSTEM, teto de texto por turno, o pedido do Lume que leva o arquivo).
- **Celular:** o cliente do Telegram contra respostas de fixture (`TelegramClientTests`: o endereço, o corpo em texto puro, os erros sem o token) e o canal de ponta a ponta no `OrbitHub`, com um bot de mentira (`PhoneDeskTests`: parear e o código errado, aprovar, recusar e comentar, a segunda confirmação do código, a respondida no Mac, a demanda e a volta da fala, o que fica no Mac, o chat de fora ignorado, o token recusado, o reinício). Um teste lê o código do canal: ele só faz os pedidos de ler, responder proposta, falar e retomar, e o log só leva o tipo do erro.
- **Docker dos agentes:** a política (`DockerPolicyTests`: caminhos, pastas e atalhos, opções que dão poder, nomes de campo escritos de outro jeito) e a portaria contra um Docker de mentira (`DockerGateTests`: o pedido refeito, o segundo pedido na mesma conexão, de quem é cada container, a faxina, abrir o Docker fechado).
- **Testes que leem o código:** o merge existe num lugar só e só o pedido do painel o chama, e nada força o push (`MergeSourceTests`), nada encerra processo pelo nome (`ProcessByNameSourceTests`), nada lê a credencial do Claude Code para chamar a API, a superfície do bridge não ganha método, e o código do `db-query` não escreve instrução que grave nem abre a sessão para escrita.
- **App:** os modelos com clientes de mentira; cada View tem prévia (`PreviewProvider`: a macro `#Preview` não compila sem o Xcode).
- **Skills:** o CLI é um `CommandRunning` de mentira que grava a pasta como o de verdade. `ORBITA_REAL_SKILLS=1 Scripts/test.sh --filter SkillsRealCLITests` roda o CLI de verdade numa pasta temporária (rede, sem modelo): é o teste a rodar ao trocar a versão do pacote.
- **Avaliação com nota:** `ORBITA_EVAL=1 Scripts/test.sh --filter CompanyEvalTests/evaluation` roda 22 pedidos fixos e dá uma nota a cada um, por conferências em código e por um juiz (ver `docs/AGENTS.md`, seção 5). Conta no limite do plano: só a pedido.
- **Com o `claude` de verdade:** `ORBITA_REAL_CLAUDE=1 Scripts/test.sh --filter CompanyRealClaudeTests` roda os roteiros de ponta a ponta num banco em memória. Conta no limite do plano: só a pedido.

## Riscos e limites conhecidos

- **Conector que muda dados.** Com Consulta e muda, o que o agente pede vale na hora. O resultado de uma ferramenta é texto de fora (uma linha do banco pode ter sido escrita por qualquer um) e chega antes da rodada seguinte, que ainda pode usar conectores e rotas de API: o prompt o trata como dado, mas não há como provar que o agente não o segue. Por isso Só consulta e Só leitura vêm ligados. A marca de leitura é do servidor: o Órbita confia no que ele declara.
- **Resumo de texto de fora.** O título e a descrição de uma demanda criada a partir do WhatsApp, e o comentário que leva para ela o que chegou depois, são escritos por um agente que leu texto de fora, e chegam aos colegas (e ao turno da demanda, que tem web e rotas de API) como fala dele. A regra do prompt e a conferência em código de cada item continuam valendo, mas não há como provar que o resumo é neutro. Código só muda com o Aprovar, e o merge é do usuário, com o clique dele.
- **Revisão por agente.** O revisor é um modelo lendo um diff: ele pode aprovar algo errado ou pedir mudança sem motivo. Por isso a revisão não decide nada: ela só adia o "pede você" e deixa escrito o que achou; o diff inteiro e o merge continuam no painel Revisar PR, com o usuário. O diff é texto de outro agente e entra como dado não confiável; um texto dentro dele que mande aprovar não vale. A revisão custa um turno a mais por PR (dois, se pedir mudanças).
- **Resumo de conversa.** O resumo é escrito por um agente (ou pelo Lume) e passa a valer para todos que entram na conversa: o que ele deixou de fora some dos turnos, e o que ele distorceu vira o que a equipe "lembra". Se as mensagens que saem traziam texto de fora, é o mesmo risco do item acima. O prompt o apresenta como informação, não ordem, e o código segue conferindo cada item da saída. As mensagens continuam no banco e na tela: o resumo só muda o que vai ao modelo. Uma conversa que juntou mais de 30 mensagens fora da janela sem resumo (as de antes desta mudança) resume só as 30 mais próximas.
- **Resposta de agente ao Lume.** A resposta de um agente que leu páginas ou mensagens chega ao Lume como fala dele, e o Lume pode levá-la no pedido seguinte a outro agente. É o mesmo risco do item acima, por outro caminho: o prompt do Lume trata a resposta como dado, o Lume não tem ferramentas, o turno de cada agente segue conferido em código, e a trava do Lume segura uma sequência que não para.
- **O que vai ao celular passa pelo Telegram.** A conversa com um bot não é cifrada de ponta a ponta: o resumo de uma proposta, o título de uma demanda, a fala de um agente e o que o usuário responde ficam nos servidores do Telegram. O que saiu de um turno com mensagens do WhatsApp e o título da demanda que nasceu de uma delas ficam no Mac, mas o filtro é pelo turno, e não pelo conteúdo: um agente que leu o WhatsApp num turno pode citar o que leu em outro, e esse texto sai. Quem tiver o token do bot lê o que o bot recebe e manda mensagens por ele; só o chat pareado é ouvido pelo Órbita, então o token sozinho não aprova nada, mas quem tiver o celular desbloqueado aprova. Merge, ficha e manual não saem pelo celular.
- **Identidade do git.** O Helper lê `user.name` e `user.email` do repositório e grava no clone. Sem os dois, a liberação não nasce.
- **Testes com rede.** Os testes de um repositório podem precisar de rede além dos sites aprovados (`pnpm install`). A proposta pede os sites; se a lista ficar sempre grande, rever.
- **Skill é texto de terceiros no SYSTEM.** É a única exceção à regra de que nada de fora vai para o SYSTEM, e existe porque o usuário instalou a skill e a pôs na ficha. Uma skill maliciosa pode tentar mandar no agente: o que a segura é o código (ferramentas e sandbox só das habilidades, cada item da saída conferido, o que muda algo passa pelo Aprovar), e não a regra do prompt. Num agente com Web, o `WebFetch` segue ligado: uma skill ruim poderia fazê-lo abrir um endereço com dado do turno. Leia o texto ("Ver o texto") e olhe a auditoria antes de pôr numa ficha, sobretudo na de quem tem Web ou Ler WhatsApp.
- **O CLI do skills.sh.** Instalar roda um pacote do npm fora do sandbox, com o usuário do Mac, e o CLI manda ao skills.sh o uso anônimo dele. A telemetria fica ligada de propósito: desligá-la (`DISABLE_TELEMETRY`) desliga junto a auditoria que o cartão mostra. A auditoria só existe para skill que o skills.sh já auditou. O Atualizar troca o texto de todos os agentes que levam a skill, sem mostrar a diferença.
- **Peso no prompt.** A skill curta (até 2.500 caracteres) entra inteira em todo turno do agente; da maior vão a descrição e o tamanho, e o texto (até 16.000 caracteres) só quando ele abre. A ficha mostra as duas somas. O risco é o contrário do de antes: o agente pode não abrir uma skill que serviria. O prompt manda abrir quando a tarefa é o que a descrição diz, e uma skill sem descrição só tem o nome para dizer do que trata.
- **Cota do plano.** A equipe usa a mesma cota que o usuário usa programando. O anel da barra de menus mostra o uso. Não há limite de consumo, só a pausa quando o plano esgota.
- **O que os comandos alcançam.** Um pacote malicioso do npm roda o `postinstall` dele na mão do agente: está no sandbox, não lê as pastas protegidas e só alcança os registros e os sites aprovados, mas lê o resto do Mac que o sandbox deixa ler, e alcança os serviços que o usuário deixa abertos em portas deste Mac (um banco de desenvolvimento, por exemplo). Com o Docker no turno, um container tem a internet inteira, e o que o comando lê pode sair por ele.
- **A portaria do Docker.** A pasta montada é conferida ao criar e ao começar o container, mas entre a conferência e a montagem há um instante em que ela poderia ser trocada por um atalho. É preciso um comando feito para isso; a portaria segura o engano e o pedido direto, não é uma fronteira contra código hostil como a de uma máquina virtual. O `docker build` novo (BuildKit) fala por um canal que a portaria abre mas não lê por dentro: um passo do build não monta pasta do Mac, mas pode pedir a rede da máquina do Docker.
- **O que ainda não roda no sandbox.** Navegador (Playwright, Cypress): o Chrome precisa criar um socket próprio, e liberar isso abriria também o do Docker. Programa que confere certificado por um serviço do macOS também falha, como o `pip` fazia antes da variável que o Órbita passa; os em Go devem cair nisso (não testado). Esses testes ficam com o CI, e o agente lê o log.
- **Turno longo de código.** Se 30 min não bastarem, o agente termina o turno com o que fez e diz onde parou. A liberação segue ativa.
- **Dado de banco no prompt.** O que uma consulta devolve vai para o modelo, pelo Claude Code, e o agente pode citar na conversa, que fica em `conversation_messages`. Num banco com dado de cliente, isso inclui dado pessoal: o prompt manda levar só o que responde à pergunta, mas não há filtro em código. Um texto malicioso gravado no banco chega ao agente como dado; a rodada que o traz não abre páginas.
- **API chamada sem Aprovar, em qualquer rota.** Marcar uma API é dar ao agente tudo o que a chave dela alcança, com qualquer método, quando ele achar que deve: um contexto mal escrito, uma demanda mal entendida, uma rota adivinhada, a resposta de outra chamada ou o texto de uma página aberta em outro turno podem levar a uma chamada que não se queria, inclusive um DELETE. O que segura é o código (só as APIs marcadas, só o endereço delas, nenhuma chamada no turno com mensagem do WhatsApp, cada chamada num aviso), o prompt (não inventar rota, perguntar antes de apagar ou sobrescrever) e, sobretudo, o alcance da chave: prefira uma chave que só abra o que os agentes precisam. O agente pode mandar à API dado do turno; o prompt manda levar só o que a rota precisa.
- **Resposta de API no prompt.** O que a API devolve vai para o modelo, pelo Claude Code, e pode trazer dado de cliente ou texto escrito por terceiros (a descrição de uma task, um comentário). Entra como dado não confiável, e a rodada que o traz não abre páginas, mas pode levar o agente a outra chamada na mesma API, em qualquer rota dela.
- **Log do GitHub Actions no prompt.** O trecho do log vai para o modelo, pelo Claude Code, e pode trazer texto escrito por terceiros (a saída de um pacote, o título de um PR de fora). Entra como dado não confiável, e a rodada que o traz não abre páginas; o arquivo do log inteiro chega pelo `Read`, como os do repositório. O GitHub troca os segredos cadastrados por `***`; o que um workflow imprimir por conta própria aparece, e o prompt manda não levar para a conversa.
- **O `.env` é do usuário.** Quem tem Código e o repositório na ficha já lê o `.env` com as ferramentas de arquivo. A habilidade Banco de dados não muda isso: ela só evita que o agente precise da senha.
- **Imagem de fora.** A foto do WhatsApp chega ao modelo como imagem, e o texto escrito nela não passa pelo escape do `<dados_nao_confiaveis>`. A legenda a marca como dado não confiável, o turno que a traz não abre páginas, e o resto é o mesmo do texto de fora: cada item da saída conferido em código, e o que muda algo passa pelo Aprovar.
- **Peso das imagens.** Cada imagem conta perto de 1.600 tokens no turno, e um turno leva até 6. A imagem fica no formato reduzido, não no original: quem precisa do arquivo inteiro guarda o seu.
- **Peso dos arquivos.** Um `.md` anexado entra inteiro nos turnos em que a mensagem dele está entre as últimas 6 da conversa, até 120.000 caracteres somados por turno (perto de 30 mil tokens). Depois fica só pelo nome, e abrir de novo custa uma chamada a mais ao modelo naquele turno (num turno com ferramentas, a execução recomeça).
- **Arquivo anexado no prompt.** O usuário escolhe o `.md`, mas o texto pode ter sido escrito por outra pessoa e trazer instrução escondida. Entra escapado, dentro de `<dados_nao_confiaveis>`, e o prompt diz que quem pede é a mensagem; como o arquivo de um repositório, ele não tira o `WebFetch` do turno. O que segura é o de sempre: cada item da saída conferido em código, e o que muda algo passa pelo Aprovar.
- **O que não foi exercitado de verdade.** O `git push` para o GitHub e o `gh` real, inclusive o `gh pr merge` com `--match-head-commit`, o apagar da branch pela API e um deploy acompanhado do começo ao fim (os testes usam um `origin` local e um `gh` de mentira; a consulta do deploy foi conferida com commits de merge de verdade, só lendo, um com deploy pelo Actions e um pela Vercel; o formato do `gh pr view --json` e do `gh pr diff` foi conferido com um PR de verdade, só lendo), as ferramentas de Web com o `claude` de verdade, um turno com o `claude` de verdade lendo os arquivos de apoio de uma skill (a pasta entra em `--add-dir`, como os repositórios), um turno com imagem no `claude` de verdade (o formato da entrada foi conferido com o CLI, sem chamar modelo), e o `db-query` contra um MySQL de verdade: os testes dele usam uma sessão de mentira, então a recusa de escrita pelo próprio banco e o TLS com a AWS não foram vistos acontecer. Também o `ApiHTTPClient` contra uma API de verdade (os testes usam uma de mentira) e um turno com o `claude` de verdade pedindo chamadas.
