---
paths:
  - "Sources/OrbitaDesign/**"
  - "Sources/Orbita/**"
---
# Regras de interface

- Siga `docs/DESIGN.md` à risca: cores, fontes e tamanhos vêm dos tokens, nunca valores soltos.
- Antes de criar ou mudar uma tela, leia a parte dela em `docs/DESIGN.md` e o desenho em `docs/design/` (o standalone tem os valores).
- Ao terminar, confira com uma captura do app de debug (`.build/debug/Orbita --demo --still --snapshot=<arquivo.png> --screen=<tela>`) e liste as diferenças.
- Todo estado tem texto além da cor (ex.: "◐ PEDE VOCÊ"). Os textos de estado saem de `CompanyPresentation`.
- Respeite `accessibilityReduceMotion`: com ele ligado, nada anima.
- Controles são Views reais (foco de teclado, VoiceOver), com `accessibilityLabel` nos botões só de ícone.
- Toda View nova ganha uma prévia com dados fictícios para cada estado. Use `PreviewProvider`: a macro `#Preview` não compila só com as Command Line Tools.
- Animação em ciclo nunca em `repeatForever` do SwiftUI nem em `TimelineView(.animation)`: esses redesenham a cada quadro e gastam CPU com o app parado.
- A tela não chama o modelo por abrir, digitar ou buscar: só o envio de uma mensagem e o clique num botão que diz isso.
