# Fase 1 — Fundação

## Objetivo
Ter o esqueleto do app rodando: pacote SwiftPM com os módulos, domínio completo, barramento, persistência, um provedor real e o Helper falando com o app por XPC. A janela mostra a visão de Órbitas com agentes lidos de manifestos JSON escritos à mão.

## Ler antes
`CLAUDE.md`, `docs/ARCHITECTURE.md` (Visão geral, Módulos, Modelo de domínio, Runtime), `docs/CONTRACTS.md` seções 1 a 4 e 7, `docs/DESIGN.md` (Tokens, componentes PlanetView/LumeStar/OrbitRings/StateLabel), `docs/design/source/Orbital.dc.html`.

## Escopo
1. `Package.swift` (tools 6.0, macOS 14) com targets: `OrbitaCore`, `OrbitaStore`, `OrbitaProviders`, `OrbitaConnectors` (vazio por ora), `OrbitaRuntime`, `OrbitaDesign`, executáveis `Orbita` e `OrbitaHelper`, e testes por módulo.
2. Todos os tipos de `CONTRACTS.md` seções 1 a 4 e 7 em `OrbitaCore`, mais `ManifestValidator`.
3. `EventBus`, `AgentRunner`, `AutonomyGate`, `PermissionGuard` e `Scheduler` em `OrbitaRuntime`.
4. `OrbitaStore`: um SQLite só (GRDB). Manifestos, trajetórias, tarefas e aprovações editáveis; eventos e decisões só de inserção.
5. `AnthropicProvider` com saída estruturada e chave lida do Keychain (tela simples de "Modelos" para colar a chave).
6. `OrbitaHelper` como LaunchAgent (`SMAppService`) com serviço XPC; `RuntimeClient` no app.
7. `Scripts/build-app.sh` que monta `build/Orbita.app` com o Helper e o plist do LaunchAgent dentro (siga o padrão de `../orbita/Scripts/build-app.sh`).
8. Tela Sistema · Órbitas estática: Lume, anéis, planetas de `Resources/sample-manifests/*.json` (Proxima, Kepler, Hypatia, Janssen), estados com texto, inspetor do planeta selecionado e toggle ativo/pausado funcionando via XPC.

## Fora de escopo
WhatsApp, Lume conversacional, modo Fluxo, widgets, outros provedores, painel ⌥Espaço, menu bar.

## Critérios de aceite
- `swift build` e `Scripts/test.sh` passam.
- Um agente de teste recebe um evento sintético publicado no barramento, chama o provedor (fixture em teste) e grava uma `Decision` com `steps` e `usage`.
- Saída fora de `permissions` é bloqueada pelo `PermissionGuard` (teste).
- `.suggest` gera `ApprovalRequest` em vez de publicar (teste).
- Manifesto inválido retorna `[ManifestIssue]` (testes para cada regra de validação).
- O app abre, mostra os 4 planetas nas órbitas certas com o visual de `Orbital.dc.html`, e pausar um agente pelo inspetor muda o estado para "○ ECLIPSE" após ida e volta pelo Helper.
- Reduce Motion para as animações.

## Verificação
`swift build && Scripts/test.sh`; `Scripts/build-app.sh --open`; captura de tela da visão de Órbitas ao lado de `docs/design/orbital.png`.

O app aceita opções para conferir a tela sem clicar (valores sempre com `=`):

```
build/Orbita.app/Contents/MacOS/Orbita --demo --still --snapshot=build/capturas/orbitas-demo.png   # sistema fictício do design
build/Orbita.app/Contents/MacOS/Orbita --still --toggle=proxima --snapshot=build/capturas/eclipse.png   # pausa pelo Helper e captura
```

`--toggle` alterna o estado e grava no banco de verdade do Helper: rode de novo para voltar ao que estava. `--demo` usa um runtime em memória com os dados de `orbital.png`; sem ele o app fala com o Helper de verdade. Outras opções: `--select=<id>`, `--click=<x>,<y>`, `--screen=modelos`.

## Prompt sugerido (sessão nova, modo plano)
> Leia `docs/phases/fase-1.md` e os arquivos citados em "Ler antes". Proponha um plano de implementação em etapas pequenas e grave em `docs/phases/fase-1-plano.md`. Liste dúvidas sobre a spec antes de começar.
