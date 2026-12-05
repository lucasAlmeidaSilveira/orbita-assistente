# Design das telas

Dois formatos de cada desenho, com o mesmo conteúdo:

| Pasta | O que é | Use para |
| --- | --- | --- |
| `*.png` | Imagem da tela (1440 pt de largura, @2x) | Entender a composição de uma vez e comparar com a tela construída |
| `standalone/*.html` | Versão que abre em qualquer navegador, feita à mão com os tokens | Abrir, inspecionar valores e tirar capturas para comparar |

| Desenho | Imagem | Standalone |
| --- | --- | --- |
| Empresa: conversa de equipe com proposta, Demandas e ficha do agente | `empresa.png` | `standalone/empresa.html` |
| Barra de menus: limites do plano do Claude Code | `limites.png` | `standalone/limites.html` |

O standalone é a fonte dos valores. O desenho da empresa carrega Inter, Space Grotesk e JetBrains Mono do Google Fonts; o dos limites usa a Space Grotesk e a JetBrains Mono embutidas em `Sources/OrbitaDesign/Fonts`. No app, o texto corrido usa SF Pro (ver `../DESIGN.md`).

O app construído se afastou do desenho em alguns pontos, listados em `../DESIGN.md` ("Diferenças do desenho"). Na dúvida entre o desenho e o `DESIGN.md`, vale o `DESIGN.md`, que descreve o app como ele é.

Ao mexer numa tela: confira com uma captura do app de debug (`.build/debug/Orbita --demo --still --snapshot=<arquivo.png> --screen=<tela>`) e compare com a imagem.

Os desenhos das telas que saíram do app (Órbitas, Fluxo, Lançar, configuração do planeta, log de decisões, Tarefas e Fontes) estão no histórico do git, antes da etapa de limpeza da empresa.
