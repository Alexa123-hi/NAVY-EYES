# Avisos y narración automática (F5)

En **Explorar entorno**, Mark habla solo, sin que la persona pregunte. Hace dos
cosas:

1. **Narración continua** de lo que hay delante
   ([scene_narrator.dart](../lib/services/hazard/scene_narrator.dart)).
2. **Avisos de peligro** en el camino, con vibración
   ([hazard_alerts.dart](../lib/services/hazard/hazard_alerts.dart)).

## Narración continua

> «Al frente: persona cerca. A tu izquierda: 2 sillas. A tu derecha: perro.»

- Solo objetos **confirmados** por el tracker (vistos en varios fotogramas).
- Omite objetos pequeños (tazas, celulares…) que no afectan a la marcha.
- Habla cuando la escena cambia, con al menos 4 s entre frases. Si nada
  cambia, lo repite cada 15 s.
- Como mucho 4 grupos por frase, para que sea breve.
- No interrumpe a Mark mientras habla o escucha a la persona. Los avisos de
  peligro, en cambio, sí interrumpen.
- Con la escena vacía calla: **nunca dice que el camino está libre**.

## Avisos de peligro

| Qué | Cómo se detecta | Frase |
|---|---|---|
| Persona, vehículo, silla, banco, perro… | YOLO + F4 `danger` (cerca y en el corredor) | «Cuidado, persona al frente, muy cerca.» / «Cuidado, automóvil acercándose a tu izquierda.» |
| Escaleras, escalón, escalera mecánica | SegFormer (`stairs`, `stairway`, `step`, `escalator`) ≥ 20 % de la banda | «Atención, posible escalón o escalera al frente, muy cerca.» |
| Poste, columna, poste de luz, árbol, letrero, caneca, caja, barril, planta | SegFormer ≥ 8 % de la banda | «Cuidado, poste al frente, muy cerca.» |
| Calzada en el camino | SegFormer (`road`) ≥ 35 % de la banda | «Atención, calzada al frente. Puede haber un borde de andén.» |

- **Zona vigilada:** las clases de SegFormer cuentan solo en las bandas
  **cercana o media** del corredor de marcha, y en **dos observaciones
  distintas seguidas** (~4 s) para evitar falsos avisos. «Muy cerca» significa
  que está en la banda cercana.
- **Prioridad,** un aviso por vez: objeto, escaleras, obstáculo, calzada.
- **Sin repeticiones:** el mismo objeto no se repite antes de 8 s; el mismo
  obstáculo del entorno, antes de 10 s; las escaleras, antes de 20 s; la
  calzada, antes de 30 s. Entre dos avisos pasan al menos 3 s.
- **Vibración:** fuerte con un objeto y media con lo demás.
- **Pantalla:** el último aviso aparece en la tarjeta «Último aviso».

Las clases de obstáculo de SegFormer van solo en el mapa de etiquetas
(`segmentationObstacleClasses`). El resumen de 11 clases y la fusión de 308
entradas no cambian.

## Control

- **Por voz:** «silencia los avisos» calla la narración y los avisos; «activa
  los avisos» los reanuda.
- **En pantalla:** el botón «Avisos y descripción automática».
- **Por defecto:** activados cada vez que se abre Explorar entorno.
- «Qué hay frente a mí» sigue dando el resumen completo cuando se pide.

## Limitaciones

- **Huecos:** ningún modelo de la app los reconoce. Que Mark calle no significa
  que no haya peligro: es una ayuda complementaria al bastón o al perro guía.
- **Bordillos:** solo se intuyen cuando aparece calzada en el camino.
- **Escaleras y postes:** dependen de que SegFormer los segmente. Puede fallar
  con poca luz, con ángulos raros o con el teléfono apuntando al suelo o al
  cielo.
- **Umbrales:** heurísticos, **sin calibrar**. Se ajustarán con las sesiones del
  modo investigación ([F4_VALIDATION_PROTOCOL.md](F4_VALIDATION_PROTOCOL.md)).
