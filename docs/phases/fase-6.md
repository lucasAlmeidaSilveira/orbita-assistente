# Fase 6 — Acabamento

## Objetivo
Acesso rápido, notificações, limites de gasto e acessibilidade revisada.

## Escopo
1. Painel de comando em `NSPanel` com atalho global ⌥Espaço, falando com o Lume.
2. `MenuBarExtra` com estado do Lume, agentes ativos e fila "Aguardando você". O anel e o painel de limites do Claude Code (hoje no app `../orbita`) entram neste mesmo item na fase 7: deixe o conteúdo em seções para receber mais uma, e não crie um segundo item na barra.
3. Notificações acionáveis (Aprovar / Recusar) para `ApprovalRequest` e alertas urgentes.
4. Orçamento por agente (tokens/dia, chamadas/minuto) com eclipse automático e aviso.
5. Revisão de VoiceOver, navegação por teclado no grafo e Reduce Motion em todas as telas.
6. Transcrição local de áudio (Speech ou WhisperKit) ligada ao toggle da configuração do Proxima.

## Herdado da fase 2
- `Budget` (`maxCallsPerMinute`, `maxTokensPerDay`) existe no manifesto e nada o confere. O item 4 precisa valer para tudo o que chama o modelo em nome do agente: a decisão, a prévia ao vivo, a proposta de regra e o reprocessamento depois de uma correção.
- A fila de cada agente guarda 200 eventos e a da fonte WhatsApp 1.000; numa rajada maior as mais antigas ficam gravadas sem decisão e sem aviso. Com o orçamento, decidir o que o log mostra nesse caso.

## Herdado da fase 4
- "Lume propõe uma regra" no log (hoje feita pelo modelo do agente corrigido) e o cartão "Lume sugere: escutar Fulano" ficaram para esta fase, junto com o painel ⌥Espaço, que também fala com o Lume.
- O alerta do Draugr só aparece no log (URGENTE / ATENÇÃO). A notificação do item 3 é quem o leva até você; o `level` do alerta já vem na saída.
- O Lume roda no modelo mais capaz a cada mensagem, com até 3 rodadas, e o teste no histórico faz até 20 chamadas do modelo do agente. O orçamento do item 4 precisa cobrir as duas coisas.
- O microfone da barra do Lume e do Lançar está desligado; entra com a transcrição do item 6.
- A busca ⌘K do cabeçalho continua desligada.
- O `● NOVO` de um planeta recém-lançado vale só na sessão do app; ao reabrir, some. Decidir se o Helper guarda "ainda sem decisão".

## Herdado da fase 5
- Da fase 3, passando pelas fases 4 e 5:
  - o prompt guarda só o número da versão, sem histórico; não há como voltar a uma versão anterior;
  - corrigir pelo log uma decisão do Kepler ou do Galileo continua desligado: a correção da fase 2 só sabe mensagem → tarefa;
  - duplicata com confiança baixa ainda espera a sua decisão: não apagar, ou abrir um pedido em "Aguardando você".
- Um evento que não passa na condição de uma trajetória ainda custa uma decisão do destino (a condição é texto no prompt dele). Com o orçamento do item 4, decidir se as frases prontas ("Só tarefas com prazo", "Só tarefas que exigem código") são conferidas em código antes de chamar o modelo.
- No Fluxo, ligar dois agentes só se faz arrastando a porta de saída. A navegação por teclado do item 5 precisa de um caminho para ligar sem o mouse, e o VoiceOver hoje só seleciona a trajetória.
- A busca do lado do texto dos planetas no Órbitas (`OrbitLayout.planetLabels`) roda a cada redesenho: 0,8 ms com 12 planetas e 4 ms no pior caso (24) em release, e com órbita cheia até quatro buscas (uma a mais por órbita com a linha curta). Se pesar com o painel ⌥Espaço aberto ao lado, guardar o resultado por posição e tamanho.

## Convivência com o Orbita antigo
Até a fase 7 o app `../orbita` continua instalado e rodando ao lado deste, com o próprio item na barra de menus. Ver "Até lá: os dois apps convivem" em `fase-7.md`.

## Critérios de aceite
- ⌥Espaço abre o painel de qualquer app; Esc fecha.
- Aprovar pela notificação tem o mesmo efeito que no app.
- Agente que estoura o orçamento entra em eclipse e aparece no log com o motivo.
- Todas as telas navegáveis só pelo teclado; VoiceOver lê planetas e estados.

## Prompt sugerido
> Leia `docs/phases/fase-6.md` e planeje em `docs/phases/fase-6-plano.md`. Depois use o subagente spec-reviewer para revisar o app inteiro contra as fases 1 a 6.
