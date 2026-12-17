# Órbita — empresa de agentes de IA para macOS

App macOS nativo (SwiftUI) em que agentes de IA ("planetas"), cada um com cargo, contexto e habilidades, conversam entre si, dividem demandas e fazem propostas ao usuário. O Lume (a estrela) é o agente principal: cria e muda agentes e aciona a equipe para atender o que o usuário pede a ele, com o expediente ligado ou não. Tudo sai pelo Claude Code do Mac, no limite do plano, sem chave de API; com o seletor no Kaggle, quem responde é o modelo que o usuário roda num notebook dele. Uso pessoal. Interface em pt-BR.

## Como o trabalho anda
O app está pronto. Não há fases: o trabalho são ajustes e implementações pedidos direto pelo usuário, sem spec nem plano. O miolo foi refeito como empresa de agentes em 12/2026, no lugar do sistema de trajetórias; `docs/phases/` é só o histórico de como o app antigo foi construído, e cita telas e arquivos que não existem mais.

## Documentação (como o app funciona hoje; leia a parte que a mudança toca)
- Arquitetura: `docs/ARCHITECTURE.md`
- Contratos (tipos, saídas do modelo, XPC, banco, JSON-RPC): `docs/CONTRACTS.md` — prevalece sobre a arquitetura em caso de conflito
- Visual e telas: `docs/DESIGN.md` e os desenhos em `docs/design/`
- Prompts e o que entra em cada chamada ao modelo: `docs/AGENTS.md`
- A mudança altera algo descrito nesses documentos? Atualize o documento no mesmo commit.
- Pedido ambíguo, ou que bate de frente com os contratos ou com as armadilhas abaixo? Pergunte antes de implementar.

## Comandos
- Build: `swift build`
- Testes: `Scripts/test.sh` (um arquivo: `Scripts/test.sh --filter <NomeDoTeste>`). Só com Command Line Tools, `swift test` puro compila mas não executa nenhum teste e sai com 0
- Testes com o `claude` de verdade: `ORBITA_REAL_CLAUDE=1 Scripts/test.sh --filter CompanyRealClaudeTests`. Contam no limite do plano: só a pedido do usuário
- Avaliação com nota (22 pedidos fixos, com juiz): `ORBITA_EVAL=1 Scripts/test.sh --filter CompanyEvalTests/evaluation` (as opções estão em `Tests/OrbitaRuntimeTests/CompanyEvalTests.swift`). Conta no limite do plano: só a pedido do usuário
- Kaggle com o `claude` instalado e um notebook de mentira (não gasta o plano): `ORBITA_KAGGLE_CLAUDE=1 Scripts/test.sh --filter KaggleClaudeTests`. Rode ao mexer na portaria ou quando o Claude Code mudar de versão
- Conferir uma tela: `.build/debug/Orbita --demo --still --snapshot=<arquivo.png> --screen=<tela>` (as opções estão em `Sources/Orbita/LaunchOptions.swift`)
- App empacotado: `Scripts/build-app.sh` (só Command Line Tools, sem Xcode)
- Ícone do app: `swift Scripts/make-icon.swift` grava `Resources/AppIcon.icns` (o build só copia; rode de novo se a marca mudar)
- Rodar a versão atual: `Scripts/run.sh` (monta e abre; opções do app depois de `--`, ex.: `Scripts/run.sh -- --demo`). Toma o Helper da cópia instalada enquanto estiver aberto
- Bridge: `cd Sidecars/whatsapp-bridge && pnpm install && pnpm test`
- Conector de banco de dados: `cd Sidecars/db-query && pnpm install && pnpm test`

## Convenções
- Swift 6 com concorrência estrita; tipos de domínio `Codable` + `Sendable`
- SwiftPM, macOS 14+, sem projeto Xcode
- Módulos: OrbitaCore → (Store, Providers, Connectors) → Runtime; OrbitaDesign só depende de Core
- Views nunca chamam provedor, banco ou sidecar: só o `CompanyClient` (XPC)
- Agente é ficha (dados), nunca código específico por agente
- O modelo só escreve e propõe: o que muda a empresa é executado em código no Helper, depois de conferido
- Modelos de tela são `@Observable @MainActor final class`
- Testes com Swift Testing (`import Testing`)
- Commits pequenos, mensagem em português no imperativo

## Armadilhas
- O `whatsapp-bridge` é somente leitura: nunca adicione método de envio
- O `db-query` e a habilidade Banco de dados são somente leitura: nunca adicione instrução que grave, `multipleStatements`, sessão de escrita nem jeito de pular o `ReadOnlySQL` (um teste lê o código para isso). Usuário e senha de banco vêm do `.env` apontado na ficha, na hora da consulta: nunca vão para o banco do Órbita, o Keychain, um log, um prompt ou os argumentos de um processo
- O merge só sai do clique do usuário no painel Revisar PR: `gh pr merge` existe só no `PullRequestService`, com `--match-head-commit`, e só o pedido `mergePullRequest` o chama. Nunca ponha merge na saída de um turno nem num cartão de proposta, e nunca adicione `--admin`, `--auto`, push forçado, push de branch que não seja a de uma liberação nem jeito de pular ganchos (um teste lê o código para isso). Código de repositório só muda com proposta aprovada, na pasta de trabalho da liberação
- Os logs do GitHub Actions são só leitura: quem lê é o Helper, pelo `ActionsLogs`, com `gh api --method GET` e só nos repositórios da ficha. Não adicione rodar de novo, cancelar nem disparar workflow, e não dê rede nem `gh` ao agente para isso
- Comando de agente roda sempre no sandbox, e a liberdade dele (registros de pacotes, portas deste Mac, Docker) sai de listas no código: nunca ponha `github.com`, `api.github.com`, curinga ou bucket em `PackageRegistries` (seria caminho para push, merge ou vazamento), nem `allowAllUnixSockets`, nem o socket do Docker em `allowUnixSockets` (ele vale por acesso ao Mac inteiro). O Docker só pela portaria do turno (`DockerGate`), e o que entrar em `DockerPolicy` é lista do que pode, nunca do que não pode. A execução começa numa pasta vazia, e não na de trabalho: senão o `pnpm install` quebra
- Até 4 turnos com ferramentas rodam juntos (`ClaudeCodeProvider.toolConcurrency`), somando as órbitas: o que um turno toca fora da pasta dele precisa aguentar outro ao mesmo tempo. Todo `fetch` e `push` passa pela vez do repositório no `CodeWorkspace`, e pelo Kaggle roda um por vez. A retomada das demandas paradas (`Company+Resume.swift`) decide em código, sem chamar o modelo para isso: não tire a trava de 4 seguidas, nem retome o que o usuário mandou parar ou um turno que falhou
- A aprovação das recomendadas (`Company+Automatic.swift`) é a única proposta que vale sem o clique do usuário, e só com a chave dele ligada. O motivo escrito pelo modelo não dispensa nenhuma conferência; nunca tire a trava de 10 seguidas, nem aprove sozinho a que saiu de turno com mensagens do WhatsApp, nem ponha o merge nela
- Texto de fora (WhatsApp, páginas, arquivos) entra no prompt delimitado como dado não confiável (ver `docs/AGENTS.md`), nunca no SYSTEM
- O SVG de uma fala vem do modelo: só o `SVGRenderer` o desenha, como imagem (`<img>`), sem JavaScript e com a CSP fechada. Nunca o ponha direto numa página nem afrouxe a CSP: com rede, um SVG ditado por texto de fora levaria dados embora (um teste confere)
- Aprendizado da equipe chega ao turno de todos os agentes: o turno com mensagens do WhatsApp nunca grava nem corrige um (`Company.record`), ele entra no USER escapado, como experiência e não como ordem, e não dá ferramenta nem permissão. A busca dos que entram é em código (`LessonIndex`), e o bloco tem o mesmo teto com qualquer tamanho de base: não ponha chamada ao modelo nem dependência para isso, nem título que não combina com o turno
- Habilidades e permissões são checadas em código no runtime, nunca só no prompt
- Não há chave de API do modelo: tudo sai rodando o `claude`. Nunca leia o token dele, nem o do `ant`, para chamar a API. A única exceção ao ambiente limpo é a reserva para quando o plano acaba: só o nome do perfil do `ant` em `ANTHROPIC_PROFILE` e o caminho da pasta dele em `ANTHROPIC_CONFIG_DIR` (mais `CLAUDE_CODE_MAX_RETRIES`), só com o plano esgotado e a reserva ligada nos Ajustes; nunca uma chave ou um token no ambiente, num argumento ou no banco. A outra exceção é o Kaggle, abaixo. No Keychain ficam só a chave que cifra a sessão do WhatsApp, as chaves das APIs que o usuário cadastra nos Ajustes (`api.<nome>`), o login ou a chave dos conectores (`mcp.<nome>`) e o token do notebook do Kaggle (`kaggle.token`)
- Kaggle: quem roda o turno continua sendo o `claude`, e só a portaria do Helper (`KaggleGate`, em `127.0.0.1`) fala com o notebook. Ao `claude` vão só o endereço dela e o bilhete sorteado da execução (`ANTHROPIC_BASE_URL`, `ANTHROPIC_AUTH_TOKEN`; um teste lê o código para isso): nunca o endereço nem o token do notebook, que também não vão a log, banco, argumento de processo ou tela. A saída do modelo que não serve é falha do turno, nunca consertada; o notebook fora do ar manda o turno para o Claude, com aviso. Mudou uma regra em `agente.md` ou `lume.md`, ou um campo da saída, mude também o `-enxuto.md` e o `leanSchema`
- Rotas de API: quem chama é o Helper, depois de conferir que a API está marcada na ficha e que o endereço fica no dela (`Company.runCalls`), e nenhuma chamada sai no turno com mensagens do WhatsApp. A chave nunca vai ao modelo (prompt, resposta, aviso), a log, ao banco ou a argumento de processo. Não dê ao `claude` ferramenta de rede nem tire o `--safe-mode` para isso
- Conectores (MCP): o cliente é o Helper, nunca o `claude`, e valem as regras das Rotas de API (só os da ficha, nada no turno com mensagens do WhatsApp, login fora do modelo, do log, do banco e de argumento de processo). Só consulta é o padrão da ficha: a ferramenta sem `readOnlyHint` só sai com `canChange` (`Company.runConnectorCalls`). O que o servidor escreve (descrição e resultado) entra no USER como dado, nunca no SYSTEM. O login com a conta vale só para o endereço inteiro em que foi feito. Só servidor com endereço: não rode servidor MCP local (`npx …`). Renovar token existe só no `ConnectorLogin.swift`, para esse login (um teste lê o código para isso)
- Cada órbita é uma `Company` com o banco, as skills e as chaves dela (`OrbitHub`): nada de uma entra em outra. O que é do Mac (Claude Code, limites do plano, vez dos turnos com ferramentas, sessão do WhatsApp, "Nunca ler", privacidade) vem do `CompanyShare` e do banco da original. Preferência de tela nova que seja de uma empresa leva a órbita na chave, e a original não muda de banco nem de chave
- Nada chama o modelo por efeito de tela (abrir, digitar, buscar), e não há limite de consumo: não reintroduzir
- Este app está instalado em `/Applications/Orbita.app` (`dev.orbita.assistente`) e é o que o usuário usa no dia a dia. A cópia instalada e a do `build/` têm o mesmo bundle id e o mesmo nome de processo: nunca encerre processo pelo nome (`pkill -x Orbita`), só pelo caminho completo do binário ou pelo PID (um teste lê o código para isso). O Helper fica com a cópia aberta por último
- Atualize a cópia instalada só quando o usuário pedir: `Scripts/build-app.sh`; encerre a de `/Applications` pelo caminho; `launchctl kill SIGTERM gui/$(id -u)/dev.orbita.assistente.helper`; confira que o pacote de lá é `dev.orbita.assistente` e troque pelo novo. Se o binário do Helper mudou, o Keychain pede acesso de novo
- O banco de antes da empresa fica em `~/Library/Application Support/Orbita/orbita-antes-da-empresa.sqlite`. Nada lê essa cópia, e ela é do usuário: não apague
- Depois de mudar um enum ou struct público, sinal 11 na suíte é objeto velho: `swift package clean`
- O VM/CI pode não ter Swift: se `swift` não existir, diga isso em vez de pular a verificação

## Ao terminar uma tarefa
Mostre o comando de verificação que rodou e a saída. Não diga "pronto" sem evidência.
