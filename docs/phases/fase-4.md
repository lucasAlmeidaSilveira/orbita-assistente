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
