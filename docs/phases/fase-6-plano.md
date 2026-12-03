# Fase 6 — plano de implementação

Plano para `docs/phases/fase-6.md`, mais a passada de economia de tokens que você pediu em 02/12/2026 ("usar a IA somente no que for necessário"). Cada etapa termina com `swift build`, os testes dela passando e um commit pequeno.

## Situação (03/12/2026)

Etapas 1 a 9 feitas: a passada de economia de tokens está completa, o app passou a morar na barra de menus, tem o painel de comando, notifica pedidos e alertas urgentes, o grafo passou a ser usado pelo teclado, os áudios das conversas escutadas viram texto no Mac, o microfone dita nos campos, e a herança das fases 3 e 4 foi paga (selo NOVO, histórico do prompt, correção do Kepler, duplicata em dúvida, "Lume sugere"). A etapa 10 fechou a fase: documentos, revisão do app inteiro contra a spec das fases 1 a 6 (com as correções do que ela achou, abaixo) e o roteiro do teste manual, que está no fim deste arquivo e fica para o fim de todas as fases. **A transcrição e o ditado ainda não rodaram com o reconhecedor de verdade** (ver "O que não foi conferido na etapa 8").

| Etapa | Estado |
| --- | --- |
| 1. Prompt e pedido mais baratos | Feita: 508 testes passam (eram 493) |
| 2. Orçamento | Feita: 544 testes passam |
| 3. Chamadas evitadas em código | Feita: 571 testes passam |
| 4. App residente e barra de menus | Feita: 579 testes passam |
| 5. Painel ⌥Espaço e ⌘K | Feita: 596 testes passam |
| 6. Notificações | Feita: 609 testes passam |
| 7. Acessibilidade | Feita: 648 testes passam |
| 8. Transcrição e microfone | Feita: 682 testes passam, mais 40 do bridge (eram 35). Falta a conferência com o reconhecedor de verdade |
| 9. Herança | Feita: 717 testes passam |
| 10. Fechar | Feita: 741 testes passam, mais 41 do bridge |

O que a etapa 10 entregou:

A revisão (`spec-reviewer`, em três frentes: Helper e bridge, app, documentos e contratos) não achou item de escopo faltando, nem regressão das fases 1 a 5, nem método de envio no bridge, nem módulo dependendo do lado errado. Achou defeitos, que conferi no código antes de mexer. Corrigidos, cada um com teste:

- **tarefa presa em "gerando prompt…"**: com o Galileo sem orçamento, o evento dele não vira decisão e a tarefa ficava esperando até o Helper reiniciar. Agora ela volta ao que era, "Gerar de novo" é recusado com o motivo ("Galileo gastou o orçamento de hoje…") e o app recebe o estado novo na hora em que a conta fecha, sem esperar o evento seguinte;
- **áudio que esperou na fila**: antes de baixar, o Helper confere de novo se a conversa ainda é escutada e se a transcrição continua ligada. O bridge interrompe o download que passa de 50 s, antes de o Helper desistir do pedido, para não sobrar arquivo sem dono;
- **prévia e teste no histórico** passaram a aplicar a condição da trajetória e a escolher a tarefa de código como o runtime: o que a prévia mostra é o que o agente faria;
- **mensagem de origem nos exemplos e na regra proposta** só vai ao modelo para quem tem a permissão de ler mensagens e fora do "Nunca ler". Aviso do sistema ("ficaram sem decisão") só aceita "Estava certo" e não vira exemplo. A regra de quem organiza é sempre condição, e a proposta recusa, antes de gastar uma chamada, o que a correção recusaria;
- **fila da fonte WhatsApp**: o que não coube é contado e vai ao log do sistema (só o número). A retenção é gravada mesmo com a transcrição ligada e parada;
- **widget de métrica** grava `limit: null` quando não há limite, como no contrato;
- **restaurar versão com texto no editor e o histórico cheio** apagava justamente a versão pedida (gravar o rascunho tirava a mais antiga das 10). O rascunho agora vai no mesmo pedido: o Helper lê a versão pedida, guarda o rascunho como versão e só então restaura;
- **regra proposta na correção do log**: era pedida ao modelo de novo a cada pausa de 1 s na digitação do motivo, contra a D4. Agora é pedida quando você escolhe a correção (a opção, ou o projeto certo) e pelo botão "Propor regra com o motivo", que aparece quando o motivo mudou. Trocar o projeto certo tira da tela a regra proposta para o projeto anterior, e o menu "Projeto certo" não lista o lugar em que a tarefa já está;
- **painel de comando**: comando para um agente que ainda terminava outro (pausar, aprovar) fechava o painel sem fazer nada. Agora o painel fica aberto e diz por quê. O rodapé mostrava a falha de ditado de qualquer campo do app; mostra só a do microfone dele;
- **ditado**: a captura de tela sem `--demo` usava o microfone de verdade; não usa mais. O microfone desliga quando a janela fecha (o app continua aberto na barra) e no Enter da barra do Lume com o campo vazio;
- **L no Fluxo** com o cartão selecionado fora da tela ("Mostrar em eclipse" desligado) ligava sem mostrar a lista; não faz mais nada;
- **demonstração** (`--demo`): guarda o texto de cada versão do prompt e recusa restauração e correção com as mesmas mensagens do Helper, e "Não era duplicata" traz a tarefa de volta;
- **valores soltos** no ícone da barra de menus, na posição do painel ⌥Espaço e em três prévias viraram tokens;
- **documentos**: `CONTRACTS.md` descreve o schema plano que o Lume recebe de fato (gatilho e filtro num objeto só, texto vazio no lugar de `null`), `AGENTS.md` lista `permissions` e `outputs` no bloco do manifesto, e o contrato acompanha as correções acima.

O que a revisão apontou e tinha ficado para você decidir. Em 03/12/2026 você mandou seguir as recomendações, e ficou assim:

- **limite do Lume: de 10 para 30 chamadas por minuto.** O teste no histórico de um agente que ainda não existe é pago pela conta do Lume e faz até 20 chamadas; com 10 por minuto ele esperava a janela, cerca de um minuto a mais. O limite de tokens por dia (300.000) não mudou, e quem já tinha mexido no limite em Modelos fica com o que escolheu;
- **período do resumo agendado: pela hora de chegada.** O tique juntava as mensagens pela hora de envio. Conferi no código e a falha era real: mensagem enviada antes de um resumo e entregue depois dele (bridge fora do ar por umas horas, celular sem rede) ficava fora desse resumo e de todos os seguintes. A tabela `messages` ganhou a hora de chegada (migração v9) e o período passou a contar por ela. As mensagens que já estavam guardadas ficam com a hora de envio;
- **modelo padrão: Proxima e Kepler no Haiku** (revisão 6 da carga, em "D2");
- **texto do "Lume sugere": "vocês conversaram esta semana"**, no lugar de "falou com você": a hora que o WhatsApp dá é a da última mensagem da conversa, que pode ser sua;
- **permissão de fala do Helper: sem mudança.** A recomendação é esperar o item 17 do roteiro manual; só se o macOS não mostrar o pedido para o Helper a transcrição muda para o app;
- **teclado** continua com os limites que a etapa 7 já registrou (fonte do Fluxo, arrastar cartão, "Aguardando você" sem a navegação por teclado do macOS).

O que a etapa 9 entregou, e onde ficou diferente do que estava escrito aqui:

- **`● NOVO` depois de reabrir** (decisão 9): o Helper diz no snapshot (`fresh`) quem foi lançado e ainda não decidiu nada. O selo sobrevive a fechar e abrir o app e some na primeira decisão do agente;
  - **limite:** se você apagar um agente que já decidiu e lançar outro com o mesmo nome, o novo só aparece como NOVO na sessão em que foi lançado (as decisões antigas ficam no log com aquele id);
- **histórico do prompt** (decisão 10): ficam as 10 últimas versões de cada tarefa. Em Tarefas, "editável · v3" virou um menu com "Restaurar v2 · ontem 18:40". Restaurar não chama o modelo e cria uma versão nova com o texto antigo: nada se perde, e dá para voltar atrás da volta;
  - **diferença 1:** os prompts que já existiam antes desta etapa entram no histórico sem data ("Restaurar v1 · sem data");
  - **diferença 2:** tarefa concluída não restaura (o prompt dela não muda mais; reabra a tarefa), e o pedido é recusado enquanto um prompt está sendo gerado;
  - **diferença 3:** as lacunas voltam como estavam naquela versão, respondidas ou não;
- **correção do Kepler pelo log** (decisão 11): a decisão em que o Kepler pôs a tarefa num projeto oferece "Projeto errado" (escolhe o projeto certo ou a Caixa geral, e a tarefa muda na hora) e "Estava certo". A decisão em que ele descartou a tarefa como repetida oferece "Não era duplicata" (a tarefa apagada volta, com a mesma origem) e "Estava certo". As duas entram nos exemplos do prompt dele e podem virar regra. Decisão do Galileo só aceita "Estava certo". Quem diz qual correção cabe é o Helper, e ele confere de novo ao aplicar;
  - **diferença 1:** pedido do Kepler para mover ou mesclar tarefas que já existiam também só aceita "Estava certo": isso se decide em "Aguardando você". O mesmo vale para a decisão que o código tomou no lugar dele (condição pronta do Fluxo que não vale) e para falha;
  - **diferença 2:** a regra que nasce dessas correções é sempre uma condição ("Pedidos sobre o site ficam em Site novo"), e não há "reprocessar parecidas": refazer a organização de outras tarefas mexeria no que você já pode ter arrumado à mão;
  - **diferença 3:** a tarefa que volta não passa de novo pelo Kepler (ele a apagaria outra vez) nem vai sozinha ao Galileo. Se era de código, o prompt se pede em "Gerar prompt", na tarefa;
  - **acréscimo:** o título do detalhe fala de tarefa nas decisões do Kepler ("Kepler descartou uma tarefa repetida"; antes dizia "ignorou uma mensagem");
  - para ver sem Helper: `Scripts/run.sh -- --demo=organiza --screen=log` abre o log com duas decisões do Kepler ainda sem correção no topo;
- **duplicata com confiança baixa** (decisão 12): não é mais apagada. A tarefa fica e a decisão ganha o passo "Possível duplicata, mantida por confiança baixa.";
- **"Lume sugere: escutar Fulano"** (decisão 13): no fim de "Quem escutar", na configuração do agente. Sai da lista de conversas (nome e hora da última mensagem), dos projetos e dos filtros do agente: nenhum modelo é chamado e nenhuma mensagem é lida;
  - **diferença 1, "Agora não":** o plano não dizia por quanto tempo. A sugestão daquela pessoa descansa 7 dias para aquele agente. Fica guardado nas preferências do app, com a pessoa só como resumo (SHA-256), para o arquivo não virar uma lista de telefones;
  - **diferença 2:** "Escutar Carlos" liga a conversa no rascunho, como o toggle da lista: vale quando você salva;
  - **diferença 3:** uma sugestão por vez (a de quem falou por último), e grupo não é sugerido;
  - **acréscimo:** desligar a escuta de alguém vale como "Agora não" para essa pessoa. Sem isso, quem você acabou de desligar e está num projeto voltaria na hora como sugestão;
  - **ponto de atenção, "falou com você":** a hora que o WhatsApp dá é a da última mensagem da conversa, sua ou da pessoa. Se a última foi sua, "falou com você esta semana" não era verdade. Em 03/12/2026 o texto passou a "vocês conversaram esta semana";
  - na demonstração o Carlos entrou no projeto Loja para o cartão aparecer: o cartão do projeto mostra três nomes, um a mais que a imagem do design;
- **conserto fora do escopo:** os chips do formulário de correção do log tinham uma sobra vertical em cada ponta da borda (a cápsula contínua de 30 pt). Sumiu com a cápsula circular.

Diferenças do cartão "Lume sugere" para a imagem do design (`proxima.png`): o texto (o do design, "mandou 3 pedidos com prazo esta semana", pediria ler conversa não escutada) e o segundo botão, "Agora não" no lugar de "Ignorar" (é o que este plano decidiu; "Ignorar" neste app é o veredito). O resto confere: fundo, borda tracejada, estrela, "Lume sugere:" em âmbar e o botão "Escutar Carlos".

Decisões 14 e 15, que não tinham etapa:

- **Node embutido (14):** a linha da arquitetura passou a dizer que embutir o Node não tem fase marcada;
- **posição dos textos no Órbitas (15):** medi a CPU do app em 10 s com a tela parada, na versão release, com a demonstração (`--measure=10`, que lê o tempo de CPU do próprio processo): 0,004 a 0,005 s nos sete casos, ou 0,0 %, com e sem o painel de comando aberto e com texto digitado, inclusive com 10 planetas em Projetos (`--demo=cheio`). O painel é outra janela, com outro modelo: digitar nele não redesenha o Órbitas. O resultado de `planetLabels` não precisou ser guardado.

**O que não foi conferido na etapa 9:**

- **os dois menus abertos.** O menu de versões do prompt e o menu "Projeto certo" são menus nativos, que a captura não abre (abrir um prenderia o teclado da sua tela). O conteúdo deles tem teste; a aparência aberta vai no roteiro manual;
- **as correções com o Kepler de verdade.** Os testes usam respostas prontas. A regra proposta a partir de uma correção do Kepler nunca foi pedida a um modelo, e não vi uma decisão dele mudar por causa de um exemplo;
- **a sugestão com as conversas de verdade.** Não conferi com o WhatsApp conectado se a lista traz a hora da última mensagem de todas as conversas.


O que a etapa 8 entregou, e onde ficou diferente do que estava escrito aqui:

- **transcrição**: com "Transcrever áudios" ligado na configuração do Proxima, o áudio de quem é escutado é pedido ao bridge, transcrito no Mac (framework Speech, reconhecimento local obrigatório) e apagado; a mensagem segue com o texto `[áudio] …`. Áudio de conversa não escutada nunca é pedido ao bridge, e com o toggle desligado nada é baixado: as duas coisas têm teste na fonte e no runtime inteiro;
- **bridge**: o método `audio` é o sexto do contrato e continua sendo leitura (um download da rede de mídia, nada pelo socket). O teste de superfície e a tabela da seção 9 mudaram juntos. O bridge guarda, só em memória, como baixar os 200 áudios mais recentes da sessão;
- **toggle**: liga só com o pt-BR local disponível e a permissão de fala dada. Sem isso o Helper responde o motivo, a tela mostra, o toggle volta e nada do pedido é gravado. A linha do toggle diz o motivo antes de você tentar (permissão negada, Mac sem pt-BR local) e avisa "Ligada, mas parada" se a permissão for tirada depois;
- **ditado**: o microfone da barra do Lume, do Lançar e do painel de comando escreve no campo o que você fala, também só com reconhecimento local. Um campo ouve por vez;
- **etapa 0, o que deu para provar sem mexer no seu Helper**: o reconhecimento local em pt-BR existe neste Mac (`supportsOnDeviceRecognition` verdadeiro; em pt-PT não); o macOS abre Ogg Opus, o formato das notas de voz (uma nota montada com o codificador Opus do sistema abriu pelo `AVAudioFile` e virou PCM de 16 kHz, que é o formato que o reconhecedor pede). Um teste guarda isso com um tom de 1 s em Ogg Opus;
- **diferença 1, parâmetro `dir`:** o plano dizia "conversa e id → caminho do arquivo". O Helper manda também a pasta, como já faz com a pasta da sessão, para o bridge não precisar saber onde o Órbita guarda as coisas;
- **diferença 2, a ordem da conversa:** enquanto um áudio é transcrito, as mensagens seguintes da mesma conversa esperam por ele, e as das outras conversas seguem. O plano não dizia nada; sem isso, um "viu o áudio?" seria decidido antes do áudio;
- **acréscimo, tetos:** além dos 10 minutos, o bridge recusa áudio de mais de 16 MB (e corta o download que passar disso, mesmo que a mensagem declare menos), e a transcrição que não termina em 5 minutos é cancelada para a fila andar;
- **acréscimo, filtro conferido de novo:** se a conversa entrar em "Nunca ler" (ou sair da escuta) enquanto o áudio é transcrito, o texto é descartado; se a sessão for encerrada no meio, também;
- **acréscimo, pedido `transcription`:** estava na tabela de contratos do plano sem o formato. Ficou `ready`, `needsPermission`, `denied` ou `unavailable`, com o motivo em uma frase. Só lê: quem pede a permissão é o `setPrivacy` que liga o toggle;
- **acréscimo, o visual do microfone**, que não tem desenho: ouvindo, o ícone fica cheio e em ciano, com "● OUVINDO" ao lado, sem animação. Se não der para começar, um balão diz o motivo e o caminho nos Ajustes do Sistema (no painel de comando o motivo vai no rodapé: um balão fecharia o painel). O microfone desliga sozinho depois de 60 s, para nunca ficar aberto esquecido;
- **dois consertos fora do escopo**, achados no caminho: um aviso de compilação antigo em `StateLabel.text` e um teste do Fluxo que falhava de vez em quando com a máquina ocupada (o intervalo dele era de 60 ms).

**O que não foi conferido na etapa 8:**

- **a permissão de fala do Helper.** É o item da etapa 0 que faltou: provar que o pedido de permissão aparece para um LaunchAgent. Para isso é preciso montar o app, reiniciar o Helper que você usa e fazer o macOS mostrar um pedido na sua tela, e eu não fiz isso sem você. O código está preparado para os dois resultados: se a permissão não vier, o toggle não liga e a tela diz por quê. Se o macOS não mostrar o pedido para o Helper, a alternativa do plano (transcrever no app, só com ele aberto) continua precisando da sua decisão;
- **uma transcrição de verdade.** Nenhum áudio passou pelo reconhecedor do macOS: sem a permissão, ele não roda. Os testes usam um reconhecedor de mentira; o que roda de verdade neles é a leitura do áudio até o formato que o reconhecedor recebe. Fica para o roteiro manual: um áudio curto, um longo com pausas (para ver se o texto vem inteiro) e um de mais de 10 minutos;
- **o microfone de verdade.** O ditado foi conferido na demonstração, com um ouvinte de mentira que "fala" uma frase pronta. O `AVAudioEngine` com o Speech, as duas permissões do app e o comportamento com pausas longas ficam para o roteiro manual;
- **o download de um áudio real do WhatsApp.** O método `audio` foi testado com o download trocado por um de mentira; a chamada ao Baileys que baixa e decifra a mídia não rodou contra a rede.

O que a etapa 7 entregou, e onde ficou diferente do que estava escrito aqui:

- o Órbitas e o Fluxo são paradas de foco que valem com "Navegação por teclado" desligada nos Ajustes do macOS (é o padrão, e é como este Mac está). Setas escolhem, Enter leva ao inspetor, Espaço pausa ou retoma; no Fluxo, L abre "Ligar a…" e ⌫ remove a trajetória selecionada, com o Desfazer de sempre. Com o foco no grafo aparece uma linha com as teclas;
- o VoiceOver lê os estados novos ("…, orçamento esgotado, volta à meia-noite", "…, em órbita, novo"); cada cartão e a fonte do Fluxo têm a ação "Ligar a <destino>"; 24 títulos de seção viraram cabeçalho; cada linha do log e cada tarefa é lida como uma frase, sem os símbolos da tela;
- Reduzir Movimento: a rolagem da conversa do Lançar era a única animação que não o consultava. Um teste novo lê o código-fonte e falha se alguém usar `repeatForever` ou `TimelineView(.animation)`, ou animar pelo SwiftUI num arquivo que não consulta o Reduzir Movimento. Os testes de parar passaram a cobrir os seis tipos de animação em ciclo (faltavam o disco do Lançar e a linha do Fluxo);
- **diferença 1, "↑ ↓ entre órbitas":** ↑ vai para a órbita de fora e ↓ para a de dentro, no planeta mais perto, e para no anel da ponta. ← → dão a volta na mesma órbita;
- **diferença 2, "Enter abre o inspetor":** o inspetor já abre ao selecionar. O Enter leva o foco do teclado ao primeiro controle dele (Autonomia; Entrega quando uma trajetória está selecionada) e o Esc devolve ao grafo;
- **diferença 3, a ordem do Tab** é barra do Lume → grafo → Órbitas | Fluxo → inspetor, e a janela abre com o foco na barra do Lume. O plano dizia grafo → inspetor → barra. Com o grafo em primeiro, quem abria o app e digitava deixava de falar com o Lume, e um Espaço pausava o agente selecionado;
- **diferença 4:** Autonomia e Entrega não ficam mais desligados durante o pedido ao Helper. Desligado, o controle perdia o foco logo depois do Espaço. A segunda mudança antes de a primeira voltar continua recusada, pelo modelo de tela;
- **acréscimo, tecla T:** percorre as trajetórias do cartão selecionado, primeiro as que saem. O plano tinha ⌫ para remover a trajetória selecionada, mas nenhuma tecla para selecioná-la;
- **acréscimo, ⌘Z:** desfaz a remoção enquanto o aviso "Trajetória removida" está na tela. O botão Desfazer não entra no Tab sem a navegação do sistema;
- **acréscimo:** o controle segmentado (Autonomia, Entrega, Órbitas | Fluxo, Sensibilidade, filtros) virou uma parada de foco: ← → movem o anel sem mudar o valor, Espaço ou Enter confirmam. Sem isso o Enter do grafo não teria onde pousar;
- **acréscimo:** no Fluxo a área rola até o cartão escolhido pelo teclado quando ele está fora da vista; trocar de modo pelo seletor mantém o foco no seletor;
- **consertos que o passeio de Tab achou:**
  - em Tarefas, o editor de prompt prendia o teclado: cada Tab escrevia uma tabulação no prompt e o foco não saía mais. Agora o Tab passa adiante e ⌥Tab escreve a tabulação;
  - com o ⌘K aberto, o Tab levava o foco para a tela de trás, e as teclas passavam a agir no grafo coberto. Agora fica no campo;
  - o "Aplicar" do manifesto em JSON ganhou ⌘↩ (no editor o Tab escreve tabulação, que é o esperado num JSON; o Esc já cancelava);
- **limite 1:** no Fluxo as setas andam pelos cartões dos agentes, não pela fonte. Ligar o WhatsApp a um agente sem mouse é pelo ⌘K ("Ligar WhatsApp a …") ou pela ação do VoiceOver;
- **limite 2:** arrastar um cartão do Fluxo para outro lugar continua só com o mouse. É arrumação da tela, não muda o sistema;
- para ver sem Helper: `.build/debug/Orbita --demo --screen=fluxo --key=tab --key=down --key=l --still --snapshot=<arquivo.png>` manda as teclas e captura; `--tab-tour=<n>` aperta Tab n vezes e diz onde o foco parou a cada uma.

Roteiro do teclado, tela a tela. Conferi pelo modo de captura (teclas entregues à janela e a parada de foco lida a cada uma), com a "Navegação por teclado" do macOS desligada:

| Tela | Onde o Tab para, em ordem | Teclas conferidas |
| --- | --- | --- |
| Sistema · Órbitas | barra do Lume → grafo → Órbitas \| Fluxo → Autonomia | setas (mesma órbita e entre órbitas), Enter e Esc, Espaço pausa, ← → e Espaço na Autonomia e no seletor |
| Sistema · Fluxo | barra do Lume → grafo → Órbitas \| Fluxo → Autonomia ou Entrega | setas (com rolagem), L + Enter liga, L sem destino mostra o motivo, T, ⌫ e ⌘Z, Enter e Esc, ← → e Espaço na Entrega |
| Tarefas | filtro → editor de prompt → "Outra resposta…" | o Tab sai do editor sem mudar o texto |
| Configuração do agente | filtro de quem escutar → busca → campo de regra → os dois controles segmentados do fim | só a ordem |
| Log de decisões | busca | só a ordem |
| Modelos | campo da chave | só a ordem |
| Lançar | campo da conversa | só a ordem |
| Aguardando você | nenhuma parada | os pedidos se resolvem pelo ⌘K ("Aprovar …", "Recusar …") ou pela notificação |
| ⌘K e painel ⌥Espaço | o campo (o Tab não sai) | ↑ ↓, Enter, Esc (etapa 5) |

Nas telas de baixo da tabela o que existe além dos campos são botões, menus e interruptores comuns. No macOS eles só entram no Tab com "Navegação por teclado" ligada nos Ajustes; com ela desligada, o caminho é o ⌘K, que abre telas, agentes, tarefas e pedidos. Não criei paradas próprias para eles: seria divergir do padrão do sistema, e a decisão 6 só pedia o grafo.

**O que não foi conferido na etapa 7:**

- **as telas com "Navegação por teclado" ligada.** É o critério "todas as telas navegáveis só pelo teclado" para Tarefas, Log, Modelos, Aguardando você e Configuração: com ela ligada, todo botão deveria entrar no Tab, porque são controles comuns do sistema. Ligar isso muda um ajuste do seu Mac inteiro, então não mexi; tentei ligar só para o processo de teste (argumento de linha de comando e pasta pessoal falsa) e o macOS ignorou. Vai no roteiro manual;
- **o VoiceOver de verdade.** Os rótulos, as ações e os cabeçalhos estão no código e nos testes, mas não ouvi o VoiceOver ler nenhuma tela. Vai no roteiro manual;
- **o Reduzir Movimento ligado no sistema.** Os testes cobrem a função que decide (parado com o ajuste ligado) e cada tipo de animação parando; não liguei o ajuste no seu Mac;
- **a janela com o foco de verdade.** No modo de captura a janela não vira a janela ativa (para não tirar o teclado do que você está usando), e as teclas são entregues direto a ela. Apertar as teclas num teclado físico vai no roteiro manual.

O que a etapa 6 entregou, e onde ficou diferente do que estava escrito aqui:

- pedido novo em "Aguardando você" vira notificação com Aprovar e Recusar; as duas ações mandam o mesmo `resolveApproval` do botão do app (é o critério de aceite, e tem teste). Pedido resolvido na janela ou na barra de menus tira a notificação;
- o Helper avisa cada alerta publicado (`alertRaised`), sem o corpo do alerta. O app notifica só o URGENTE, com o título e o som padrão; ATENÇÃO fica no log. Com o agente em Sugerir, o alerta só é avisado depois de aprovado;
- clicar no corpo abre "Aguardando você" (pedido) ou o log na decisão (alerta);
- sem pacote `.app`, com `--demo` e na captura de tela não há notificação;
- **acréscimo:** o pedido que já esperava quando o app abriu não notifica (aparece na barra de menus e na janela). Sem isso, toda abertura do app repetiria as notificações antigas;
- **acréscimo:** com o app na frente, a notificação de pedido vai só para a Central, sem faixa: o pedido já está na tela. O alerta urgente aparece sempre;
- **acréscimo:** resposta que chega com o Helper fora do ar, ou que o Helper recusa, abre a janela em "Aguardando você" em vez de falhar calada.

**O que não foi conferido:** a notificação de verdade do macOS (o pedido de permissão, a faixa, os botões Aprovar e Recusar na faixa). Ela só existe com o app empacotado e ligado ao Helper de verdade, e abrir isso mostraria o pedido de permissão na sua tela e reiniciaria o seu Helper. Os testes cobrem a decisão do que notificar e o que cada resposta faz, com uma central de mentira; o caminho até o sistema (`SystemNotificationCenter`) compila e fica no roteiro do teste manual.

O que a etapa 5 entregou, e onde ficou diferente do que estava escrito aqui:

- ⌥Espaço abre o painel de comando sobre o app que estiver na frente; ⌘K (ou o campo do cabeçalho, que estava desligado) abre a mesma lista dentro da janela; "Painel de comando" no rodapé da barra de menus também abre. Esc, executar um comando ou clicar fora fecham;
- os comandos: ir para Sistema, Fluxo, Tarefas, Aguardando você, Modelos, Log de decisões e Lançar agente; por agente, abrir, pausar ou retomar, configurar e ver o log; por pedido, aprovar e recusar; por tarefa aberta, abrir; e "Ligar". Nenhum chama o modelo. Texto que não é comando vira "Pedir ao Lume", que abre o Lançar com o texto;
- **diferença 1:** a linha do Lume conta nas 8: com texto, são até 7 comandos e ela;
- **diferença 2:** "Ligar" oferece também WhatsApp → agente, além de agente → agente. É o caminho sem mouse do Fluxo, e a fonte é uma das pontas que se arrasta lá;
- **diferença 3:** "Configurar" só aparece para quem escuta o WhatsApp, que é quem tem tela de configuração;
- **diferença 4, o aviso de atalho em disputa quase nunca aparece.** O plano dizia que a barra de menus avisaria se outro app fosse dono do ⌥Espaço. O sistema aceita o registro mesmo assim: abri duas cópias do app pedindo o mesmo atalho e as duas receberam "ok". O aviso ("⌥Espaço em uso") só aparece se o sistema recusar o registro; se outro app disputar o atalho, o painel continua abrindo pela barra de menus;
- **acréscimo:** depois de "Ligar", a janela abre no Fluxo com a ligação nova selecionada. Pausar, retomar, aprovar e recusar fecham o painel quando dão certo; se o Helper recusa, o painel fica aberto com o motivo no rodapé;
- **acréscimo:** abrir o painel relê as tarefas abertas (um pedido ao Helper, sem modelo), para valer com a janela fechada;
- para ver sem Helper: `.build/debug/Orbita --demo --screen=painel --type=kepler --still --snapshot=<arquivo.png>` abre o painel pelo mesmo caminho do atalho, digita e captura; `--key=down|up|enter|esc|cmd-k` manda teclas; `--screen=comandos` abre o ⌘K.

Critério de aceite "⌥Espaço abre o painel de qualquer app; Esc fecha": conferi por captura que o painel abre pela função que o atalho chama, que o registro do atalho é aceito pelo sistema, que o texto digitado chega ao campo, que ↑↓ e Enter funcionam e que o Esc fecha. **Não apertei ⌥Espaço de verdade com outro app na frente**: isso pede uma tecla física (simular a tecla digitaria no app que estivesse aberto na sua frente) e fica no roteiro do teste manual.

O que a etapa 4 entregou, e onde ficou diferente do que estava escrito aqui:

- fechar a janela não encerra mais o app: ele sai do Dock e fica na barra de menus. "Abrir Órbita" no painel, ou abrir o app de novo, traz a janela e o Dock de volta. "Encerrar" (⌘Q) encerra; o Helper segue. A conexão com o Helper nasce com o app, não com a janela;
- o item da barra de menus é a estrela do Lume, com o número de pedidos ao lado. O painel tem as seções Lume, Agentes e Aguardando você, e o rodapé. Aprovar e Recusar no painel mandam o mesmo `resolveApproval` do botão do app;
- "Aguardando você" virou tela da navegação, com a lista dos pedidos;
- **diferença 1:** o rodapé do painel tem Abrir Órbita e Encerrar. "Painel ⌥Espaço" entra na etapa 5, junto com o painel;
- **diferença 2:** a tela "Aguardando você" não reusa o `ApprovalCard` (320 pt, título cortado em duas linhas): cada pedido é um cartão da largura da coluna, nas mesmas cores, com o título inteiro, a hora e "Ver no log". O `ApprovalCard` é o do painel da barra;
- **acréscimo:** a lista de agentes do painel põe primeiro quem pede você, quem falha e quem parou pelo orçamento, mostra até 10 e resume o resto em "+ N agentes". Clicar num agente abre a janela com o planeta selecionado;
- **acréscimo:** o painel é fechado pelo próprio item da barra (um clique no botão dele). Fechar a janela do painel direto deixava o `MenuBarExtra` achando que ele seguia aberto: o clique seguinte no ícone não abria nada. Conferi os dois jeitos pela linha de comando;
- para ver sem Helper: `.build/debug/Orbita --demo --screen=barra --still --snapshot=<arquivo.png>` abre o painel pelo item de verdade e captura; `--click=<x>,<y>` clica dentro dele. `Scripts/run.sh -- --demo --window=fechada` abre o app só na barra de menus.

Medida com a janela fechada (versão release, `--demo --window=fechada`, nesta máquina, 3 amostras de 5 s do `top` pelo PID):

| | Janela aberta | Janela fechada |
| --- | --- | --- |
| Tipo do app (`lsappinfo`) | Foreground | UIElement (fora do Dock) |
| CPU | 0,0 % | 0,0 % |
| Memória (`footprint`) | 43 MB | 52 MB |

A memória não cai ao fechar a janela: o que ela alocou não é devolvido, e a troca para fora do Dock soma um pouco. A medida é do app sozinho, com o runtime de demonstração: sem o Helper de verdade do outro lado.

O que a etapa 3 entregou, e onde ficou diferente do que estava escrito aqui:

- figurinha, emoji solto, mídia sem legenda e áudio sem transcrição viram "ignorada" sem chamar o modelo; a condição pronta do Fluxo é conferida em código; o agente agendado recebe as mensagens do período e, sem nenhuma nova, não chama o modelo. As três valem também na prévia e no teste no histórico;
- **diferença 1:** pontuação solta ("?", "!!") vai ao modelo. O plano dizia "sem nenhuma letra ou número", mas um "?" depois de um pedido é cobrança, e ignorar isso em código cortaria regra de negócio para economizar centavos;
- **diferença 2:** o texto do log ficou "Figurinha: sem texto para analisar." no resumo e "Decidida pelo Órbita, sem chamar o modelo." no passo, o mesmo passo para os três casos. O log mostra "SEM MODELO" onde iria o nome do modelo;
- **diferença 3:** a condição pronta que **vale** sai do prompt do destino: o código já conferiu, e perguntar de novo gastaria tokens e deixaria o modelo discordar do campo;
- **diferença 4:** o período do tique começa no tique da última decisão que **não falhou**. Depois de uma falha (chave inválida, servidor fora), o tique seguinte ainda leva as mensagens que o anterior não resumiu;
- **acréscimo:** a decisão em código não tira o agente do estado "falhando". Uma figurinha não prova que a chave voltou a funcionar;
- **acréscimo:** ela acontece antes da conferência do orçamento. Com o orçamento esgotado, o que não custa nada continua sendo decidido;
- o resumo do teste no histórico é escrito pelo código, logo depois da fala do Lume ("Testei nos últimos 7 dias: 2 avisos, 1 tarefa, 9 ignoradas. Se estiver bom, é só confirmar para lançar."), e a conversa caiu para 2 rodadas por mensagem. As mensagens do teste não vão mais ao prompt do Lume;
- **diferença 5:** o teste roda também quando o Lume o pede na última rodada (busca de nomes na primeira, rascunho e teste na segunda): ele não precisa de outra rodada. Com tudo falhando, o resumo diz o motivo e pede outro teste; com o rascunho incompleto ou o orçamento esgotado, "Não testei no histórico: …";
- a lista de partida de nomes foi de 9 para 31 planetas (7 do Sistema Solar e 24 exoplanetas com nome aprovado pela IAU);
- **diferença 6:** Orbitar e Dagon ficaram de fora: têm nome oficial, mas os planetas foram refutados depois. Conferi os nomes na lista de nomes próprios de exoplanetas da Wikipédia. O `max_uses` da busca já tinha caído para 2 na etapa 1;
- a prévia da configuração do agente só chama o modelo pelo botão "Atualizar prévia". Abrir a tela, editar regra, salvar e descartar pedem com `refresh: false`, que devolve o cache e conta as mensagens sem prévia. Para ver sem gastar: `Scripts/run.sh -- --demo=previa --screen=config:proxima`;
- **acréscimo:** sem nenhuma prévia, o rodapé da coluna mostra "5 sem prévia" no lugar de "0 tarefas · 0 ignoradas", que diria o que não se sabe;
- **diferença 7:** o título da coluna continua "Prévia ao vivo", como na imagem do design, e a frase embaixo virou "Mude as regras ao lado e atualize para ver a decisão mudar aqui."

O que a etapa 2 entregou, e onde ela ficou diferente do que estava escrito aqui:

- toda chamada ao modelo passa pelo medidor e sai de uma conta (agente ou Lume). O consumo fica na tabela `usage` e sobrevive a reiniciar o Helper;
- o agente que gasta os tokens do dia entra em `budgetExceeded`, o log mostra o motivo e ele volta sozinho à meia-noite ou quando o limite sobe, com a entrada dos que ficaram sem decisão;
- Modelos mostra, por agente e para o Lume, o consumo de hoje, o custo estimado e as chamadas, e edita os dois limites. O menu do modelo traz o preço e há um menu de esforço por agente. Para ver sem gastar: `Scripts/run.sh -- --demo=orcamento --screen=modelos`;
- **diferença 1:** a proposta de regra, com o orçamento esgotado, não responde `.failure`: cai para o motivo que você escreveu na correção, como já fazia sem provedor. A correção não é perdida por causa do orçamento;
- **diferença 2:** a tabela `usage` tem uma linha por conta, dia, finalidade **e modelo**. Sem o modelo não dá para estimar o custo de quem trocou de modelo no meio do dia;
- **diferença 3:** a contagem do que ficou sem decisão fica só em memória. Se o Helper reiniciar com um agente esgotado, o agente continua parado (o consumo está no banco), mas a entrada da volta conta só o que chegou depois do reinício;
- **acréscimo:** o cabeçalho tira da conta de "em órbita" quem parou pelo orçamento e diz "1 SEM ORÇAMENTO"; a coluna de Modelos foi de 640 para 760 pt para caber modelo, esforço e consumo na mesma linha.

O que a etapa 1 mudou em cada chamada, pelo tamanho do texto (a medida real é o `usage` das respostas, que a etapa 2 passa a somar):

- o SYSTEM do Proxima caiu de cerca de 8.300 para 2.350 caracteres, e o do Lume perdeu 4.773: o schema da saída ia duas vezes;
- toda chamada diz o esforço de raciocínio, que antes ficava no padrão mais caro do modelo;
- o USER vai em JSON de uma linha, com as mensagens anteriores cortadas em 500 caracteres;
- em rajada, no lote da prévia e na conversa com o Lume, o SYSTEM é lido do cache de prompt.

Não medi com a API de verdade: os testes usam respostas prontas, sem rede e sem gastar a sua chave.

## O que o código de hoje faz e o que isso muda no plano

- **Seis lugares chamam o modelo**, todos por `LLMProvider.complete` ou `searchWeb`:
  - a decisão de um agente (`AgentRunner.decide`), que também serve ao reprocessamento depois de uma correção;
  - a prévia ao vivo e o teste no histórico (`RuntimeService+Preview`), até 20 chamadas cada;
  - a proposta de regra (`draftRule`), no modelo do agente corrigido;
  - o Lume (`runLume`), no Fable 5.2, até 3 rodadas por mensagem;
  - a busca de nomes de planetas (`PlanetNameSearch`): uma busca na web e uma escolha, no Haiku.
- **Nada confere o `Budget`.** O estado `AgentStatus.budgetExceeded` existe no contrato e na interface ("ORÇAMENTO ESGOTADO"), e nada o produz.
- **O JSON Schema da saída vai duas vezes em toda chamada**: em `output_config.format`, que é o que a API usa para restringir a resposta, e de novo como texto em `<formato>` no SYSTEM. O dos agentes tem 5.940 caracteres; o do Lume, 4.773.
- **Nenhuma chamada diz o esforço de raciocínio.** Os três modelos do catálogo pensam por padrão, e o que pensam é cobrado como saída: o Sonnet 5.5 e o Fable 5.2 no nível `high`, o Haiku 5.5 no `medium`.
- **Não há cache de prompt**, e o `Usage` só conhece tokens de entrada e de saída.
- **A prévia ao vivo roda sozinha**: ao abrir a configuração, ao salvar, ao descartar e 0,8 s depois de cada edição. Mudar o texto de uma regra muda o SYSTEM e invalida o cache em memória: são até 20 chamadas a cada pausa na digitação.
- **Um agente agendado decide no escuro.** O tique chega ao prompt sem nenhuma mensagem: `promptContext` só busca conversa anterior quando o evento é uma mensagem. A Hypatia, se ligada, gastaria uma chamada por semana para resumir nada.
- **Proxima e Kepler estão no Sonnet 5.5** na carga inicial; Galileo e a busca de nomes, no Haiku 5.5; o Lume, no Fable 5.2.
- **O app encerra ao fechar a janela** (`applicationShouldTerminateAfterLastWindowClosed`), e a assinatura dos avisos do Helper começa no `.task` da janela. Atalho global, item na barra de menus e notificação pedem o app vivo sem janela.
- **"Aguardando você" está desligado na navegação.** O pedido pendente aparece só como um cartão no Sistema, um por vez.
- **O bridge não baixa áudio**: `audioPath` é sempre `null`, e o Helper força `transcribeAudio = false`.
- **O macOS desta máquina (26.3) lê Ogg Opus**, o formato dos áudios do WhatsApp (`afconvert -hf` lista `Oggf` com `opus`). Não há `ffmpeg` instalado.
- **Teclado**: fora dos campos de texto, só há atalhos soltos (⌘C, ⌘↵, Esc, zoom do Fluxo). Não há navegação por setas no Órbitas nem no Fluxo. O rótulo falado dos planetas existe.
- **A regra de quando animar está num lugar só** (`MotionGate`), mas há quatro `withAnimation`/`.animation` fora dele (Lançar, Órbitas, Controls) para conferir.

## Dúvidas sobre a spec e o que ficou decidido (02/12/2026)

| Dúvida | Decisão |
| --- | --- |
| D1. O que o painel ⌥Espaço faz (não há desenho) | Comandos resolvidos em código, sem tokens; o que não for comando vira mensagem ao Lume e abre o Lançar. O ⌘K abre a mesma lista dentro da janela |
| D2. Trocar o Proxima e o Kepler para o Haiku na carga | "Deve ser customizável": a escolha é sua em Modelos, com o preço e o consumo à vista, e o esforço de raciocínio vira escolha também. Em 03/12/2026 você decidiu trocar também o padrão: os dois vêm no Haiku, e a revisão 6 da carga troca no banco quem ainda está no Sonnet instalado |
| D3. O que acontece quando o orçamento estoura | Tokens do dia: o agente para até a meia-noite e volta sozinho. Chamadas por minuto: espera a vez, sem perder nada |
| D4. Prévia ao vivo | Por botão: "Atualizar prévia". Nada chama o modelo sem você pedir |

### D1. Painel de comando

- **Janela**: `NSPanel` sem borda, flutuante, 640 pt de largura, no terço de cima da tela em que o cursor está. Campo com a estrela do Lume, lista de até 8 resultados e a linha de atalhos ("↵ executar · esc fechar"). Clicar fora ou Esc fecha.
- **Atalho**: ⌥Espaço registrado com `RegisterEventHotKey` (Carbon). Não pede permissão de Acessibilidade nem biblioteca. Se outro app já for dono do atalho, o item da barra de menus avisa.
- **Comandos**, todos resolvidos em código (`CommandCatalog`, função pura):
  - ir para Sistema, Fluxo, Tarefas, Aguardando você, Modelos, Log de decisões ou Lançar agente;
  - por agente: abrir, pausar ou retomar, configurar, ver o log;
  - por pedido pendente: aprovar ou recusar;
  - por tarefa aberta: abrir a tarefa;
  - ligar um agente a outro ("Ligar Draugr → Kepler · tarefa"), só os pares que `TrajectoryRules` aceita. É também o caminho sem mouse que o item 5 pede para o Fluxo.
- **Busca**: sem acento e sem diferenciar maiúsculas; começo de palavra vale mais que meio.
- **Lume**: a última linha é sempre "Pedir ao Lume: “…”". Enter nela abre a janela no Lançar com o texto, como a barra de baixo do Sistema.
- **Fica fora**: o Lume executar ações ou responder perguntas por conversa. Ele continua só criando agentes.

### D2. Modelo e esforço customizáveis

Li a sua resposta assim: o app não escolhe modelo por você. Se a intenção era outra (trocar o padrão e deixar customizável), diga e eu faço a revisão 6 da carga.

**03/12/2026: feita a revisão 6.** O Proxima e o Kepler passam a vir no Haiku 5.5. No banco que já existe, só muda quem ainda está no Sonnet da carga inicial; modelo escolhido em Modelos fica, e o esforço escolhido também. A Hypatia, que roda por agenda, continua no Sonnet. Voltar é uma escolha no menu de modelo do agente.

- A seção "Modelo de cada agente" de Modelos mostra, ao lado de cada modelo, o preço por milhão de tokens (`ModelCatalog`: Haiku 5.5 US$ 0,10 / 0,50; Sonnet 5.5 US$ 2 / 10; Fable 5.2 US$ 8 / 40, lidos em 02/12/2026).
- `ModelRef` ganha `effort` opcional (`low`, `medium`, `high`). Ausente, vale o padrão da tabela em "Economia de tokens". O menu "Esforço" fica ao lado do modelo: Baixo, Médio, Alto.
- Cada linha mostra o consumo do dia, o limite e o custo estimado ("34.200 de 200.000 tokens · ≈ US$ 0,09").
- Para referência: com 300 mensagens por dia, o Proxima no Sonnet custa na ordem de US$ 3 a 6 por dia hoje; no Haiku, centavos.

### D3. Orçamento

- **O que conta**: toda chamada ao modelo, na conta de quem ela serve. Decisão, reprocessamento, prévia, teste no histórico e proposta de regra vão para a conta do agente. Lume, busca de nomes e o teste de um rascunho que ainda não é agente vão para a conta `lume`.
- **Tokens**: entrada + saída, com o que foi lido ou escrito no cache contado como entrada. O limite é conferido antes da chamada, então pode passar por uma chamada.
- **Onde fica**: tabela `usage` (migração v7), uma linha por conta, dia, finalidade e modelo, somada a cada chamada. As chamadas por minuto ficam só em memória.
- **Tokens do dia esgotados**:
  - o agente passa a `budgetExceeded` e para de decidir até a meia-noite do fuso do Mac;
  - o log ganha uma entrada com o motivo, no evento que não pôde ser decidido: "Orçamento do dia esgotado: 200.000 tokens. Volta à meia-noite." (`failed`, com o texto em `error`);
  - o que chegar nesse tempo é descartado sem chamar o modelo e contado. As mensagens continuam gravadas, como contexto;
  - na volta (meia-noite, ou você subiu o limite em Modelos), outra entrada: "37 eventos ficaram sem decisão enquanto o orçamento estava esgotado." (`ignored`, sobre um tique do sistema);
  - prévia e teste respondem `.failure` com o mesmo motivo; a proposta de regra cai para o motivo escrito na correção; o Lume responde com o erro na conversa.
- **Chamadas por minuto**: a chamada espera a janela de 60 s abrir. A fila do agente (200 eventos) segura o resto.
- **Fila cheia** (herdado da fase 2): quando a caixa do agente descarta eventos numa rajada, o barramento conta. Na decisão seguinte o log ganha "12 eventos ficaram sem decisão: chegaram mais rápido que o limite de 20 chamadas por minuto." A fila da fonte WhatsApp (1.000) só registra no log do sistema: `receive` não chama o modelo e não deve encher.
- **Lume**: orçamento próprio, gravado em `settings` e editável em Modelos. Padrão: 300.000 tokens por dia e 30 chamadas por minuto (eram 10 até 03/12/2026; subiu para o teste no histórico de 20 mensagens caber na janela).
- **Ciclos** continuam recusados. Com orçamento um ciclo teria teto, mas gastaria esse teto inteiro todos os dias.

### D4. Prévia por botão

- `previewRules` ganha `refresh`. Com `false`, o Helper devolve só o que está no cache em memória e quantas mensagens faltam; com `true`, chama o modelo para as que faltam.
- A tela abre com `refresh: false`. Se falta alguma: "12 de 20 mensagens sem prévia" e o botão "Atualizar prévia". Editar uma regra só marca a prévia como desatualizada.
- Mudar só o filtro continua sem custo, pelo cache.
- A primeira chamada de um lote roda sozinha e as outras, 4 por vez, depois dela: assim elas leem o cache de prompt que a primeira gravou.

## Economia de tokens

Estimativas por tamanho de texto, a cerca de 3,3 caracteres por token. A medida de verdade é o `usage` de cada resposta, que passa a ser somado e mostrado em Modelos.

### Menos tokens por chamada

1. **Schema uma vez só.** Sai o `<formato>` do SYSTEM dos agentes, do Lume e da proposta de regra; o schema segue em `output_config.format`. Cerca de 1.800 tokens a menos por decisão (o SYSTEM do Proxima cai de uns 8.300 para 2.400 caracteres) e 1.400 por rodada do Lume.
2. **Esforço explícito** em `output_config.effort`:

   | Chamada | Esforço padrão |
   | --- | --- |
   | Decisão de agente, proposta de regra, escolha de nomes | `low` |
   | Agente que escreve prompt (saída `codePrompt`) | `medium` |
   | Lume | `medium` |

   O do agente é o padrão quando `ModelRef.effort` está vazio (D2).
3. **USER enxuto.** JSON compacto no lugar do indentado; cada mensagem anterior cortada em 500 caracteres (a atual segue inteira); a lista de projetos só para quem produz tarefa ou prompt.
4. **Resposta curta.** A base passa a pedir no máximo 3 passos de uma frase, e um só quando o veredito é `ignored`.
5. **Cache de prompt em rajada.** O SYSTEM vira um bloco estável (base, prompt do agente, manifesto, regras, exemplos) com `cache_control`; a condição da trajetória vai num segundo bloco, depois da marca. A marca só é posta quando o agente chamou o modelo nos últimos 5 minutos, num lote (prévia, teste, reprocessamento) ou na conversa com o Lume, que leva várias falas seguidas: tráfego esparso não paga os 25% a mais da escrita. Ler do cache custa de 2,5% a 10% do preço de entrada.
6. **Lume menor.** A conversa no prompt cai de 20 falas de até 1.200 caracteres para 12 de até 600; o rascunho já carrega o estado.
7. **`max_tokens` como freio**, não como ajuste: 4.000 nas decisões, 8.000 no Galileo e no Lume, 1.000 na regra, 2.000 na escolha de nomes.

### Chamadas que deixam de existir

8. **Mensagem sem conteúdo é decidida em código.** Texto sem nenhuma letra ou número (figurinha, emoji, imagem sem legenda, áudio sem transcrição) e sem anexo com nome de arquivo vira `ignored` com zero tokens e o passo "Sem texto para analisar: decidida sem chamar o modelo." Documento com nome ainda vai ao modelo. A correção pelo log funciona igual.
9. **Condição pronta conferida em código** (herdado da fase 5). As cinco frases do menu viram conferência de campo: urgência URGENTE, exige código, tem prazo, nível URGENTE, me menciona. Quando não vale, o destino grava `ignored` com zero tokens e "A condição da trajetória não vale: tarefa sem prazo." Condição escrita à mão continua indo ao modelo.
10. **Tique sem dados não chama o modelo.** Um agente agendado com a fonte WhatsApp e `readMessages` passa a receber as mensagens das conversas que escuta desde a última decisão dele (até 7 dias, as 60 mais recentes, 300 caracteres cada). Sem nenhuma, `ignored` em código: "Nada novo desde o último resumo."
11. **O resumo do teste sai do código.** Depois de `testOnHistory`, o runtime escreve "Testei nos últimos 7 dias: 2 avisos, 1 tarefa, 9 ignoradas. Se estiver bom, é só confirmar para lançar." e não chama o Lume de novo. Uma rodada do Fable a menos por teste; o limite cai de 3 para 2 rodadas.
12. **Menos buscas na web.** A lista de partida de nomes vai de 9 para cerca de 30 planetas reais (Sistema Solar e nomes oficiais da IAU), e `max_uses` da busca cai de 3 para 2.
13. **Prévia por botão** (D4).

### O que não muda, e por quê

- **Uma decisão por mensagem.** Juntar mensagens seguidas numa chamada mexeria no log, na correção e na prévia. No Haiku economizaria centavos por mês.
- **Recusa do modelo** segue virando decisão com falha. Tentar de novo em outro modelo gastaria mais.
- **Regra proposta** segue no modelo do agente corrigido, mais barato que o do Lume.

### Travas

Testes que quebram se o prompt voltar a crescer: o SYSTEM de cada agente da carga tem um teto em caracteres, `<formato>` não aparece em nenhum SYSTEM, e o USER não tem indentação.

## Decisões onde a spec é omissa (sigo assim se você não disser o contrário)

1. **App residente.** Fechar a janela não encerra mais o app: ele sai do Dock (`.accessory`) e fica na barra de menus, com o atalho e as notificações. Abrir a janela volta ao Dock. ⌘Q encerra o app; o Helper segue. A assinatura dos avisos do Helper passa do `.task` da janela para a subida do app.
2. **Barra de menus.** `MenuBarExtra` em estilo janela, 320 pt, com seções em lista para a fase 7 acrescentar a de limites:
   - **Lume**: conectado ou Helper fora do ar, e "N em órbita";
   - **Agentes**: esfera, nome e estado de cada um;
   - **Aguardando você**: até 3 pedidos com Aprovar e Recusar, e "Ver todos";
   - **Rodapé**: Abrir Órbita, Painel ⌥Espaço, Encerrar.

   O ícone é a estrela do Lume, com o número de pedidos pendentes ao lado quando há algum.
3. **Tela "Aguardando você".** O item da navegação passa a valer: a lista dos pedidos com o `ApprovalCard`. É para onde levam a notificação e o "Ver todos".
4. **Notificações.**
   - Quem publica é o app, com `UNUserNotificationCenter`. Com o app encerrado não há notificação; os pedidos aparecem ao abrir.
   - **Pedido**: categoria com Aprovar e Recusar. A ação manda o mesmo `resolveApproval` do botão do app. Pedido resolvido em outro lugar tira a notificação.
   - **Alerta**: o Helper avisa cada alerta publicado (`RuntimeUpdate.alertRaised`). Só o nível URGENTE notifica; ATENÇÃO fica no log. O texto é o título do alerta, sem o corpo.
   - Clicar no corpo abre a janela em "Aguardando você" ou no log, na decisão.
   - A permissão é pedida na primeira abertura. Sem pacote `.app` (`swift run`) e com `--demo`, as notificações ficam desligadas.
5. **Orçamento na tela.** Modelos mostra consumo, limite e custo por agente e para o Lume, e edita os dois limites. O inspetor do planeta mostra "ORÇAMENTO ESGOTADO · volta 00:00 · 37 sem decisão".
6. **Teclado no grafo.** O Órbitas e o Fluxo são, cada um, uma parada de foco:
   - setas mudam a seleção (no Órbitas, ← → na mesma órbita e ↑ ↓ entre órbitas; no Fluxo, pela posição dos cartões);
   - Enter abre o inspetor, Espaço pausa ou retoma;
   - no Fluxo, L abre "Ligar a…" com os destinos compatíveis, e ⌫ remove a trajetória selecionada, com o Desfazer de sempre;
   - Tab segue para o inspetor e para a barra do Lume.

   Não depende de "Navegação por teclado" estar ligada nos Ajustes do macOS.
7. **VoiceOver.** Cada planeta e cada cartão continua um elemento com rótulo completo, agora com os estados novos ("Proxima, escuta WhatsApp, orçamento esgotado, volta à meia-noite"). No Fluxo, cada cartão ganha uma ação por destino compatível ("Ligar a Kepler"). Títulos de seção marcados como cabeçalho; linhas do log e das tarefas lidas como uma frase.
8. **Transcrição.**
   - **Motor**: framework Speech do sistema, com reconhecimento local obrigatório (`requiresOnDeviceRecognition`). O WhisperKit ficou de fora: é uma dependência e um modelo de centenas de MB.
   - **Áudio sob demanda**: o bridge ganha o método `audio` (conversa e id → caminho do arquivo). O Helper só o chama depois de a mensagem passar no `ListenFilter` e com o toggle ligado: áudio de conversa não escutada nunca vai a disco. O contrato da seção 9 e o teste de superfície do bridge mudam junto.
   - O arquivo fica em `~/Library/Application Support/Orbita/audio/` (`0700`, arquivo `0600`) e é apagado ao fim da transcrição; sobra sai quando o Helper sobe.
   - Um áudio por vez, até 10 minutos. O texto entra como "[áudio] …". Falhou ou passou do limite: a mensagem fica sem texto e cai no item 8 da economia.
   - O toggle só liga se o reconhecimento local em pt-BR existe e a permissão foi dada; senão o Helper responde o motivo.
   - **Microfone** da barra do Lume, do Lançar e do painel: ditado no app (`AVAudioEngine` + Speech local), que escreve no campo. O `Info.plist` ganha os dois textos de permissão.
   - **Etapa 0**: antes de construir, provar no Helper de verdade que a permissão aparece para um LaunchAgent, que o pt-BR local está disponível e que o Ogg Opus abre. Se algo falhar, paro e pergunto.
9. **`● NOVO` depois de reabrir.** O Helper diz quem é novo: agente não nativo sem nenhuma decisão no log. Vai no snapshot (`fresh`), sem tabela nova.
10. **Histórico do prompt** (herdado da fase 3). Tabela `prompt_versions` (migração v8; a v7 ficou com a `usage`), com as 10 últimas versões por tarefa. Em Tarefas, o número da versão vira um menu com data e "Restaurar"; restaurar cria uma versão nova com o texto antigo. Sem modelo.
11. **Correção do Kepler pelo log** (herdado da fase 3). Duas correções: "Projeto errado" (escolhe o projeto e a tarefa muda na hora) e "Não era duplicata" (a tarefa apagada volta). As duas viram exemplo no prompt dele e podem virar regra. Decisão do Galileo aceita só "Estava certo": refazer o prompt é o "Gerar de novo" da tarefa.
12. **Duplicata com confiança baixa** (herdado da fase 3): não apaga. A tarefa fica e a decisão ganha o passo "Possível duplicata, mantida por confiança baixa."
13. **"Lume sugere: escutar Fulano"** (herdado da fase 4). Calculado em código, sem modelo e sem ler conversa não escutada: pessoa de um projeto que o agente não escuta nem bloqueia e com quem você conversou nos últimos 7 dias (`lastMessageAt` da lista de conversas). "Lume sugere: Carlos está no projeto Loja e vocês conversaram esta semana. Escutar também?" com Escutar e Agora não. O exemplo do design ("mandou 3 pedidos com prazo") pediria ler o que não é escutado, o que a privacidade proíbe.
14. **Node embutido.** `ARCHITECTURE.md` deixava para esta fase embutir o binário do Node; `fase-6.md` não pede. Fica de fora (são cerca de 100 MB num app de uso pessoal) e a linha da arquitetura muda para "sem fase marcada".
15. **Posição dos textos no Órbitas** (herdado da fase 5): meço a CPU com o painel aberto. Só guardo o resultado de `planetLabels` por posição e tamanho se a medida pedir.

## Mudanças de contrato (`CONTRACTS.md`, no mesmo commit do código)

| Onde | Mudança |
| --- | --- |
| Seção 2, `ModelRef` | `effort: Effort?` (`low`, `medium`, `high`); ausente vale o padrão por tipo de chamada |
| Seção 2, `Budget` | O que conta, espera por minuto, esgotamento do dia e volta à meia-noite; orçamento do Lume em `settings` |
| Seção 3, condição | Frases prontas conferidas em código; tique com as mensagens do período |
| Seção 4 | Decisão tomada em código (zero tokens): mensagem sem conteúdo, condição pronta, tique sem dados; entradas de orçamento e de fila cheia; `Usage.inputTokens` inclui o cache; duplicata com confiança baixa não apaga |
| Seção 5 | Histórico de versões do prompt |
| Seção 7, pedidos | `usage` → `.usage(UsageReport)`; `setLumeBudget(Budget)`; `previewRules(_, refresh:)` → `.preview(PreviewResult)` (itens e quantos faltam); `promptVersions(task:)` e `restorePrompt(task:version:)`; `transcription` → `.transcription(TranscriptionStatus)` |
| Seção 7, avisos | `alertRaised(AlertNotice)` |
| Seção 7, tipos | `SystemSnapshot.fresh`; `budgetExceeded` passa a ser produzido; `PrivacySettings.transcribeAudio` passa a valer; correção de decisão do organizador |
| Seção 8 | Lista de partida maior; `max_uses` 2 |
| Seção 9 | Método `audio` no bridge, somente leitura |

`AGENTS.md`: sai `<formato>` da montagem, a base ganha a regra dos passos curtos, o Lume perde o resumo do teste e ganha a lista maior. `ARCHITECTURE.md`: orçamento, acesso rápido, prévia, Node. `DESIGN.md`: painel de comando, painel da barra de menus, barra de consumo e a seção de acessibilidade.

## Etapas

### 1. Prompt e pedido mais baratos
- Itens 1 a 7 da economia: `<formato>` fora, `effort`, USER compacto, passos curtos, cache em rajada, Lume menor, `max_tokens`.
- `CompletionRequest` ganha `effort`, o trecho do SYSTEM que fica fora do cache e a marca de cache; `Completion` ganha os tokens lidos e escritos no cache.
- Testes:
  - o corpo do pedido leva `output_config.effort` e o SYSTEM em blocos, com `cache_control` só quando pedido;
  - o `usage` com cache soma certo;
  - teto de caracteres do SYSTEM por agente da carga, e nenhum `<formato>`;
  - a condição da trajetória fica depois da marca de cache.

### 2. Orçamento
- `BudgetMeter` (actor), tabela `usage`, as seis chamadas passando por ele, esgotamento e volta, entradas no log, fila cheia.
- `usage` e `setLumeBudget` no XPC; Modelos com consumo, limite, custo, preço e esforço.
- Testes, com relógio controlado:
  - critério de aceite: o agente que estoura entra em `budgetExceeded` e o log mostra o motivo;
  - volta à meia-noite, com a entrada dos que ficaram de fora;
  - a 21ª chamada do minuto espera, e nenhuma se perde;
  - prévia, teste, regra, reprocessamento e Lume gastam da conta certa;
  - subir o limite libera na hora;
  - o consumo sobrevive a reiniciar o runtime.

### 3. Chamadas evitadas em código
- Itens 8 a 13 da economia: mensagem sem conteúdo, condição pronta, tique com dados, resumo do teste, nomes, prévia por botão.
- Testes:
  - figurinha, emoji e áudio sem transcrição viram `ignored` sem chamar o provedor; documento com nome chama;
  - cada frase pronta, valendo e não valendo, sem chamada quando não vale;
  - o tique leva as mensagens do período e, sem nenhuma, não chama;
  - o teste pedido pelo Lume termina em uma rodada, com o texto do código;
  - `previewRules` com `refresh: false` não chama o provedor.

### 4. App residente e barra de menus
- Ciclo de vida (decisão 1), `MenuBarExtra` (decisão 2), tela "Aguardando você" (decisão 3).
- Demonstração e captura do painel da barra de menus; CPU e memória com a janela fechada, registradas aqui.
- Testes do modelo da barra: seções, contagem e aprovar pelo menu.

### 5. Painel ⌥Espaço e ⌘K
- `CommandCatalog`, o `NSPanel`, o atalho global, a paleta dentro da janela.
- Testes:
  - a busca acha por começo de palavra e sem acento;
  - "Ligar" só oferece pares compatíveis;
  - cada comando manda o pedido certo;
  - texto sem comando vira "Pedir ao Lume".
- Critério de aceite (⌥Espaço de qualquer app, Esc fecha): conferido à mão e com captura.

### 6. Notificações
- Categorias, permissão, pedido e alerta urgente, ações.
- Testes com uma central de notificações de mentira:
  - critério de aceite: a ação Aprovar manda o mesmo `resolveApproval` do botão;
  - pedido resolvido tira a notificação;
  - só o alerta URGENTE notifica.

### 7. Acessibilidade
- Teclado no Órbitas e no Fluxo (decisão 6), VoiceOver (decisão 7), conferência do Reduzir movimento em todas as telas.
- Testes:
  - o vizinho de cada planeta em cada direção (função pura);
  - os rótulos falados dos estados novos;
  - nenhuma animação em ciclo com o Reduzir movimento, nas telas que ainda não tinham teste.
- Critério de aceite (todas as telas só pelo teclado, VoiceOver lê planetas e estados): roteiro tela a tela, registrado aqui.

### 8. Transcrição e microfone
- Etapa 0, método `audio` no bridge, transcrição no Helper, toggle, ditado no app (decisão 8).
- Testes: o bridge só expõe os métodos do contrato; áudio de conversa não escutada não é baixado; com o toggle desligado nada é transcrito; o arquivo some depois; o ditado escreve no campo (com reconhecedor de mentira).

### 9. Herança
- `● NOVO` pelo log, histórico do prompt, correção do Kepler, duplicata com confiança baixa, "Lume sugere" (decisões 9 a 13).
- Um teste por item.

### 10. Fechar
- `CONTRACTS.md`, `AGENTS.md`, `ARCHITECTURE.md`, `DESIGN.md`, `fase-6.md` e a situação neste arquivo.
- `ARCHITECTURE.md` e `fase-7.md` têm alterações suas ainda sem commit (fase 8): só as minhas linhas entram no commit.
- `Scripts/test.sh`, revisão do app inteiro contra as fases 1 a 6 com o `spec-reviewer` e o roteiro do teste manual.

## Roteiro do teste manual

Fica para o fim de todas as fases, como você decidiu. Reúne o que as etapas deixaram sem conferir: o que depende do app empacotado, do Helper de verdade, de uma permissão do macOS ou de um ajuste do seu Mac.

Com o app empacotado (`Scripts/build-app.sh`, que encerra o app e o Helper deste pacote antes de montar), o Helper de verdade, o WhatsApp conectado e a chave da Anthropic.

**Orçamento e economia**

1. Em Modelos, ponha no Proxima um limite baixo de tokens por dia (ex.: 1.000) e mande duas mensagens de um contato escutado. O Proxima entra em eclipse com "SEM ORÇAMENTO", o cabeçalho diz "1 SEM ORÇAMENTO" e o log mostra o motivo. Suba o limite: ele volta sozinho, e o log ganha a entrada do que ficou sem decisão.
2. Mande uma figurinha e um emoji solto: as duas aparecem no log como ignoradas, com "SEM MODELO" no lugar do nome do modelo, e o consumo em Modelos não muda.
3. Abra a configuração do Proxima: a coluna da prévia não chama o modelo sozinha (o consumo em Modelos não muda ao abrir a tela nem ao editar uma regra). "Atualizar prévia" chama.
4. No Fluxo, ponha "Só tarefas com prazo" em Proxima → Kepler e mande um pedido sem prazo: o Kepler aparece no log como ignorada, "SEM MODELO".

**Barra de menus e painel de comando**

5. Feche a janela: o app sai do Dock e continua na barra de menus, com a estrela do Lume e o número de pedidos. O painel tem Lume, Agentes e Aguardando você. "Abrir Órbita" traz a janela de volta; "Encerrar" encerra o app e o Helper segue.
6. Com outro app na frente (o Safari, por exemplo), aperte ⌥Espaço: o painel abre por cima. Digite "kepler": aparecem os comandos do Kepler. ↑ ↓ escolhem, Enter executa, Esc fecha, e clicar fora também fecha.
7. No painel, escreva uma frase que não é comando ("avise quando chegar pedido urgente") e aperte Enter: a janela abre no Lançar, com a frase como primeira mensagem ao Lume.
8. Na janela, ⌘K abre a mesma lista. "Ligar WhatsApp a …" cria a ligação e abre o Fluxo com ela selecionada.

**Notificações**

9. Com o Kepler em Sugerir, provoque um pedido (duas tarefas parecidas, para ele pedir para mesclar). Na primeira vez o macOS pergunta se o Órbita pode notificar. Com outro app na frente, chega a faixa com Aprovar e Recusar. Aprovar pela faixa tem o mesmo efeito do botão do app: a tarefa muda e o pedido sai de "Aguardando você", da barra de menus e da Central de Notificações.
10. Com o Órbita na frente, um pedido novo vai só para a Central, sem faixa.
11. Um alerta urgente (o Draugr, ou outro agente que emita alerta) notifica com som; clicar abre o log na decisão. Um alerta de nível "atenção" só aparece no log.

**Teclado, VoiceOver e movimento**

12. No Órbitas, com o teclado físico: Tab leva da barra do Lume ao grafo (aparece a linha "TECLADO · …"), setas escolhem o planeta, Enter leva ao inspetor, Esc volta, Espaço pausa e retoma.
13. No Fluxo: setas, L + Enter liga, T percorre as trajetórias, ⌫ remove e ⌘Z desfaz.
14. Ligue "Navegação por teclado" (Ajustes › Teclado) e percorra com Tab: Tarefas, Log de decisões, Modelos, Aguardando você e a configuração do Proxima. Todo botão, menu e interruptor precisa ser alcançado. Desligue depois, se era como estava.
15. Ligue o VoiceOver (⌘F5): ele lê cada planeta com o estado ("Proxima, em órbita…", "…, orçamento esgotado, volta à meia-noite"), cada linha do log como uma frase e, no Fluxo, oferece a ação "Ligar a …".
16. Ligue Reduzir movimento (Ajustes › Acessibilidade › Tela): as órbitas param, os feixes param, "◌ gerando prompt…" fica parado e a conversa do Lançar não rola animada.

**Transcrição e ditado**

17. Na configuração do Proxima, em Privacidade, ligue "Transcrever áudios". **É o item em aberto da etapa 0:** o macOS precisa perguntar se o Órbita pode usar o reconhecimento de fala, e quem pergunta é o Helper. Se o pedido não aparecer, ou o toggle voltar com um motivo, me diga qual: a alternativa (transcrever no app, só com ele aberto) precisa da sua decisão.
18. De um contato escutado, mande uma nota de voz curta: a decisão aparece no log com o texto "[áudio] …". Depois uma longa, com pausas (o texto vem inteiro?), e uma de mais de 10 minutos (fica sem texto e é ignorada sem modelo). A pasta `~/Library/Application Support/Orbita/audio` fica vazia depois de cada uma.
19. De um contato que não é escutado, mande uma nota de voz: nada é baixado nem transcrito.
20. Clique no microfone da barra do Lume: o macOS pede o microfone e o reconhecimento de fala para o app. Fale: o texto aparece no campo, com "● OUVINDO" ao lado. Outro clique para. Repita no Lançar e no painel ⌥Espaço. Com um campo ouvindo, clicar no microfone de outro passa a escuta para ele. Deixe ligado: ele desliga sozinho em 60 s.

**Herança**

21. Lance um agente pelo Lançar: ele aparece com "● NOVO". Encerre o app (⌘Q) e abra de novo: o selo continua. Depois da primeira decisão dele, some.
22. Em Tarefas, abra uma tarefa de código com prompt e edite o prompt duas vezes. Clique em "editável · v3": o menu lista "Restaurar v2 · hoje HH:MM" e "Restaurar v1 · …". Restaure a v1: o texto volta, a versão vira v4 e o consumo em Modelos não muda. Depois escreva algo no editor e, sem sair do campo, restaure a v2: o que você escreveu fica guardado como v5 e o texto da v2 volta como v6.
23. No log, abra uma decisão em que o Kepler pôs uma tarefa num projeto: só há "Projeto errado" e "Estava certo". Escolha "Projeto errado" e escreva o motivo; o menu "Projeto certo" não lista o projeto em que a tarefa está. Escolha o projeto: aparece "Lume propõe uma regra nova" (esta é a única chamada ao modelo: o consumo do Kepler em Modelos sobe uma chamada). Mude o motivo: nada é pedido, e aparece o botão "Propor regra com o motivo", que pede outra. Aplique: em Tarefas a tarefa já está no projeto certo, e a regra aparece no manifesto do Kepler.
24. Mande dois pedidos iguais em seguida, para o Kepler descartar o segundo como duplicata: a tarefa some. No log, nessa decisão, "Não era duplicata" e aplicar: a tarefa volta, com o trecho da mensagem e quem pediu. Se o Kepler tiver marcado confiança baixa, a tarefa nem chega a sumir e a decisão traz "Possível duplicata, mantida por confiança baixa."
25. Abra uma decisão do Galileo: só "Estava certo", com a linha que manda ao "Gerar de novo" da tarefa.
26. "Lume sugere" aparece na configuração de um agente que não escuta alguém que está num projeto e com quem você conversou nos últimos 7 dias ("… e vocês conversaram esta semana. Escutar também?"). Com dois agentes no WhatsApp isso acontece sozinho (a pessoa entrou no projeto pela configuração de um e o outro não a escuta); com um só, quem você desliga descansa 7 dias, então veja pela demonstração: `Scripts/run.sh -- --demo --screen=config:proxima`. "Agora não" tira o cartão, e ele continua fora ao reabrir a tela. "Escutar …" liga o toggle da pessoa e o rodapé pede para salvar.
27. Depois de instalar esta versão, abra Modelos: o Proxima e o Kepler estão no Haiku 5.5, com o esforço que tinham, e a Hypatia continua no Sonnet 5.5. Quem você já tinha trocado de modelo à mão fica como estava. Para voltar um deles ao Sonnet, é o menu de modelo do agente. Nos primeiros dias, confira no log se o Proxima no Haiku decide como antes; se cair a qualidade, a correção de sempre ("Estava errado") e a troca de modelo continuam à mão.
28. Em Modelos, o limite do Lume mostra 30 chamadas por minuto (se você já tinha mudado, mostra o seu). Teste no histórico de um rascunho com 20 mensagens termina sem a espera de um minuto.
29. Resumo agendado com atraso de entrega: com a Hypatia (ou outro agente por agenda) escutando alguém, desligue o Wi-Fi do Mac, peça à pessoa uma mensagem, espere passar o horário de um resumo (ele diz "Nada novo desde o último resumo."), religue o Wi-Fi e espere a mensagem chegar. O resumo seguinte traz essa mensagem, com a hora em que foi enviada.

Para ver cada tela sem Helper e sem gastar a chave: `Scripts/run.sh -- --demo` (e `--demo=orcamento`, `--demo=previa`, `--demo=organiza`, `--demo=cheio`).

## Riscos

- **Esforço baixo decidindo pior.** É uma troca de custo por qualidade. O padrão é o recomendado para classificação; o menu de esforço por agente e a correção pelo log são a saída se o Proxima passar a errar.
- **Sem `<formato>`, o modelo vê o schema só pela API.** A resposta continua presa ao schema, mas o texto dos prompts precisa dizer o que cada campo significa. Conferido no teste no histórico do roteiro manual.
- **Mínimo do cache.** O prefixo precisa de 512 tokens nos três modelos do catálogo. Abaixo disso a marca é ignorada sem erro e sem custo: a resposta diz, e o consumo mostra.
- **Atalho em disputa.** Outros apps usam ⌥Espaço. Se o registro falhar, o painel continua abrindo pela barra de menus e o app avisa.
- **Permissões com assinatura ad hoc.** Fala, microfone e notificações são concedidas ao binário: cada `build-app.sh` pode pedir de novo.
- **Speech num LaunchAgent.** É a etapa 0 da transcrição: se o Helper não conseguir a permissão, a alternativa (transcrever no app, só com ele aberto) muda o comportamento e precisa da sua decisão. **Continua em aberto depois da etapa 8**: o pt-BR local e o Ogg Opus foram provados, o pedido de permissão para o Helper não (ver "O que não foi conferido na etapa 8").
- **Dois itens na barra de menus** até a fase 7: o anel do Orbita antigo e a estrela deste.
- **Tamanho da fase.** São seis itens de escopo, a herança de quatro fases e a economia de tokens. As etapas 1 a 3 (custo) vêm primeiro e valem sozinhas.
