<p align="center">
  <img src="docs/images/icone.png" width="112" alt="Ícone do Órbita: um anel ciano em volta de um sol">
</p>

<h1 align="center">Órbita</h1>

<p align="center">
  <strong>Uma empresa de agentes de IA que roda no seu Mac.</strong><br>
  Agentes com cargo, contexto e habilidades conversam entre si, dividem demandas e trazem propostas para você aprovar.<br>
  Tudo pelo Claude Code, no limite do seu plano, sem chave de API.
</p>

<p align="center">
  <img alt="macOS 14+" src="https://img.shields.io/badge/macOS-14%2B-111?logo=apple&logoColor=white">
  <img alt="Swift 6" src="https://img.shields.io/badge/Swift-6-F05138?logo=swift&logoColor=white">
  <img alt="SwiftUI" src="https://img.shields.io/badge/SwiftUI-nativo-0D96F6?logo=swift&logoColor=white">
  <img alt="SwiftPM, sem Xcode" src="https://img.shields.io/badge/SwiftPM-sem_Xcode-5FD4E6">
  <img alt="Claude Code, sem chave de API" src="https://img.shields.io/badge/Claude_Code-sem_chave_de_API-D97757?logo=anthropic&logoColor=white">
  <img alt="Interface em pt-BR" src="https://img.shields.io/badge/interface-pt--BR-7CE3A6">
</p>

<p align="center">
  <img src="docs/images/ceu.png" alt="Tela Céu: o Lume no centro e quatro agentes em anéis, com as ligações entre quem divide conversa e um sinal correndo de Ceres para Titã" width="900">
</p>

---

## Sumário

- [O que é](#o-que-é)
- [Telas](#telas)
- [Funcionalidades](#funcionalidades)
- [Como funciona](#como-funciona)
- [Arquitetura](#arquitetura)
- [Segurança e privacidade](#segurança-e-privacidade)
- [Requisitos](#requisitos)
- [Começando](#começando)
- [Desenvolvimento](#desenvolvimento)
- [Estrutura do repositório](#estrutura-do-repositório)
- [Documentação](#documentação)
- [Limites conhecidos](#limites-conhecidos)
- [Créditos e licenças](#créditos-e-licenças)

## O que é

O Órbita é um app nativo para macOS em que você monta uma pequena empresa de agentes de IA. Cada agente é um **planeta**: tem nome, cargo, um contexto que define como trabalha, habilidades e memória. No centro fica o **Lume**, a estrela: o agente principal, com quem você conversa para criar e ajustar a equipe e a quem você pede qualquer coisa. Quando o pedido precisa de alguém da equipe, o Lume aciona esse agente e traz a resposta.

Os agentes se chamam com `@`, abrem demandas num quadro compartilhado, pesquisam, leem código, consultam bancos e conversas do WhatsApp (só para ler) e decidem o que fazer primeiro. O que muda alguma coisa de verdade, como criar um agente ou alterar código, vira uma **proposta**, e só vale depois do seu **Aprovar**. Se preferir, uma chave em Propostas deixa valer na hora o que a equipe recomenda.

Toda chamada ao modelo sai pelo `claude` (Claude Code) logado no seu Mac, dentro do limite do seu plano. O Órbita não usa nem guarda chave de API. Se quiser, um seletor troca o Claude por um modelo aberto que você roda com o Ollama num notebook do Kaggle. É um projeto de uso pessoal, com interface em português do Brasil.

## Telas

<table>
  <tr>
    <td width="50%"><img src="docs/images/lume.png" alt="Conversa com o Lume: ele propõe criar a agente Calisto, revisora de código, num cartão com Aprovar, Recusar e Comentar"></td>
    <td width="50%"><img src="docs/images/proposta-de-codigo.png" alt="Conversa da demanda d1: o cartão de proposta de código com uma parte por repositório, cada uma com quem faz, a branch, o que muda, como testa e a rede"></td>
  </tr>
  <tr>
    <td><strong>Lume.</strong> Você descreve o agente que quer; ele entrevista e propõe a ficha.</td>
    <td><strong>Proposta de código.</strong> Uma parte por repositório; aprovar libera todas juntas.</td>
  </tr>
  <tr>
    <td><img src="docs/images/demandas.png" alt="Quadro de demandas por prioridade, com responsável, agentes e estado de cada uma"></td>
    <td><img src="docs/images/ficha.png" alt="Ficha do agente Io: a faixa Esperando você, o contexto, as habilidades marcadas e a memória"></td>
  </tr>
  <tr>
    <td><strong>Demandas.</strong> O quadro de trabalho, por prioridade, com quem está em cada uma.</td>
    <td><strong>Ficha.</strong> Contexto, habilidades, memória e o que o agente espera de você.</td>
  </tr>
</table>

<p align="center">
  <img src="docs/images/orbitas.png" alt="Tela Órbitas: três cartões, Trabalho, Projetos pessoais e Estudos, cada um com o sistema da equipe desenhado, os números e os botões Abrir, Editar e Apagar" width="900">
</p>

<sub>Capturas da demonstração (<code>--demo</code>), com dados fictícios.</sub>

## Funcionalidades

- **Equipe criada conversando.** Você diz ao Lume o que precisa ("um tech lead que priorize as demandas", "alguém que leia o grupo da obra e transforme pedidos em demandas"). Ele faz uma entrevista curta e propõe a ficha. A equipe começa vazia, e nada entra antes do seu Aprovar.
- **Agente é ficha, não código.** Nome, cargo, contexto, habilidades, até 4 skills do [skills.sh](https://skills.sh), modelo (Haiku, Sonnet, Opus ou Fable), memória que o próprio agente reescreve, rotina em cron e cor. Você edita tudo na tela.
- **Conversas.** Uma com o Lume; com cada agente, a Geral (onde chegam os pedidos do Lume, o WhatsApp e a rotina) e quantas conversas de assunto você abrir, com o título que o agente dá e que você renomeia ou exclui; e conversas de equipe por tema. Quem é chamado com `@nome` entra e acorda; mensagem sem `@` não acorda ninguém, o que evita o "obrigado" → "de nada" sem fim.
- **Quadro de demandas.** Prioridade, responsável e estado (nova, na fila, em andamento, pede você, concluída, descartada). Cada demanda tem uma conversa só, onde tudo dela acontece.
- **A equipe aprende.** Quem resolve um pedido e precisou descobrir como anota um aprendizado: o pedido e os passos. Ele é de todos os agentes, e cada turno recebe os que combinam com o pedido da vez, sem você explicar de novo. Na tela Aprendizados você lê, corrige, apaga e ensina.
- **Propostas com Aprovar, Recusar e Comentar.** Criar ou mudar agente, mudar o manual da empresa, mudar o contexto de um colega, uma decisão ("posso seguir assim?") e alteração de código.
- **Código só com a sua permissão.** O agente lê os repositórios da ficha à vontade. Para alterar, propõe; aprovado, trabalha numa branch `orbita/<planeta>/<demanda>`, num clone isolado e no sandbox do macOS, faz commit e abre o PR com o `gh`. O merge é sempre seu: no painel Revisar PR você vê os checks, os conflitos e o diff e faz o merge (ou pede mudanças ao agente) sem sair do Órbita, ou faz no GitHub. Depois do merge pelo Órbita, a conversa da demanda mostra o deploy rodando no GitHub (os workflows do Actions e os status, como o da Vercel), e o fim vira aviso e notificação.
- **Logs do CI.** Quem tem Código lê os logs do GitHub Actions dos repositórios da ficha, pelo `gh` e só para ler: o agente diz qual passo falhou e por quê, sem você colar o log.
- **Revisão por outro agente.** Com a habilidade Revisar na ficha de alguém, o PR pronto passa antes por esse colega, que não fez o trabalho: ele confere o diff com o que foi pedido e aprova ou pede mudanças a quem fez (até 2 vezes). Só depois a demanda pede você. A revisão não aprova nada no GitHub, e o merge continua seu.
- **WhatsApp só para ler.** Cada agente escuta as conversas que você escolher. Há uma lista "Nunca ler", prazo de retenção, transcrição de áudio no próprio Mac e leitura de fotos. Um pedido no WhatsApp pode virar demanda, com a citação da mensagem, e o que chega depois (as suas mensagens também) completa a demanda que já existe: vai para a conversa dela e acorda o responsável. Ninguém envia nada por lá.
- **Banco de dados só para ler.** O agente consulta MySQL apontando o `.env` do projeto. Usuário e senha são lidos na hora de cada consulta e nunca são guardados pelo Órbita.
- **Rotas de API.** Você cadastra uma API (endereço e chave, que fica no Keychain) e marca na ficha; o agente chama as rotas dela, e cada chamada aparece na conversa.
- **Conectores (MCP).** Você conecta um serviço como o Supabase entrando com a sua conta pelo navegador, e marca na ficha quais agentes usam e se eles só consultam ou também mudam dados. O login fica no Keychain, e cada uso aparece na conversa.
- **Web.** Pesquisa e leitura de páginas para quem tem a habilidade.
- **Imagens e arquivos .md.** Anexe até 4 imagens e até 4 arquivos `.md` por mensagem (botão do clipe, colar ou arrastar); os agentes leem as imagens e o texto dos arquivos das conversas, e as fotos do WhatsApp. O Lume passa a imagem ou o arquivo ao agente junto com o pedido.
- **Expediente.** Uma chave geral. Desligado, a equipe só guarda o que chega, e só o Lume e as conversas diretas respondem. Ligado, cada agente trabalha o que acumulou. Nos Ajustes você marca os dias e a hora em que ele liga sozinho.
- **Várias órbitas.** Cada órbita é um ambiente separado (o trabalho, os projetos pessoais, outra empresa), com a equipe, as conversas, as demandas e as chaves dela. Você cria, edita e apaga na tela Órbitas e troca pelo seletor ou com <kbd>⌘</kbd><kbd>1</kbd> a <kbd>⌘</kbd><kbd>9</kbd>; as que não estão na tela continuam trabalhando. O login do Claude Code e a conexão do WhatsApp são um só para todas.
- **Céu.** A equipe em anéis em volta do Lume, com uma linha entre quem divide conversa e um sinal que corre enquanto um agente responde ao chamado de outro.
- **Painel de comando.** <kbd>⌘</kbd><kbd>K</kbd> na janela e <kbd>⌥</kbd><kbd>Espaço</kbd> de qualquer app: ir a uma tela, falar com um agente, aprovar ou recusar. O que não casa vira "Pedir ao Lume".
- **Barra de menus.** O anel de uso do plano do Claude Code, as propostas que esperam e a chave do expediente. Notificações com Aprovar e Recusar.

## Como funciona

### As peças

| Peça | O que é |
| --- | --- |
| **Lume** | A estrela. Recepção e RH: cria e muda agentes, muda o manual, põe demandas e aciona a equipe pelo que você pede. Responde sempre, com o modelo mais capaz do catálogo. Não tem ferramentas: quando precisa, pede a um agente |
| **Agente** | Um planeta. É dado (a ficha), nunca código: não existe tela nem regra específica de um agente |
| **Manual da empresa** | Um texto que todo agente lê: quem você é, os projetos, as prioridades da casa |
| **Demanda** | Um item do quadro, com prioridade, responsável, estado, a conversa dela e os PRs (um por repositório) |
| **Conversa** | Com o Lume, direta (você e um agente) ou de equipe (um tema e quem foi chamado) |
| **Proposta** | O que precisa de você, num cartão na conversa e na tela Propostas |
| **Expediente** | A chave geral do trabalho da equipe. Nasce desligado |

### Habilidades

Cada habilidade é conferida em código, no runtime, e não só pedida no prompt.

| Habilidade | O que dá |
| --- | --- |
| Conversar (todos) | Mandar mensagem, chamar colegas, abrir conversa, criar e comentar demanda, propor decisão, reescrever a própria memória |
| Coordenar | Priorizar, atribuir, concluir e descartar demandas; recebe o quadro inteiro |
| Ler WhatsApp | Recebe as mensagens das conversas que escuta |
| Web | Pesquisar e ler páginas |
| Código | Ler os repositórios da ficha e os logs do GitHub Actions deles; alterar só com proposta aprovada |
| Revisar | Conferir o código que um colega fez com o que foi pedido, antes de o PR chegar a você |
| Banco de dados | Consultar, só para ler, os bancos MySQL apontados na ficha |
| Rotas de API | Chamar as rotas das APIs marcadas na ficha |
| Conectores | Usar as ferramentas dos conectores MCP marcados na ficha: só consultar, ou também mudar |
| Prompts | Ler o contexto e a memória dos colegas; propor contexto novo e agente novo |

### Um turno

Um agente acorda quando algo chega para ele: uma mensagem sua, uma menção, uma demanda atribuída, uma proposta respondida, mensagens do WhatsApp, a rotina ou um pedido do Lume. Cada motivo vira uma pendência gravada no banco.

```mermaid
flowchart LR
    A["Pendências<br/>(menção, demanda,<br/>WhatsApp, rotina…)"] --> B["TurnAssembler<br/>monta SYSTEM e USER"]
    B --> C["claude -p<br/>saída em JSON Schema"]
    C --> D{"Helper confere<br/>cada item"}
    D -- vale --> E["Executa: mensagens,<br/>demandas, propostas,<br/>memória"]
    D -- não vale --> F["Recusa, com aviso<br/>na conversa"]
```

- **Sem sessão.** Cada turno é um `claude -p` novo, com o contexto montado em código: o prompt da empresa, a ficha, o manual, a equipe, as skills e a memória no SYSTEM; as pendências, as demandas, as últimas mensagens e o texto de fora no USER. O que precisa durar o agente grava na memória.
- **O modelo só escreve e propõe.** A saída é um JSON validado contra o schema; o Helper confere cada item contra as habilidades e o estado de agora, executa o que vale e registra o que recusou. Saída fora do schema é falha, nunca é consertada por heurística.
- **Contexto enxuto.** O turno leva as últimas 30 mensagens de cada conversa; do que sai dessa janela fica um resumo, escrito por quem responde. Skill grande e arquivo antigo entram só pelo nome, e o texto vem quando o agente pede. O pedido de um agente a outro diz o que fazer, o que devolver e o que fica de fora.
- **Rodadas.** Quem tem Banco de dados, Rotas de API, Conectores ou Código pede as consultas, chamadas, usos e logs na saída; o Helper as faz e chama o agente de novo com o resultado, até 3 rodadas por turno.
- **Travas contra círculo.** Uma conversa de equipe pausa depois de 20 falas de agentes sem proposta nem mudança de demanda; o Lume para de acionar a equipe depois de 6 respostas seguidas sem você escrever. Não são limites de consumo: seguram uma conversa que anda sozinha em círculo.
- **Plano esgotado.** O turno que bate no limite do plano espera a hora de volta, sem perder as pendências. Com a reserva ligada nos Ajustes, a equipe segue pelo login do `ant` (`ant auth login`), cobrada no crédito da organização do Console, e volta ao plano sozinha.

### Do pedido ao PR

```mermaid
flowchart LR
    D["Demanda"] --> P["Proposta de código<br/>uma parte por repositório"]
    P -->|Aprovar| G["Branch orbita/planeta/demanda<br/>+ clone isolado"]
    G --> W["Agente trabalha<br/>no sandbox do macOS"]
    W --> PR["Commit + PR<br/>(git e gh pelo Helper)"]
    PR --> M["Você revisa e faz o merge<br/>no painel Revisar PR ou no GitHub"]
```

O agente nunca escreve no seu repositório: trabalha num clone (`git clone --shared`) numa pasta irmã, com escrita só ali, rede só para os sites aprovados na proposta e os ganchos do git negados. O Helper traz os commits, confere autor e e-mail, sobe só branches `orbita/…`, sem push forçado, e abre o PR. O merge só sai do seu clique no painel Revisar PR, amarrado ao commit que você viu (`--match-head-commit`), sem passar por cima da proteção da branch, e um teste lê o código para garantir que nenhum agente consegue pedir merge.

## Arquitetura

```mermaid
flowchart LR
    UI["<b>Orbita.app</b><br/>SwiftUI<br/>telas, barra de menus,<br/>painel de comando"]
    CO["<b>OrbitaHelper</b><br/>LaunchAgent<br/>Company (actor): equipe,<br/>conversas, demandas,<br/>propostas, turnos"]
    UI <-->|"XPC (JSON)"| CO
    CO --- DB[("SQLite")]
    CO --- KC[("Keychain")]
    CO --> CL["claude -p<br/>um processo por turno"]
    CO --> GH["git · gh<br/>fora do sandbox"]
    CO --> WA["whatsapp-bridge<br/>Node · Baileys · só leitura"]
    CO --> DQ["db-query<br/>Node · mysql2 · só leitura"]
```

- **App.** Só interface. Não abre o banco, não chama o modelo nem os conectores: tudo passa pelo `CompanyClient`, por XPC.
- **Helper.** Processo em segundo plano que o launchd sobe no login e quando o app conecta. É o único que abre o banco, roda o `claude`, o `git` e o `gh`, toca no Keychain e chama as APIs e os conectores. Aceita conexão só do app do mesmo pacote.
- **Conectores.** O `whatsapp-bridge` e o `db-query` rodam no Node e são somente leitura por construção: o bridge não tem método de envio, e o conector de banco abre a sessão só para leitura.

| Módulo | O que tem | Depende de |
| --- | --- | --- |
| `OrbitaCore` | Tipos de domínio, contrato XPC, cron, JSON | — |
| `OrbitaStore` | SQLite via [GRDB](https://github.com/groue/GRDB.swift), lojas da empresa, imagens | Core |
| `OrbitaProviders` | `LLMProvider` e o adaptador do Claude Code, Keychain | Core |
| `OrbitaConnectors` | WhatsApp, áudio, imagens, limites do plano, cliente HTTP das APIs, cliente MCP e login dos conectores | Core |
| `OrbitaRuntime` | `Company`, montagem dos turnos, código, banco, servidor XPC, prompts | Core, Store, Providers, Connectors |
| `OrbitaDesign` | Tokens, componentes, fontes | Core |
| `Orbita` | O app SwiftUI | Core, Design |
| `OrbitaHelper` | O executável do Helper | Runtime |

**Stack:** Swift 6 com concorrência estrita, SwiftUI, SwiftPM (sem projeto Xcode), GRDB/SQLite, Swift Testing; conectores em TypeScript no Node 22, com pnpm.

## Segurança e privacidade

- **O modelo só escreve e propõe.** O que muda a empresa é executado em código, no Helper, depois de conferido.
- **Permissões em código.** Cada habilidade é checada no runtime, item por item da saída do turno.
- **Texto de fora é dado não confiável.** WhatsApp, páginas, arquivos, linhas de banco, respostas de API e resultados de conectores entram no prompt delimitados, nunca no SYSTEM (a única exceção é o texto das skills que você instala e marca na ficha). O turno que traz mensagens do WhatsApp não abre páginas, não chama APIs nem usa conectores.
- **Sem chave de API.** As chamadas saem pelo `claude`. O Órbita nunca lê, copia ou renova a credencial do Claude Code para chamar a API, e um teste confere isso. A reserva passa ao `claude` só o nome do perfil do `ant`; o login fica com o `ant`.
- **Segredos fora do modelo.** As chaves das APIs e os logins dos conectores ficam no Keychain e só o Helper os lê, na hora da chamada. A senha do banco fica no seu `.env` e vai ao conector pela entrada padrão, nunca para prompt, log ou banco do Órbita. A sessão do WhatsApp fica cifrada em disco (AES-256-GCM), com a chave no Keychain.
- **Código isolado.** Clone por demanda, sandbox do macOS, branch `orbita/…`, merge só pelo seu clique, sem push forçado e sem pular ganchos.
- **Kaggle.** Com o seletor no Kaggle, o `claude` fala com uma portaria do Helper neste Mac, que traduz para o Ollama do seu notebook. O token do notebook fica no Keychain; o que vai num turno passa pela Cloudflare e pelo Kaggle. Fora do ar, os turnos saem pelo Claude.
- **Nada chama o modelo por efeito de tela.** Abrir, digitar ou buscar não gasta plano; só enviar uma mensagem ou clicar num botão que diz isso.
- **Tudo local.** Um SQLite só (`~/Library/Application Support/Orbita/orbita.sqlite`, permissão `0600`), aberto apenas pelo Helper.

## Requisitos

| Requisito | Para quê |
| --- | --- |
| macOS 14 (Sonoma) ou mais novo | Rodar o app |
| Command Line Tools com Swift 6 (`xcode-select --install`) | Compilar. O Xcode não é necessário |
| [Claude Code](https://claude.com/claude-code) instalado e logado com a conta do seu plano | Todas as chamadas ao modelo |
| [GitHub CLI](https://cli.github.com) (`gh`) logado | Opcional: os agentes abrirem PRs |
| Node 22.18+ e pnpm | Opcional: os conectores do WhatsApp e do banco de dados, e as skills do skills.sh |

## Começando

### 1. Clonar e compilar

```sh
git clone https://github.com/lucasAlmeidaSilveira/orbita-assistente.git
cd orbita-assistente
swift build
```

### 2. Ver a demonstração

A demonstração sobe uma empresa fictícia em memória, sem Helper e sem chamar o modelo:

```sh
.build/debug/Orbita --demo                  # três órbitas; na aberta, a equipe do desenho: Ceres, Titã, Io e Europa
.build/debug/Orbita --demo=empresa-vazia    # o primeiro dia: só o Lume
```

### 3. Montar o app

```sh
Scripts/build-app.sh       # monta build/Orbita.app, com os conectores se houver Node e pnpm
Scripts/run.sh             # monta e abre
```

O app é assinado ad hoc e roda no Mac que o compilou. Na primeira abertura ele registra o Helper como LaunchAgent; se o macOS pedir, permita o Órbita em **Ajustes do Sistema › Geral › Itens de Início**. Para usar no dia a dia, feche a cópia anterior e mova o `build/Orbita.app` para `/Applications`.

> [!IMPORTANT]
> A cópia de `build/` e a de `/Applications` têm o mesmo bundle id e o mesmo nome de processo. O Helper fica com a cópia aberta por último, e o `Scripts/build-app.sh` encerra o Helper em uso. Nunca encerre o app pelo nome (`pkill -x Orbita`): use o caminho completo do binário ou o PID.

### 4. Primeiro dia

1. Em **Ajustes › Claude Code**, confira que o `claude` foi achado e está logado. "Entrar no Claude Code" abre o Terminal com `claude auth login`.
2. Ainda nos Ajustes, escreva o **manual da empresa**: quem você é, seus projetos e prioridades.
3. Converse com o **Lume** e peça o primeiro agente. Responda à entrevista e aprove a proposta.
4. Na **ficha** do agente, ligue as habilidades e aponte o que cada uma usa: repositórios (Código), `.env` e host (Banco de dados), conversas (Ler WhatsApp), APIs (Rotas de API), conectores (Conectores).
5. Ligue o **expediente** no cabeçalho ou na barra de menus, ou marque em **Ajustes › Expediente** a hora de ele ligar sozinho.
6. Se quiser: conecte os **limites do plano**, o **WhatsApp** (pelo QR) e instale **skills** do skills.sh nos Ajustes.

## Desenvolvimento

| Comando | O que faz |
| --- | --- |
| `swift build` | Compila |
| `Scripts/test.sh` | Roda os testes (um arquivo: `Scripts/test.sh --filter <NomeDoTeste>`) |
| `ORBITA_REAL_CLAUDE=1 Scripts/test.sh --filter CompanyRealClaudeTests` | Testes de ponta a ponta com o `claude` de verdade. Contam no limite do plano |
| `ORBITA_EVAL=1 Scripts/test.sh --filter CompanyEvalTests/evaluation` | Avaliação com nota: 22 pedidos fixos, julgados por conferências em código e por um juiz. Conta no limite do plano |
| `.build/debug/Orbita --demo --still --snapshot=<arquivo.png> --screen=<tela>` | Grava a captura de uma tela e sai |
| `Scripts/build-app.sh` | Monta `build/Orbita.app` |
| `Scripts/run.sh -- <opções do app>` | Monta e abre, passando opções ao app (ex.: `-- --demo`) |
| `swift Scripts/make-icon.swift` | Gera `Resources/AppIcon.icns` |
| `cd Sidecars/whatsapp-bridge && pnpm install && pnpm test` | Testes do conector do WhatsApp |
| `cd Sidecars/db-query && pnpm install && pnpm test` | Testes do conector de banco de dados |

> [!NOTE]
> Só com as Command Line Tools, `swift test` puro compila mas não executa nenhum teste e sai com 0. Use sempre `Scripts/test.sh`.

As opções de captura (`--screen`, `--click`, `--type`, `--key`, `--size`, `--plano`, `--claude-code` e outras) estão documentadas em [`Sources/Orbita/LaunchOptions.swift`](Sources/Orbita/LaunchOptions.swift).

**Convenções.** Swift 6 com concorrência estrita; tipos de domínio `Codable` e `Sendable`; modelos de tela `@Observable @MainActor final class`; Views falam só com o `CompanyClient`; testes com Swift Testing; cores, fontes e tamanhos só dos tokens de `OrbitaDesign`; commits pequenos, em português, no imperativo.

**Testes que leem o código.** Alguns testes falham se o código ganhar o que não pode: merge fora do clique do usuário ou push forçado, encerrar processo pelo nome, ler a credencial do Claude Code, método de envio no bridge, instrução que grave no `db-query`.

### Mudando com o Claude Code

O repositório está preparado para ser alterado com o Claude Code:

1. Abra uma sessão na raiz e descreva o ajuste. O [`CLAUDE.md`](CLAUDE.md) traz os comandos, as convenções e as armadilhas; as regras de `.claude/rules/` carregam ao mexer em interface, WhatsApp ou runtime.
2. Se a mudança altera algo descrito em `docs/`, o documento muda no mesmo commit.
3. Para mudanças maiores, peça a revisão do subagente `spec-reviewer`, que confere o código contra o pedido e os contratos.
4. Um gancho exige `swift build` passando antes de a sessão encerrar. Rode também `Scripts/test.sh` antes do commit.

## Estrutura do repositório

```text
.
├── Package.swift
├── Sources/
│   ├── OrbitaCore/          tipos de domínio, contrato XPC, cron, JSON
│   ├── OrbitaStore/         SQLite (GRDB), lojas, imagens
│   ├── OrbitaProviders/     Claude Code (LLMProvider), Keychain
│   ├── OrbitaConnectors/    WhatsApp, áudio, imagens, limites do plano, APIs, conectores MCP
│   ├── OrbitaRuntime/       Company, turnos, código, banco, XPC, prompts
│   ├── OrbitaDesign/        tokens, componentes, fontes
│   ├── Orbita/              o app SwiftUI
│   └── OrbitaHelper/        o executável do Helper
├── Tests/                   Swift Testing, um alvo por módulo
├── Sidecars/
│   ├── whatsapp-bridge/     WhatsApp por JSON-RPC (Node, Baileys, só leitura)
│   └── db-query/            consultas MySQL (Node, mysql2, só leitura)
├── Scripts/                 build, testes, execução e ícone
├── Resources/               Info.plist, plist do LaunchAgent, ícone
├── docs/                    arquitetura, contratos, design, prompts
├── LICENSES/                licenças de código de terceiros
├── .claude/                 regras, subagente e gancho do Claude Code
└── CLAUDE.md                instruções para o Claude Code
```

## Documentação

| Documento | Conteúdo |
| --- | --- |
| [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md) | As peças, como um turno roda, código, banco, APIs, WhatsApp, Claude Code, persistência e riscos |
| [`docs/CONTRACTS.md`](docs/CONTRACTS.md) | Tipos, saídas do modelo, XPC, banco e JSON-RPC. Prevalece em caso de conflito |
| [`docs/AGENTS.md`](docs/AGENTS.md) | Os prompts e o que entra em cada chamada ao modelo |
| [`docs/DESIGN.md`](docs/DESIGN.md) | Identidade visual, tokens, componentes, estados, telas e acessibilidade |
| [`docs/design/`](docs/design/) | Os desenhos de referência, em imagem e em HTML |
| [`docs/phases/`](docs/phases/) | Histórico do app antigo, de trajetórias. Cita telas e arquivos que não existem mais |

## Limites conhecidos

- **Cota do plano compartilhada.** A equipe usa a mesma cota que você usa programando. Não há limite de consumo, só a pausa quando o plano esgota; o anel da barra de menus mostra o uso.
- **WhatsApp não oficial.** O bridge usa um cliente não oficial, e o número pode sofrer restrição mesmo só lendo.
- **API sem Aprovar.** Marcar uma API dá ao agente tudo o que a chave dela alcança, em qualquer rota e método. Prefira chaves com o menor alcance possível.
- **Skills são texto de terceiros.** Entram no prompt dos agentes que as têm na ficha. Não dão ferramenta nem permissão, mas leia o texto e a auditoria antes de marcar.
- **Dados no prompt.** O que uma consulta ao banco ou uma API devolve vai para o modelo, pelo Claude Code.
- **Ainda não exercitado de verdade:** o `git push` e o `gh` contra o GitHub real, o `db-query` contra um MySQL real e um turno com imagem no `claude` real (os testes usam versões de mentira).

A lista completa, com o que segura cada risco, está em [Riscos e limites conhecidos](docs/ARCHITECTURE.md#riscos-e-limites-conhecidos).

## Créditos e licenças

- A leitura e a matemática dos limites do plano do Claude Code vieram do Orbita antigo, sob a licença MIT: [`LICENSES/orbita-MIT.txt`](LICENSES/orbita-MIT.txt).
- Fontes embutidas: [Space Grotesk](Sources/OrbitaDesign/Fonts/SpaceGrotesk-OFL.txt) e [JetBrains Mono](Sources/OrbitaDesign/Fonts/JetBrainsMono-OFL.txt), sob a SIL Open Font License.
- Dependências: [GRDB.swift](https://github.com/groue/GRDB.swift), [Baileys](https://github.com/WhiskeySockets/Baileys) e [mysql2](https://github.com/sidorares/node-mysql2), cada uma com a sua licença.

O Órbita é um projeto de uso pessoal e não tem licença própria de distribuição.
