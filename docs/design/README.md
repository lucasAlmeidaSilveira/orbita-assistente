# Design das telas

Três formatos de cada tela, todos com o mesmo conteúdo:

| Pasta | O que é | Use para |
| --- | --- | --- |
| `*.png` | Imagem da tela (1440 pt de largura, @2x) | Entender a composição de uma vez e comparar com a tela construída |
| `standalone/*.html` | Versão que abre em qualquer navegador | Abrir, inspecionar e tirar capturas para comparar |
| `source/*.dc.html` | Fonte original do canvas (depende do runtime do canvas) | Referência de valores exatos; não abre sozinha |

| Tela | Imagem | Standalone | Fonte |
| --- | --- | --- | --- |
| Sistema · Órbitas | `orbital.png` | `standalone/orbital.html` | `source/Orbital.dc.html` |
| Sistema · Fluxo (a tela saiu; o inspetor da trajetória e o arraste de ligar foram para o Órbitas) | `fluxo.png` | `standalone/fluxo.html` | `source/Fluxo.dc.html` |
| Lançar · 1 Descrever | `lancar-1.png` | `standalone/lancar-1.html` | `source/Lancar1.dc.html` |
| Lançar · 2 Ajustar | `lancar-2.png` | `standalone/lancar-2.html` | `source/Lancar2.dc.html` |
| Lançar · 3 Em órbita | `lancar-3.png` | `standalone/lancar-3.html` | `source/Lancar3.dc.html` |
| Configuração do Proxima | `proxima.png` (página inteira) | `standalone/proxima.html` | `source/Proxima.dc.html` |
| Log de decisões | `log.png` | `standalone/log.html` | `source/Log.dc.html` |
| Tarefas | `tarefa.png` | `standalone/tarefa.html` | `source/Tarefa.dc.html` |
| Barra de menus · limites do Claude Code (fase 7) | `limites.png` | `standalone/limites.html` | — (feito à mão com os tokens; o standalone é a fonte) |
| Fontes (fase 7) | `fontes.png` | `standalone/fontes.html` | — (feito à mão com os tokens; o standalone é a fonte) |
| Empresa: conversa de equipe, Demandas e ficha do agente (desenho em `../EMPRESA.md`) | `empresa.png` | `standalone/empresa.html` | — (feito à mão com os tokens; o standalone é a fonte) |

As fontes (Inter, Space Grotesk, JetBrains Mono) carregam do Google Fonts no standalone (os dois da fase 7 usam a Space Grotesk e a JetBrains Mono embutidas em `Sources/OrbitaDesign/Fonts` e o SF Pro do sistema); no app, o texto corrido usa SF Pro (ver `DESIGN.md`).

Ao construir uma tela: leia a imagem, use o `.dc.html` para os valores e, ao terminar, compare uma captura da tela SwiftUI com a imagem.
