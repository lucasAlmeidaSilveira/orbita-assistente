---
paths:
  - "Sources/OrbitaDesign/**"
  - "Sources/Orbita/**"
---
# Regras de interface

- Siga `docs/DESIGN.md` à risca: cores, fontes e tamanhos vêm dos tokens, nunca valores soltos.
- Antes de criar uma tela, leia a imagem em `docs/design/` e use o `.dc.html` em `docs/design/source/` para os valores exatos (cores, espaçamentos, raios).
- Ao terminar uma tela, compare uma captura dela com a imagem correspondente e liste as diferenças.
- Todo estado de agente tem texto além da cor (ex.: "◐ PEDE VOCÊ"). A exceção é o planeta em órbita no Órbitas, que mostra só o nome: é o normal, e a legenda diz o que é.
- Respeite `accessibilityReduceMotion`: sem órbitas girando nem feixes animados quando ligado.
- Planetas e controles são Views reais (foco de teclado, VoiceOver), mesmo sobre um `Canvas`.
- Toda View nova ganha uma prévia com dados fictícios para cada estado. Use `PreviewProvider`: a macro `#Preview` não compila só com as Command Line Tools.
- Animação em ciclo (girar, pulsar, correr) vai em camada do Core Animation (`SkyLayer`), nunca em `repeatForever` do SwiftUI nem em `TimelineView(.animation)`: esses redesenham a cada quadro e gastam CPU com o app parado.
