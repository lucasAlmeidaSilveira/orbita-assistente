# Fase 9 — plano de implementação

## Situação (04/12/2026)

| Etapa | Estado |
| --- | --- |
| 1. Domínio e contrato | Feita |
| 2. Runtime | Feita |
| 3. Inspetor: modelo e esforço | Feita |
| 4. Planetas | Feita |
| 5. Editor do planeta | Feita |
| 6. Fechar | Feita |

As quatro decisões da fase estão em `fase-9.md` (respondidas em 04/12/2026).

## O que o código de hoje faz e o que isso muda no plano

- **Criar.** Só o Lume cria (`launch`, que exige o teste no histórico). Continua assim.
- **Editar.** O inspetor muda a autonomia e liga ou pausa. Modelos muda o modelo, o esforço e o orçamento. A configuração (`AgentConfigScreen`) abre só para quem escuta o WhatsApp e edita conversas, projetos, regras, sensibilidade e privacidade. Kepler e Galileo não têm editor ("A edição deste tipo de agente chega numa próxima fase"). Nome, função, resumo, órbita, gatilho, fontes, saídas e permissões não se editam em lugar nenhum.
- **Apagar.** Só o Desfazer de 30 s depois do lançamento manda `deleteAgent`. O Helper já apaga direito: para o runner, expira os pedidos, tira as ligações e a fila agrupada, e deixa as decisões no log.
- **Função dos predefinidos.** Vem de `Prompts/<id>.md` (Proxima, Kepler, Galileo) só com `isNative`. A Hypatia é da carga inicial, mas não tem arquivo e usa o genérico. O que o runtime trata de um jeito especial (quem organiza tarefas, quem escreve prompt) sai da forma do manifesto (gatilho e saídas), não do id. Então mudar a função é mudar o manifesto e as instruções, sem código por agente.
- **Ligações.** `upsertManifest` não mexe nelas. Mudar gatilho, saídas ou fontes sem ajustá-las deixaria ligações que as regras recusariam e fontes sem ligação, porque o barramento entrega só por trajetória.

## Decisões onde a spec é omissa (sigo assim se você não disser o contrário)

1. **O id não muda.** Renomear muda só `planet` e limpa `planetSource`, que confirmava o nome antigo. O log, as tarefas, as ligações e o consumo continuam pelo id.
2. **Instruções iguais ao original valem como original.** Quando o texto volta a ser exatamente o original, o editor grava `nil`. Assim o planeta segue o arquivo nativo e o nome atual. Em branco é recusado: "Escreva as instruções ou restaure o original." O limite é de 4.000 caracteres; os nativos de hoje têm de 900 a 1.900.
3. **Onde as instruções entram.** No lugar do prompt do agente, logo depois da base (`AGENTS.md` seção 1). São texto do usuário, como as regras: ficam no SYSTEM, no trecho que vai para o cache de prompt. Sem chaves de substituição: o que se escreve é o que vai.
4. **Saídas e permissões andam juntas.** Ligar uma saída liga a permissão que ela exige; desligar a saída tira essa permissão. Ligar a fonte WhatsApp liga `readMessages`, que fica presa enquanto a fonte estiver ligada. Ligar a fonte Claude Code põe o gatilho em "Nova métrica", o único que ela aceita. O validador continua sendo a última palavra no Helper.
5. **Ligações acompanham o manifesto** (`TrajectoryRules.reconcile`, em `OrbitaCore`, função pura). Só quando mudam as fontes, o gatilho, as saídas ou `readMessages`. Sem essa mudança, nada é ajustado, para uma ligação antiga gravada antes das regras não sumir por uma troca de modelo.
   - Fonte tirada leva a ligação que sai dela para o agente.
   - Ligação que entra no agente ou sai dele fica só com os tipos que a origem produz e o destino recebe com o manifesto novo; sem tipo, sai.
   - Fonte nova ganha a ligação pela regra do lançamento (`newTrajectory`), a do Claude Code com "Só quando passar de 90%", se ainda não houver uma.
   - A lista resultante passa pela mesma conferência do Fluxo antes de gravar. Recusada, nada é gravado.
   - O editor calcula o mesmo com o mesmo código e mostra antes de salvar: "Entra a ligação WhatsApp → Kepler · mensagem", "Sai a ligação Kepler → Galileo · tarefa".
6. **Gatilho no editor.** "Quando age": Evento (Nova mensagem, Nova tarefa, Novo alerta, Nova métrica, Novo resumo, Novo prompt), Agenda (cron de 5 campos, com a leitura "Sexta 18:00"), Intervalo (segundos, mínimo 10) ou Manual ("Nada dispara este planeta sozinho").
7. **Saídas oferecidas.** Tarefa, Alerta, Resumo e Prompt de código: as que têm permissão própria. Uma saída que o editor não oferece e já está no manifesto fica como está.
8. **Abas do editor.** Planeta · [Conexão · Quem escutar · Projetos] · Função · [Privacidade] · Log de decisões. As do WhatsApp só aparecem com a fonte ligada. A ordem do Proxima de hoje se mantém: Planeta entra antes, e "O que vira tarefa" vira "Função", com o cartão Instruções antes do cartão de regras. O cartão de regras se chama "O que vira tarefa" em quem cria tarefa de mensagem e "Regras" nos outros. A linha de abas rola de lado quando não cabe.
9. **Lado direito do editor.** Com a fonte WhatsApp no rascunho, a prévia ao vivo de hoje. Sem ela, "O que muda ao salvar": uma linha por campo mudado, as ligações que entram e saem e os problemas do validador. Nos dois, o rodapé de Salvar e Descartar diz as ligações que mudam e os problemas.
10. **Modelo no editor também.** O editor tem o cartão Modelo (modelo e esforço, no rascunho, valendo ao salvar), para ser completo. No inspetor, o menu vale na hora.
11. **Apagar.** No fim do editor ("Apagar Kepler…" com o botão de perigo) e em cada linha de Planetas. A confirmação é o alerta do sistema, com Cancelar no Esc: "Apagar Kepler?" e "As decisões continuam no log; as ligações saem e os pedidos em Aguardando você expiram. Não dá para desfazer." Num predefinido, mais: "Kepler é um planeta predefinido: apagado, não volta." O nome vai sem artigo, como em "Pausar Kepler" no ⌘K, porque o app não sabe o gênero de um nome novo. Depois de apagar pelo editor, a tela volta para onde estava (Planetas ou Sistema).
12. **Instruções na demonstração.** O app não tem os arquivos de prompt (eles são do runtime). A demonstração devolve textos curtos fixos para os nativos e monta o genérico como o runtime.
13. **Notas do código.** No cartão Instruções, uma linha quando a forma do manifesto liga uma regra do runtime: quem organiza tarefas ("recebe as tarefas abertas com id e projeto; mover e mesclar passam por você") e quem escreve prompt ("as cinco seções # são conferidas em código; prompt fora delas vira falha").

## Mudanças de contrato (`CONTRACTS.md`, no mesmo commit do código)

- Seção 2: `instructions: String?` no `AgentManifest`, as regras de validação dele e o parágrafo "Prompt nativo" (instruções vencem o nativo e o genérico; o nativo leva o nome atual).
- Seção 3: o ajuste das ligações no `upsertManifest`.
- Seção 7: `originalInstructions(AgentManifest)` e `RuntimeResponse.instructions(String)`; `upsertManifest` e `deleteAgent` com o que fazem agora.
- `AGENTS.md` seção 1: `[prompt do agente] ← instruções do manifesto, ou o arquivo do nativo, ou o genérico`; os nativos com `{planet}`.

## Etapas

### 1. Domínio e contrato
- `AgentManifest.instructions`, decodificado com `decodeIfPresent` e fora do JSON quando `nil`.
- Validador: em branco e acima de 4.000 caracteres.
- `TrajectoryRules.reconcile`.
- `RuntimeRequest.originalInstructions` e `RuntimeResponse.instructions`.
- `CONTRACTS.md` e `AGENTS.md`.
- Testes: JSON com e sem o campo, validação, os casos do ajuste das ligações e a ida e volta pelo XPC.

### 2. Runtime
- `PromptAssembler`: instruções no lugar do prompt do agente; `originalInstructions(for:)`; `{planet}` nos nativos.
- `RuntimeService`: o pedido novo; `upsertManifest` com o ajuste conferido antes de gravar.
- Demonstração com as mesmas respostas, e `deleteAgent` recusando o planeta que não existe, como o Helper.
- Testes: decisão com instruções, restaurar, nome novo no nativo, o pedido, as ligações no `upsertManifest`, apagar um nativo e recriar pelo Lume com o genérico, e a paridade da demonstração.

### 3. Inspetor: modelo e esforço
- O menu do modelo e do esforço sai de Modelos para um componente comum, usado em Modelos, no inspetor e no editor.
- No inspetor, o cartão "Modelo" vira o menu e manda `setModel` e `setEffort` do `SystemModel`. O aviso do acesso que não está pronto vem do estado dos provedores, que o `SystemModel` passa a atualizar também pelo aviso `providers`.
- Testes: trocar o modelo e o esforço pelo inspetor grava o manifesto; o aviso acompanha o provedor.

### 4. Planetas
- `Route.planetas`, `PlanetsScreen` (sem modelo próprio: lê o `SystemModel`, como Aguardando você) e `SystemModel.deleteAgent`.
- Roteamento: o editor abre por cima da tela em que se está (Planetas ou Sistema) e volta para ela.
- ⌘K: "Planetas" entre as telas, e "Configurar <planeta>" vira "Editar <planeta>". O Editar da lista, o do inspetor e o do ⌘K seguem o mesmo critério (`opensEditor`): nesta etapa, quem escuta o WhatsApp; na 5, todos.
- Prévias e `--screen=planetas`.
- Testes: grupos por órbita, apagar, comandos.

### 5. Editor do planeta
- `AgentConfigModel` edita o manifesto inteiro: identidade, instruções (com o original pedido ao Helper e "Restaurar original"), gatilho, fontes, saídas, permissões, autonomia, modelo e esforço. Carrega o WhatsApp só com a fonte ligada. Calcula as alterações, os problemas do validador e as ligações que mudam. Ao receber mudança de fora, junta campo a campo: o que o rascunho não mexeu vem do Helper.
- `AgentConfigScreen`: as seções novas, as abas da decisão 8, o lado direito da decisão 9 e o cartão Apagar.
- "Editar manifesto" e "+ Adicionar" do inspetor, o Editar de Planetas e o "Editar <planeta>" do ⌘K abrem o editor para todos (`opensEditor` sai).
- Prévias para um predefinido sem WhatsApp, um com WhatsApp, instruções editadas, problemas do validador e ligações que saem.
- Testes do modelo da tela.
- Feita assim: o modelo e a tela seguem as decisões 4 a 13. Ficaram de fora do editor a fonte "Sistema" (o validador só aceita WhatsApp e Claude Code) e o "Ler métricas do sistema" (nada no runtime usa). `--scroll=` aceita `funcao` (e `regras`, o nome de antes) e `fim`. Os predicados de forma do runtime foram para o `OrbitaCore` (`AgentManifest.organizesTasks` e `writesCodePrompts`), e o editor usa os mesmos para as notas do cartão Instruções.

### 6. Fechar
- `ARCHITECTURE.md` (navegação, telas, roadmap), `DESIGN.md` (Planetas, editor, inspetor) e `README.md`.
- Capturas de Planetas, do editor do Kepler e do Proxima e do inspetor com o menu aberto, comparadas com o padrão das telas de hoje.
- Revisão do `spec-reviewer`.
- Suíte inteira.
- Feita assim: o roadmap da arquitetura ganhou o item 9, e o README e o `CLAUDE.md` dizem que a fase fechou. As capturas de Planetas, do editor do Kepler, do Galileo e do Proxima e do inspetor seguem o padrão do desenho do Proxima e de Modelos; as diferenças são as das decisões 8 a 11. O menu de modelo aberto não sai na captura, porque o `--snapshot` desenha só a janela e o menu do sistema fica fora dela, como o alerta de apagar; os itens dele estão nos testes da etapa 3. A revisão do `spec-reviewer` ficou de fora, a pedido do usuário.

## Roteiro do teste manual

Fica para o fim de todas as fases, como as outras.

1. Planetas: conferir os quatro planetas por órbita; abrir o Kepler.
2. Renomear o Kepler para "Vesta", mudar a função e salvar. Conferir o nome no grafo, no log e nas tarefas antigas.
3. Em Função, reescrever as instruções e salvar. Mandar uma mensagem que vire tarefa e ver no log a decisão do Vesta. Restaurar o original e salvar.
4. Tirar a saída "Tarefa": o editor avisa que sai a ligação para o Galileo. Salvar e conferir no Fluxo. Pôr de volta e religar no Fluxo.
5. No inspetor do Sistema, trocar o modelo do Proxima para o Sonnet e o esforço para médio. Conferir em Modelos.
6. Apagar a Hypatia pela lista e conferir que as decisões dela continuam no log.

## Riscos

- **Instruções ruins.** Reescrever o Galileo sem as cinco seções faz toda decisão dele falhar. O cartão avisa, o log mostra o motivo, e "Restaurar original" desfaz.
- **Apagar é definitivo.** A confirmação diz isso, e num predefinido diz que ele não volta.
- **Tela maior.** O editor ganha seções. As do WhatsApp só aparecem para quem escuta o WhatsApp, e a linha de abas rola de lado quando não cabe.
