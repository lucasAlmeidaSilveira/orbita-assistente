# Órbita — assistente de IA com agentes para macOS

App macOS nativo (SwiftUI) em que agentes de IA ("planetas") orbitam um orquestrador
("Lume"). Uso pessoal. Interface em pt-BR.

## Como o trabalho anda
O app está pronto. Não há fases novas: o trabalho agora são ajustes e implementações pedidos direto pelo usuário, sem spec nem plano de fase. A fase 9 (`docs/phases/fase-9.md` e `fase-9-plano.md`), a última, fechou em 04/12/2026: `docs/phases/` é só o histórico de como o app foi construído.

Nesta branch (`empresa`) o miolo está sendo refeito como uma empresa de agentes que conversam: o desenho, as etapas e o estado de cada uma estão em `docs/EMPRESA.md`, que vale sobre os documentos abaixo onde eles divergem. O Helper daqui só atende a empresa; a casca antiga só abre nas demonstrações antigas (`--demo`, `--demo=cheio`…) e a nova, em `--demo=empresa`.

## Documentação (como o app funciona hoje; leia a parte que a mudança toca)
- Arquitetura: `docs/ARCHITECTURE.md`
- Contratos (tipos, JSON Schema, XPC, JSON-RPC): `docs/CONTRACTS.md` — prevalece sobre a arquitetura em caso de conflito
- Visual e telas: `docs/DESIGN.md`, `docs/design/source/*.dc.html` e as imagens em `docs/design/`
- Prompts e saídas dos agentes: `docs/AGENTS.md`
- A mudança altera algo descrito nesses documentos? Atualize o documento no mesmo commit.
- Pedido ambíguo, ou que bate de frente com os contratos ou com as armadilhas abaixo? Pergunte antes de implementar.

## Comandos
- Build: `swift build`
- Testes: `Scripts/test.sh` (um arquivo: `Scripts/test.sh --filter <NomeDoTeste>`). Só com Command Line Tools, `swift test` puro compila mas não executa nenhum teste e sai com 0
- App empacotado: `Scripts/build-app.sh` (só Command Line Tools, sem Xcode)
- Ícone do app: `swift Scripts/make-icon.swift` grava `Resources/AppIcon.icns` (o build só copia; rode de novo se a marca ou os tokens mudarem)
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
- O acesso pelo plano do Claude Code (escolhido em Modelos) é só rodando o `claude`: nunca leia o token dele para chamar a API
- Este app está instalado em `/Applications/Orbita.app` (`dev.orbita.assistente`) e é o que o usuário usa no dia a dia; o Orbita antigo (`io.github.lucasalmeidasilveira.orbita`, código em `../orbita`) foi para o Lixo em 2026-12-04. A cópia instalada e a do `build/` têm o mesmo bundle id e o mesmo nome de processo: nunca encerre processo pelo nome (`pkill -x Orbita`), só pelo caminho completo do binário ou pelo PID (um teste lê o código para isso). O Helper fica com a cópia aberta por último
- Atualize a cópia instalada só quando o usuário pedir: `Scripts/build-app.sh`; encerre a de `/Applications` pelo caminho; `launchctl kill SIGTERM gui/$(id -u)/dev.orbita.assistente.helper`; confira que o pacote de lá é `dev.orbita.assistente` e troque pelo novo. Se o binário do Helper mudou, o Keychain pede acesso de novo
- A saída do app antigo continua na tela Fontes (acha pelo bundle id, só com o clique do usuário); em testes e na demonstração, use o app antigo de mentira (`--antigo=`)
- O VM/CI pode não ter Swift: se `swift` não existir, diga isso em vez de pular a verificação

## Ao terminar uma tarefa
Mostre o comando de verificação que rodou e a saída. Não diga "pronto" sem evidência.
