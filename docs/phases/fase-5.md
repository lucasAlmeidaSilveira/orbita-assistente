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

## Herdado da fase 4
- O teste no histórico só reproduz mensagens. Um agente com gatilho `event(task)` conta como testado sem itens; reproduzir as tarefas dos últimos 7 dias pede um resultado de teste por tarefa (hoje `PreviewItem` é por mensagem).
- A "interface gerada" do Lançar é o cartão do teste (`TestResultCard`). O `WidgetSpec` e o `WidgetRenderer` do item 3 entram nesse lugar.
- A posição dos planetas segue tabelas fixas até cinco por órbita (`OrbitLayout.angle`). Com o modo Fluxo e mais agentes, conferir se os rótulos continuam sem se cruzar.
- Da fase 3, sem tocar na fase 4: teste do contato posto em "Nunca ler" enquanto a tarefa esperava na fila; teste do `Shimmer` parado com Reduce Motion; o marcador ⟨…⟩ quebrando no fim da linha do editor; "Projeto Loja" em violeta no texto; mesclar tarefas descartando o prompt sem avisar; histórico de versões do prompt; correção pelo log de uma decisão do Kepler ou do Galileo; duplicata com confiança baixa.

## Critérios de aceite
- Conectar e desconectar agentes no Fluxo muda o roteamento real do barramento (teste).
- Conexão incompatível é recusada com explicação.
- Janssen alerta só após 5 minutos acima do limite (teste com relógio controlado).
- Trocar o modelo de um agente não exige reiniciar o app.

## Prompt sugerido
> Leia `docs/phases/fase-5.md` e os arquivos citados e planeje em `docs/phases/fase-5-plano.md`.
