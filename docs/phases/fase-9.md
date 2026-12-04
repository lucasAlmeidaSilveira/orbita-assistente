# Fase 9 — Planetas: editar e apagar

## Objetivo
Todo planeta, inclusive os predefinidos (Proxima, Kepler, Galileo, Hypatia), pode ser editado por inteiro e apagado, num lugar só. Dá para mudar totalmente o que um planeta faz: nome, sentido, função, resumo, órbita, instruções, regras, gatilho, fontes, saídas, permissões, autonomia e modelo. O modelo e o esforço de cada um também trocam no inspetor do Sistema, sem abrir outra tela. Criar continua pelo Lume.

## Decisões (04/12/2026)

| Decisão | Resposta |
| --- | --- |
| 1. Função dos predefinidos | Instruções editáveis: campo novo `instructions` no manifesto. Sem ele vale o original, que é o prompt nativo do predefinido ou o genérico. O editor mostra o original como ponto de partida, e "Restaurar original" volta a ele. A base comum (dados não confiáveis, formato da resposta) continua fixa |
| 2. Criar | Só pelo Lume. "Lançar agente" da tela Planetas abre o Lançar |
| 3. Onde | Item "Planetas" na navegação, entre Sistema e Tarefas, com a lista, Lançar, Editar e Apagar. O "Editar manifesto" do inspetor abre o mesmo editor, agora para todos os planetas |
| 4. Apagar | Definitivo, com confirmação. Um predefinido apagado não volta. Um planeta novo com o mesmo nome nasce pelo Lume, com o prompt genérico |

## Ler antes
`CLAUDE.md`, `docs/CONTRACTS.md` seções 2 (manifesto, validação, prompt nativo), 3 (regras de ligação) e 7 (`upsertManifest`, `deleteAgent`), `docs/AGENTS.md` seção 1 (montagem do prompt), `docs/DESIGN.md` (Configuração do Proxima, Modelos), `Sources/Orbita/Screens/AgentConfigScreen.swift`, `Sources/Orbita/System/InspectorView.swift` e `Sources/OrbitaRuntime/PromptAssembler.swift`.

## Escopo
1. **Instruções no manifesto.** `AgentManifest.instructions: String?`, fora do JSON quando `nil`. Com texto, ele entra no SYSTEM no lugar do prompt do agente, logo depois da base. Sem texto vale o original de hoje: o nativo só com `isNative`, senão o genérico. O validador recusa instruções em branco e com mais de 4.000 caracteres. O Lume não escreve instruções: o rascunho dele não tem o campo.
2. **Nome nos prompts nativos.** "Você é o Kepler." passa a "Você é o {planet}." nos arquivos, e o runtime põe o nome atual. Para os nomes de hoje o texto enviado não muda.
3. **Contrato.**
   - `originalInstructions(AgentManifest)` devolve `.instructions(String)`: o texto que vale sem instruções próprias, montado para aquele rascunho. Só lê e não chama o modelo.
   - `upsertManifest` ajusta as ligações do agente quando mudam as fontes, o gatilho, as saídas ou `readMessages`. A fonte nova ganha a ligação dela pela regra do lançamento. A fonte tirada leva a ligação junto. A ligação que o manifesto novo não aceita perde o tipo que não vale e, sem tipo, sai. Tudo na mesma mudança, e é recusado sem gravar nada se ferir as regras de ligação.
   - `deleteAgent` continua o de hoje, para qualquer planeta.
4. **Planetas.** Item novo na navegação, entre Sistema e Tarefas. É uma coluna de 760 pt com os planetas por órbita. Cada linha tem a esfera, o nome, o estado em texto, a função, o gatilho e o modelo, e os botões Editar e Apagar…. "Lançar agente" abre o Lançar.
5. **Editor do planeta.** A configuração do Proxima vale para todo planeta. Ganha as seções Planeta (identidade, entradas, saídas e modelo) e Função (instruções e regras). As do WhatsApp (Conexão, Quem escutar, Projetos e Privacidade) aparecem só com a fonte WhatsApp ligada. No fim fica "Apagar <planeta>…". Nada vale antes de Salvar. O lado direito mostra a prévia ao vivo para quem escuta o WhatsApp; para os outros, o que muda ao salvar.
6. **Inspetor.** O cartão "Modelo" vira um menu com os modelos (nome, quando usar e preço) e o esforço (padrão do agente, baixo, médio, alto), como na tela Modelos. Vale na hora, como a autonomia. "+ Adicionar" em "Escutando" abre o editor.
7. **⌘K.** "Planetas" entre as telas e "Editar <planeta>" para todo planeta.
8. **Testes.** Os do domínio, do runtime e dos modelos de tela, sem rede.

## Fora de escopo
- Criar planeta sem o Lume.
- Restaurar um predefinido apagado.
- Editar ligações no editor: elas seguem no Fluxo, e o editor só mostra quais são e quais saem ao salvar.
- Testar no histórico pelo editor. A prévia ao vivo continua para quem escuta o WhatsApp.
- Editar a base comum dos prompts e o prompt do Lume.
- Orçamento no editor: ele segue em Modelos.

## Critérios de aceite
- O Kepler pode virar outro planeta: nome, função, instruções, gatilho e saídas novos. A decisão seguinte usa as instruções novas, e "Restaurar original" volta ao prompt nativo, com o nome atual (testes).
- Renomear não muda o id: o log, as tarefas e as ligações continuam (teste).
- Tirar a saída "tarefa" do Kepler tira a ligação Kepler → Galileo ao salvar. O editor avisa antes ("Sai a ligação Kepler → Galileo · tarefa") (testes).
- Ligar a fonte WhatsApp num planeta cria a ligação WhatsApp → planeta. Tirar a fonte tira a ligação (teste).
- Apagar pede confirmação e tira o planeta, as ligações dele e os pedidos dele em "Aguardando você". As decisões ficam no log. Um "Kepler" novo criado pelo Lume usa o prompt genérico (testes).
- Trocar o modelo ou o esforço no inspetor vale na próxima decisão, sem abrir Modelos (teste).
- Nada no editor chama o modelo sozinho: só o "Atualizar prévia" de quem escuta o WhatsApp (teste).
- Demonstração (`--demo`) com as mesmas respostas do Helper nos pedidos novos (teste de paridade).

## Verificação
- `swift build && Scripts/test.sh`.
- `Scripts/run.sh -- --demo --screen=planetas` e `--screen=config:kepler`, com capturas comparadas ao padrão das telas Modelos e Configuração do Proxima.
- Revisão do `spec-reviewer` contra este arquivo.
