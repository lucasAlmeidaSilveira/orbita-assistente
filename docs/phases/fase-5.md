# Fase 5 — Sistema completo

## Objetivo
Modo Fluxo com trajetórias editáveis, Janssen, widgets declarativos e mais provedores.

## Ler antes
`docs/CONTRACTS.md` seções 3 e 6, `docs/AGENTS.md` (Janssen, genérico), `docs/DESIGN.md` (Trajectory, Port, AgentCard), `docs/design/source/Fluxo.dc.html`.

## Escopo
1. Modo Fluxo: faixas por órbita, colunas por profundidade (layout em camadas fora da main thread), trajetórias com rótulo e contagem do dia, arrastar de uma saída a uma entrada compatível, inspetor da trajetória (carga, condição, entrega imediata/agrupada, eventos do dia, pausar, remover), auto-organizar.
2. Fonte `system` (memória, CPU, processos) e agente Janssen (coleta determinística, LLM só para o alerta). A fonte `claude-code` da fase 7 segue este mesmo molde: uma fonte que publica `MetricSample` sem LLM. Não amarre o código da fonte ao Janssen.
3. `WidgetRenderer` com o catálogo de `CONTRACTS.md` 6 usando Swift Charts.
4. `OpenAIProvider` e `LocalProvider` (Ollama), escolha por agente na tela Modelos.

## Herdado da fase 1
- O runtime grava `Trajectory.condition` e `Delivery.batched`, mas ainda não os usa: tudo é entregue na hora e a condição não chega ao prompt do destino. Implementar junto com o inspetor da trajetória.
- Só o laço direto (agente alimentando a si mesmo) é recusado. Ciclos maiores (A → B → A) com autonomia `.act` podem chamar o modelo sem parar até existir o orçamento da fase 6: decidir aqui se o Fluxo recusa ciclos.

## Critérios de aceite
- Conectar e desconectar agentes no Fluxo muda o roteamento real do barramento (teste).
- Conexão incompatível é recusada com explicação.
- Janssen alerta só após 5 minutos acima do limite (teste com relógio controlado).
- Trocar o modelo de um agente não exige reiniciar o app.

## Prompt sugerido
> Leia `docs/phases/fase-5.md` e os arquivos citados e planeje em `docs/phases/fase-5-plano.md`.
