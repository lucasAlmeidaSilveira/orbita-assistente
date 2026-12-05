# Órbita — empresa de agentes de IA

App macOS em que agentes de IA ("planetas") trabalham como uma equipe: cada um tem cargo, contexto e habilidades, eles conversam entre si, dividem demandas e fazem propostas a você. O Lume, a estrela, é o agente principal: é com ele que você cria e muda agentes, e é ele que aciona a equipe quando você pede algo.

- **Você cria a equipe conversando.** Diz ao Lume o que precisa ("um tech lead que priorize as demandas", "alguém que leia o grupo da obra e transforme pedidos em demandas"), ele faz uma entrevista curta e propõe a ficha. Nada vale antes do seu Aprovar.
- **Os agentes são livres para conversar, ler e pesquisar.** Chamam-se com `@`, abrem demandas, comentam e decidem o que fazer primeiro.
- **Código só muda com a sua permissão.** O agente propõe, você aprova, e ele trabalha numa branch só dele, faz commit e abre o PR. O merge é sempre seu, no GitHub.
- **O WhatsApp é só leitura.** Um agente escuta as conversas que você escolher; ninguém envia mensagem por lá.
- **Expediente.** Uma chave geral: desligada, a equipe só guarda o que chega, e só o Lume e as conversas diretas respondem. O que você pede ao Lume e precisa de um agente (uma pesquisa, uma leitura de código) roda do mesmo jeito: ele pede ao agente e traz a resposta.
- **Tudo pelo Claude Code.** As chamadas saem pelo `claude` logado no Mac, no limite do seu plano. Não há chave de API.

## Rodar

Precisa do macOS 14+, das Command Line Tools (não precisa do Xcode) e do Claude Code instalado e logado. O `gh` é necessário só para os agentes abrirem PR; o Node, só para o WhatsApp.

```sh
swift build                     # compila
Scripts/test.sh                 # roda os testes
Scripts/run.sh -- --demo        # monta e abre com a equipe de demonstração, sem Helper
Scripts/build-app.sh            # monta build/Orbita.app
```

## Como mudar com o Claude Code

1. Abra uma sessão na raiz e descreva o ajuste ou a implementação.
2. Se a mudança altera algo descrito em `docs/`, o documento muda no mesmo commit.
3. Para mudanças maiores, peça ao final: "use o subagente spec-reviewer para revisar contra o que pedi".
4. Verifique com `swift build` e `Scripts/test.sh` antes do commit.

## Onde está cada coisa

| Arquivo | Conteúdo |
| --- | --- |
| `CLAUDE.md` | Regras e comandos que o Claude Code carrega em toda sessão |
| `.claude/settings.json` | Hook que exige `swift build` passando antes de encerrar; bloqueio de leitura de segredos |
| `.claude/rules/` | Regras que só carregam ao mexer em interface, WhatsApp ou runtime |
| `.claude/agents/spec-reviewer.md` | Subagente que revisa o código contra o pedido e os contratos |
| `docs/ARCHITECTURE.md` | Arquitetura: as peças, como um turno roda, o trabalho de código, o WhatsApp |
| `docs/CONTRACTS.md` | Tipos, saídas do modelo, XPC, banco e JSON-RPC (fonte da verdade) |
| `docs/DESIGN.md` | Tokens, componentes, estados e telas |
| `docs/AGENTS.md` | Os prompts e o que entra em cada chamada ao modelo |
| `docs/design/` | Os desenhos de referência (imagem e versão standalone) |
| `docs/phases/` | Histórico de como o app antigo, de trajetórias, foi construído. Cita telas e arquivos que não existem mais |
| `Sidecars/whatsapp-bridge/` | O conector do WhatsApp (Node, somente leitura) |
| `LICENSES/orbita-MIT.txt` | Licença MIT do Orbita antigo, de onde vieram a leitura e a matemática dos limites do Claude Code |
