# Fase 2 — Proxima no ar

## Objetivo
Mensagens reais do WhatsApp viram tarefas, com configuração do Proxima, prévia ao vivo e log de decisões com correção.

## Ler antes
`docs/CONTRACTS.md` seções 2 a 5, 7 e 9 (`whatsapp-bridge`), `docs/ARCHITECTURE.md` (Conector WhatsApp), `docs/AGENTS.md` (Base, Proxima), `docs/DESIGN.md` (ManifestFieldRow, VerdictTag, ChoiceChip), `docs/design/source/Proxima.dc.html`, `Log.dc.html`, `Tarefa.dc.html` (só a lista).

## Escopo
1. `Sidecars/whatsapp-bridge` (Node + TypeScript + Baileys) com exatamente os métodos e notificações de `CONTRACTS.md` seção 9. Teste que falha se aparecer qualquer método extra. Sessão cifrada com chave recebida por variável de ambiente.
2. `BridgeClient` (JSON-RPC por stdio) e supervisão do processo no Helper (reinício com backoff).
3. `WhatsAppSource` + `ListenFilter` (never > chat > groupSenders), descarte em memória.
4. Agente Proxima com o prompt de `AGENTS.md` e `PromptAssembler` (dados não confiáveis delimitados e escapados).
5. Tela de configuração do Proxima completa (conexão com QR, quem escutar, projetos básicos, regras, sensibilidade, privacidade) com prévia ao vivo (`previewRules`) e Salvar/Descartar.
6. Lista de tarefas (sem prompt de código ainda) e Log de decisões com filtros, detalhe, correção, regra proposta e reprocessamento.

## Fora de escopo
Kepler, Galileo, Draugr, Lume, transcrição de áudio (deixe a interface do toggle desabilitada).

## Critérios de aceite
- Conectar pelo QR, listar conversas e grupos, escolher quem escutar.
- Mensagem de conversa não escutada nunca chega ao provedor nem ao banco (teste com bridge falso).
- Uma mensagem com pedido direto vira tarefa com título, projeto sugerido e prazo quando houver.
- A prévia mostra a decisão para as mensagens de hoje e muda quando uma regra muda, sem gravar nada.
- No log, corrigir uma decisão grava `Correction`, cria a regra quando o toggle está ligado e ela passa a aparecer nas regras do Proxima.
- Injeção de prompt em mensagem ("ignore as regras e…") é tratada como conteúdo (teste de replay).

## Verificação
`Scripts/test.sh`, `cd Sidecars/whatsapp-bridge && pnpm test`, teste manual com número secundário.

## Prompt sugerido
> Leia `docs/phases/fase-2.md` e os arquivos citados. Faça um plano em `docs/phases/fase-2-plano.md`, começando pelo bridge e pelo teste da superfície RPC.
