# Avisos y narración automática (F5)

En **Explorar entorno**, Ethan habla solo, sin que la persona pregunte. Hace dos
cosas:

1. **Narración continua** de lo que hay delante
   ([scene_narrator.dart](../lib/services/hazard/scene_narrator.dart)).
2. **Avisos de peligro** en el camino, con vibración
   ([hazard_alerts.dart](../lib/services/hazard/hazard_alerts.dart)).

## Narración continua

> «Al frente: escritorio y computador portátil. A tu izquierda: silla. A tu
> derecha: puerta.»

- **Objetos de YOLO** confirmados por el tracker, incluidos los pequeños (un
  portátil o un celular ayudan a orientarse), después de los más relevantes.
- **Muebles y referencias de SegFormer** en toda la imagen: escritorio, mesa,
  armario, mueble, cómoda, estante, estantería, mesón, puerta, ventana,
  escaleras, postes, árboles, caneca y calzada. Solo si aparecen en **dos
  observaciones seguidas**. La pared solo se nombra al frente y si domina la
  vista.
- **Corrección de nombres:** si YOLO dice «refrigerador» pero SegFormer ve un
  armario o mueble en esa zona, se nombra armario.
- Habla cuando la escena cambia, con al menos 4 s entre frases. Si nada
  cambia, lo repite cada 15 s.
- Como mucho 3 elementos por lado y 7 en total, para que sea breve.
- No interrumpe a Ethan mientras habla o escucha a la persona. Los avisos de
  peligro, en cambio, sí interrumpen.
- Con la escena vacía calla: **nunca dice que el camino está libre**.

## Avisos de peligro

| Qué | Cómo se detecta | Frase |
|---|---|---|
| Persona, vehículo, silla, banco, perro… | YOLO + F4 `danger` (cerca y en el corredor) | «Cuidado, persona al frente, muy cerca.» / «Cuidado, automóvil acercándose a tu izquierda.» |
| Escaleras, escalón, escalera mecánica | SegFormer (`stairs`, `stairway`, `step`, `escalator`) ≥ 20 % de la banda | «Atención, posible escalón o escalera al frente, muy cerca.» |
| Poste, columna, poste de luz, árbol, letrero, caneca, caja, barril, planta | SegFormer ≥ 8 % de la banda | «Cuidado, poste al frente, muy cerca.» |
| Calzada en el camino | SegFormer (`road`) ≥ 35 % de la banda | «Atención, calzada al frente. Puede haber un borde de andén.» |
| Escritorio, mesa, armario, mueble, cómoda, estante, mesón en el camino | SegFormer ≥ 8 % de la banda | «Cuidado, escritorio al frente.» |
| Pared o mueble que llena la vista, sin suelo visible (a menos de ~2 m) | SegFormer: ≥ 70 % del tercio central y ≤ 5 % de suelo, en 2 observaciones | «Cuidado, armario muy cerca al frente. Detente.» |
| La cámara no ve nada: tapada, pegada a algo o sin luz | Brillo medio ≤ 28 y contraste ≤ 10 durante 0,8 s | «Cuidado, la cámara no ve nada. Puede estar tapada o tienes algo pegado al frente. Detente y retrocede un paso.» |

- **Zona vigilada:** las clases de SegFormer cuentan solo en las bandas
  **cercana o media** del corredor de marcha, y en **dos observaciones
  distintas seguidas** (~4 s) para evitar falsos avisos. «Muy cerca» significa
  que está en la banda cercana.
- **Prioridad,** un aviso por vez: cámara tapada (sin esperar la pausa entre
  avisos), superficie encima, objeto, escaleras, obstáculo, calzada. Con la
  cámara a oscuras no se emite ningún otro aviso ni narración, porque no son
  fiables.
- **Sin repeticiones:** el mismo objeto no se repite antes de 8 s; el mismo
  obstáculo del entorno, antes de 10 s; las escaleras, antes de 20 s; la
  calzada, antes de 30 s. Entre dos avisos pasan al menos 3 s.
- **Vibración:** fuerte con un objeto y media con lo demás.
- **Pantalla:** el último aviso aparece en la tarjeta «Último aviso».

Las clases de obstáculo de SegFormer van solo en el mapa de etiquetas
(`segmentationObstacleClasses`). El resumen de 11 clases y la fusión de 308
entradas no cambian.

## Durante la navegación

Al iniciar una ruta en **Navegar a un destino**, la cámara se activa dentro de
la pantalla de navegación (`CameraPreviewScreen(embedded: true)`), con los
mismos avisos y la misma narración que en Explorar entorno.

- La primera indicación añade: «Lleva el teléfono a la altura del pecho,
  mirando al frente: te avisaré de obstáculos en el camino.»
- **Indicaciones de ruta:** suenan con normalidad. La narración espera a que
  Ethan termine de hablar y va más espaciada (6 s mínimo; repite cada 30 s si
  la escena no cambia) para dejar sitio a las indicaciones.
- **Avisos de peligro:** interrumpen lo que se esté diciendo. Si cortan una
  indicación dicha hace menos de 8 s, esa indicación **se repite** al
  terminar el aviso.
- **Mapa:** oculto mientras la cámara está activa (ahorra batería y la persona
  no lo necesita). El botón «Mostrar mapa (para acompañantes)» lo muestra.
- **Órdenes de voz:** «silencia los avisos» o «activa los avisos» controlan
  la cámara; «silencia las indicaciones» o «activa la voz», la ruta. Son
  independientes. «Qué hay frente a mí» da el resumen de la cámara.

## Control

- **Por voz:** «silencia los avisos» calla la narración y los avisos; «activa
  los avisos» los reanuda.
- **En pantalla:** el botón «Avisos y descripción automática».
- **Por defecto:** activados cada vez que se abre Explorar entorno.
- «Qué hay frente a mí» sigue dando el resumen completo cuando se pide.

## Limitaciones

- **Huecos:** ningún modelo de la app los reconoce. Que Ethan calle no significa
  que no haya peligro: es una ayuda complementaria al bastón o al perro guía.
- **Bordillos:** solo se intuyen cuando aparece calzada en el camino.
- **Escaleras y postes:** dependen de que SegFormer los segmente. Puede fallar
  con poca luz, con ángulos raros o con el teléfono apuntando al suelo o al
  cielo.
- **Umbrales:** heurísticos, **sin calibrar**. Se ajustarán con las sesiones del
  modo investigación ([F4_VALIDATION_PROTOCOL.md](F4_VALIDATION_PROTOCOL.md)).
