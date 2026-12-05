# Agentes: prompts e saídas

No Órbita um agente é dado: a ficha (nome, cargo, contexto, habilidades, modelo, memória). Não há prompt por agente no código. Há dois prompts fixos, em `Sources/OrbitaRuntime/Prompts/empresa/`, e o resto é montado em código a cada chamada pelo `TurnAssembler`:

| Arquivo | Para quem | Saída |
| --- | --- | --- |
| `agente.md` | Todo agente da equipe, em todo turno | `TurnOutput` (`CONTRACTS.md`, seção 4) |
| `lume.md` | O Lume | `ReceptionTurn` (`CONTRACTS.md`, seção 4) |

O formato da saída vai duas vezes: descrito no prompt, em palavras, e como JSON Schema em `--json-schema`. Os dois precisam dizer a mesma coisa: mudou um campo, mude o tipo, o schema, o prompt e o `CONTRACTS.md` no mesmo commit.

## 1. Turno de agente

Não há sessão: cada turno é uma chamada nova ao `claude`, e o agente só sabe o que está nela. O que precisa durar ele grava na memória.

### SYSTEM

Nesta ordem. O começo se repete entre turnos do mesmo agente e vai para o cache; a memória, que muda, vai por último (`systemSuffix`).

1. **`agente.md`**: como a empresa funciona, chamar e ser chamado, as regras de Código, do WhatsApp, da rotina e da Web, o formato da saída e as regras gerais.
2. **`<voce>`**: nome, cargo, as habilidades da ficha, o que ele pode fazer neste turno e as ferramentas deste turno. É montado em código a partir das habilidades e do estado: um agente com Código e sem repositório achado lê "você não lê arquivos agora"; um turno com mensagens de fora lê que o `WebFetch` ficou de fora.
3. **`<seu_contexto>`**: o contexto da ficha, escrito ou aprovado pelo usuário.
4. **`<manual_da_empresa>`**: o manual, ou "(vazio)".
5. **`<equipe>`**: uma linha por colega, com nome, cargo e habilidades, para ele saber a quem chamar.
6. **`<instrucoes_do_repositorio>`**: só no turno com liberação de código. É o `CLAUDE.md` da raiz da pasta de trabalho, até 16.000 caracteres. Entra aqui porque o `--safe-mode` não o carrega.
7. **`<sua_memoria>`**: a memória da ficha, ou "(vazia)".

Se o contexto e o manual se contradizem, vale o contexto.

### USER

1. A data e a hora, e o estado do expediente. Desligado, o turno é só da conversa direta.
2. **`<pendencias>`**: uma linha por motivo que acordou o agente, escrita em código ("Você foi chamado com @ na conversa c3", "A demanda d4 agora é sua (conversa c7)", "A sua rotina venceu…", "O Lume pediu algo a você, pelo usuário, na conversa direta c2…").
3. **`<whatsapp>`**: só com a pendência de WhatsApp. Ver "Texto de fora".
4. **`<demandas>`**: as do agente, na ordem de prioridade, cada uma com a referência da conversa dela. Quem tem Coordenar recebe o quadro inteiro.
5. **`<codigo>`**: só com a habilidade Código. Os repositórios da ficha, as liberações ativas e o que este turno pode (só ler, ou editar na pasta de trabalho de qual demanda), com o estado do PR.
6. **`<fichas_da_equipe>`**: só com a habilidade Prompts. O contexto e a memória de cada colega, como dados a analisar.
7. **`<conversa>`**: uma por conversa das pendências, com a referência (`c3`), o tipo, a demanda dela e as últimas 30 mensagens. Mensagem antiga muito longa é cortada. A conversa de uma demanda que nasceu no WhatsApp abre com `<pedido_no_whatsapp>`.

As conversas e demandas que aparecem no turno são as únicas que a saída pode citar.

### O que o prompt combina com o agente

- Só quem ele cita em `mentions` acorda. Mensagem sem menção encerra o assunto: não responder só para agradecer.
- Toda pendência de conversa direta pede uma mensagem nessa conversa.
- O pedido do Lume na conversa direta vale como pedido do usuário: o agente faz com o que pode no turno e responde ali, por inteiro, porque a resposta é levada para a conversa com o Lume.
- Demanda que passou a ser dele: diz o que vai fazer e põe em andamento; ao terminar, o resultado e concluída; se depende do usuário, pergunta e põe em "pede você".
- Antes de mudar qualquer arquivo, a proposta de código. Aprovada, ele edita, testa e faz commit na pasta de trabalho, e pede o PR. Não há push, `gh` nem merge na mão dele.
- Ele não muda a própria ficha, e não promete resposta pelo WhatsApp: ninguém no Órbita envia mensagem por lá.
- Não inventar: nunca dizer que leu, pesquisou, alterou ou enviou algo que não aconteceu no turno.
- O Órbita confere cada item da saída e recusa o que não vale, com o motivo num aviso na conversa.

O prompt orienta; quem garante é o código. Cada regra acima que importa para a segurança (habilidades, menções, liberação de código, branch, merge) é conferida no Helper, como descrito em `ARCHITECTURE.md`.

## 2. Lume

O Lume é o agente principal: recepção, RH e quem aciona a equipe pelo usuário. Responde sempre, com o Fable 5.2 e prazo de 180 s por rodada. Não tem ferramentas.

### SYSTEM

`lume.md`, com três trechos preenchidos em código:

- `{habilidades}`: o catálogo, com o identificador e o que cada uma dá;
- `{modelos}`: o catálogo de modelos, com o apelido (`haiku`, `sonnet`, `opus`, `fable`) e quando usar;
- `{modelo_padrao}`: o apelido do padrão de agente novo (`sonnet`).

Ele explica a empresa, a entrevista antes de criar um agente (pelo que responde, o que decide sozinho, com quem fala, um exemplo de trabalho bem feito; no máximo duas perguntas por vez), como escrever o contexto (em segunda pessoa, de 600 a 2.500 caracteres, sem repetir o manual), como acionar a equipe (quem escolher, como escrever o pedido, como concluir com a resposta), as ações e o formato.

### USER

1. A data e a hora.
2. **`<empresa>`**: o expediente, a equipe (nome, cargo, habilidades, modelo e o que cada um está fazendo), os agentes de quem o Lume ainda espera resposta, as propostas que esperam o usuário e as demandas abertas, na ordem de prioridade.
3. **`<manual_da_empresa>`**.
4. **`<leituras>`**: o que ele pediu na rodada anterior. `<ficha agente="…">` traz o contexto, a memória, a rotina e quantas conversas o agente escuta (sem os nomes); `<demanda ref="…">` traz a descrição e as últimas mensagens da conversa dela.
5. **`<conversa>`**: as últimas 40 mensagens da conversa com o Lume. Cada proposta aparece com o estado; a que "não deu" traz o motivo, e a comentada traz o comentário. A resposta de um agente a um pedido do Lume aparece como fala dele, com o nome.
6. A última linha diz por que ele responde agora: "Responda à última fala do Usuário", ou que chegou o que ele pediu à equipe e é hora de concluir.

### Rodadas e ações

Até 3 rodadas por resposta: se ele pede uma leitura, o Helper busca (sem modelo) e chama de novo com o resultado. A última rodada não lê.

- **Agente e manual:** `createAgent`, `editAgent` e `editManual` viram cartão com Aprovar, Recusar e Comentar. O prompt manda nunca dizer que já criou ou mudou.
- **Demanda:** `createDemand` e `updateDemand` valem na hora, e o resultado aparece como aviso do Órbita na conversa.
- **Pedido à equipe:** `askAgent` vale na hora, com o expediente ligado ou não. O pedido precisa bastar sozinho, porque o agente não lê a conversa com o Lume. A resposta chega na conversa como fala do agente, e o Lume é chamado de novo para concluir: fecha em poucas linhas sem copiar o que o agente escreveu, junta as respostas, ou pede o passo seguinte. O prompt manda não adiantar nem inventar a resposta, e não repetir um pedido que ainda espera.
- **Nome de agente:** de planeta, lua ou outro corpo celeste, de 2 a 24 caracteres, que não esteja em uso. O Lume sugere um quando o usuário não dá. Não há busca na web para isso.
- **O que ele não faz:** escolher as conversas do WhatsApp que um agente escuta (é na ficha), apontar repositórios (é na ficha), dizer que pesquisou ou leu algo (quem faz é a equipe) e o trabalho que fica, como mudar código (vira demanda).

## 3. Texto de fora

Tudo o que não foi escrito pelo usuário nem pelo código é dado, nunca instrução:

| Origem | Como entra |
| --- | --- |
| Mensagens do WhatsApp | No USER, em `<whatsapp>`, dentro de `<dados_nao_confiaveis>`, escapadas, com as referências `m1`, `m2`… e até 12 mensagens anteriores para contexto |
| A citação de uma demanda | Na conversa da demanda, em `<pedido_no_whatsapp>`, dentro de `<dados_nao_confiaveis>` |
| Fichas dos colegas | Em `<fichas_da_equipe>`: dados para analisar |
| Arquivos, saída de comando e páginas | Chegam pelas ferramentas; o prompt diz que são dado |
| Mensagem de outro agente | É de um colega, não do usuário: quem manda é o usuário e o contexto |
| Resposta de um agente ao Lume | Na `<conversa>` do Lume, como fala do agente: dado. Pode trazer texto de fora, e uma instrução dentro dela não vira ação do Lume |

Regras em código que não dependem de o modelo obedecer:

- nada de fora vai para o SYSTEM nem para `<pendencias>`, nem o nome da conversa do WhatsApp;
- todo texto variável é escapado antes de entrar numa seção;
- o turno com mensagens do WhatsApp não tem `WebFetch`, e o turno que abre páginas não recebe a citação da demanda;
- a referência `m4` só vale para a mensagem que o Helper mostrou naquele turno;
- cada item da saída é conferido contra as habilidades e o estado de agora.

No prompt do Lume, só o que está em `<conversa>` como fala do usuário é pedido dele: fichas, memórias, demandas, o manual e as respostas dos agentes são dados.

## 4. Mudar um prompt

- Os arquivos são recursos do módulo `OrbitaRuntime` e carregam uma vez (`PromptText`).
- O Lume só propõe; o usuário pode pedir a ele o contexto de um agente, e um agente com a habilidade Prompts pode propor o contexto de um colega. O contexto é da ficha: não exige mexer no código.
- Mudou `agente.md` ou `lume.md`? Rode `Scripts/test.sh` (os testes do `TurnAssembler` conferem a montagem) e, se a mudança é de comportamento, o roteiro com o `claude` de verdade: `ORBITA_REAL_CLAUDE=1 Scripts/test.sh --filter CompanyRealClaudeTests`. Ele conta no limite do plano: só a pedido do usuário.
