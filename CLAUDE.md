# Órbita — assistente de IA com agentes para macOS

App macOS nativo (SwiftUI) em que agentes de IA ("planetas") orbitam um orquestrador
("Lume"). Uso pessoal. Interface em pt-BR.

## Fonte da verdade (leia antes de implementar)
- Arquitetura: `docs/ARCHITECTURE.md`
- Contratos (tipos, JSON Schema, XPC, JSON-RPC): `docs/CONTRACTS.md` — prevalece sobre a arquitetura em caso de conflito
- Visual e telas: `docs/DESIGN.md`, `docs/design/source/*.dc.html` e as imagens em `docs/design/`
- Prompts e saídas dos agentes: `docs/AGENTS.md`
- Fase atual e critérios de aceite: `docs/phases/`
- A spec não cobre algo, ou você quer divergir dela? Pare e pergunte antes de implementar.

## Comandos
- Build: `swift build`
- Testes: `Scripts/test.sh` (um arquivo: `Scripts/test.sh --filter <NomeDoTeste>`). Só com Command Line Tools, `swift test` puro compila mas não executa nenhum teste e sai com 0
- App empacotado: `Scripts/build-app.sh` (criado na fase 1; só Command Line Tools, sem Xcode)
- Rodar a versão atual: `Scripts/run.sh` (monta e abre; opções do app depois de `--`, ex.: `Scripts/run.sh -- --demo`)
- Sidecars: `cd Sidecars/<nome> && pnpm install && pnpm test`

## Convenções
- Swift 6 com concorrência estrita; tipos de domínio `Codable` + `Sendable`
- SwiftPM, macOS 14+, sem projeto Xcode (mesmo padrão do repositório `../orbita`)
- Módulos: OrbitaCore → (Store, Providers, Connectors) → Runtime; OrbitaDesign só depende de Core
- Views nunca chamam provedor, banco ou sidecar: só o `RuntimeClient` (XPC)
- Agente é manifesto (dados), nunca código específico por agente
- Modelos de tela são `@Observable @MainActor final class`
- Testes com Swift Testing (`import Testing`)
- Commits pequenos, mensagem em português no imperativo

## Armadilhas
- O `whatsapp-bridge` é somente leitura: nunca adicione método de envio
- Mensagens externas entram no prompt delimitadas como dados não confiáveis (ver `docs/AGENTS.md`)
- Permissões e autonomia são checadas em código no runtime, nunca só no prompt
- Chaves de API e sessão do WhatsApp só no Keychain
- O acesso pelo plano do Claude Code (fase 8) é só rodando o `claude`: nunca leia o token dele para chamar a API
- O Orbita antigo (`/Applications/Orbita.app`, bundle id `io.github.lucasalmeidasilveira.orbita`, código em `../orbita`) tem o mesmo nome de processo deste app. Desde a fase 7 ele sai pela tela Fontes, só com o clique do usuário; em testes e na demonstração, use o app antigo de mentira (`--antigo=`). Nunca encerre processo pelo nome (`pkill -x Orbita`), nem depois de ele ir para o Lixo: o app o acha só pelo bundle id, e um teste lê o código para isso. Não instale este app por cima de `/Applications/Orbita.app`
- O VM/CI pode não ter Swift: se `swift` não existir, diga isso em vez de pular a verificação

## Ao terminar uma tarefa
Mostre o comando de verificação que rodou e a saída. Não diga "pronto" sem evidência.
