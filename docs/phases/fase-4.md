# Fase 4 — Lume

## Objetivo
Criar um agente só conversando com o Lume, testar no histórico e lançar.

## Ler antes
`docs/CONTRACTS.md` seção 2 (JSON Schema) e 7 (`lumeSend`, `testOnHistory`, `launch`, `LumeMessage`), `docs/AGENTS.md` (Lume, nomes de planetas), `docs/DESIGN.md` (LumeMessage, ManifestFieldRow, estados de lançamento), `docs/design/source/Lancar1.dc.html`, `Lancar2.dc.html`, `Lancar3.dc.html`.

## Escopo
1. Lume com ferramentas `createManifest`, `updateManifest`, `connect`, `testOnHistory`, `launch` e `searchPlanetNames` (`CONTRACTS.md` seção 8), com manifestos validados pelo `ManifestValidator`.
2. Tela Lançar em 3 etapas exatamente como os `.dc.html`: conversa + manifesto ao vivo (definido / deduzido / sua resposta / deduzindo), protoplaneta; ajuste com teste em 7 dias, interface gerada e permissões; entrada em órbita com Desfazer.
3. "Ver manifesto em JSON" editável com validação.
4. Draugr criado pelo próprio fluxo como teste de aceite.

## Herdado da fase 1
- O prompt nativo é escolhido pelo `id` do agente (`Prompts/<id>.md`). Um agente criado pelo Lume com o id de um nativo que não existe mais (ex.: "janssen") receberia o prompt do nativo em vez do genérico. Decidir aqui: reservar esses ids no `ManifestValidator` ou marcar no manifesto quem é nativo.
- `rulesApplied` aceita qualquer UUID, mesmo que não seja de uma regra do manifesto. Decidir se isso invalida a saída.

## Herdado da fase 3
- O comportamento dos agentes de tarefa vem do formato do manifesto, não do id: quem tem gatilho `event(task)` e saída `task` "organiza" (recebe as tarefas abertas com id, decide o projeto final, apaga duplicata e usa `replaces`); quem tem saída `codePrompt` só é disparado por tarefa com `needsCode` e recebe o repositório se tiver `readRepository`. Um agente lançado pelo Lume com esse formato herda tudo isso; o Lançar precisa explicar isso na revisão do manifesto.
- O prompt nativo agora também vale para o id `galileo` (`Prompts/galileo.md`): entra na mesma decisão de reservar ids de nativos (Herdado da fase 1).
- A carga inicial tem revisão (`seedRevision` = 2 no banco). Agente nativo novo ou mudança de permissão de um nativo instalado precisa de uma revisão a mais em `RuntimeService.reviseSeed`.
- Corrigir pelo log uma decisão do Kepler ou do Galileo fica desligado: o fluxo de correção da fase 2 só sabe mensagem → tarefa.
- O prompt guarda só o número da versão, sem histórico; não há como voltar a uma versão anterior.
- O cliente de demonstração não tem o Galileo entre os agentes: a barra de cima mostra "3 EM ÓRBITA" em `--demo`, e o design de Tarefas mostra 4.
- Mesclar tarefas (aprovado em "Aguardando você") descarta o prompt das tarefas que saem, mesmo em implementação; o pedido não avisa disso.
- `exec claude "$prompt"` não usa `--`: um prompt editado à mão que comece com "-" seria lido como opção do `claude`. O prompt gerado sempre começa com `# Contexto`.
- Falta teste para a mensagem de origem de um contato posto em "Nunca ler" enquanto a tarefa esperava na fila (o código já a deixa fora do prompt do Kepler e do Galileo) e para o `Shimmer` parar com Reduce Motion.
- No editor do prompt, o marcador ⟨…⟩ pode quebrar no meio, no fim da linha; no design ele é uma pílula inteira. "Projeto Loja" no texto não fica violeta como no design.

## Critérios de aceite
- Pedido em linguagem natural gera manifesto válido com no máximo 3 perguntas.
- Campos deduzidos aparecem marcados e podem ser corrigidos.
- Nome do planeta é de um planeta real, com sentido e fonte; sem repetir nomes em uso.
- Pedindo "outro nome, mais ligado a música", o Lume pesquisa e oferece até 3 opções com fonte.
- Sem rede, o Lume usa a lista de partida e avisa.
- Lançar só depois de confirmação e de `testOnHistory`; Desfazer remove o agente.
- Criar o Draugr do zero pela conversa funciona.

## Prompt sugerido
> Leia `docs/phases/fase-4.md` e os arquivos citados, olhe as imagens das três telas de lançamento e planeje em `docs/phases/fase-4-plano.md`.
