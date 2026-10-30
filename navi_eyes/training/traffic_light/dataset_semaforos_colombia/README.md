# Dataset de semáforos colombianos

3.397 recortes **reales** de semáforos colombianos, en 6 clases. No hay imágenes editadas.

```
dataset_semaforos_colombia/
├── entrenamiento/   rojo/ (581)  amarillo/ (257)  verde/ (454)  apagado/ (431)  peatonal_rojo/ (375)  peatonal_verde/ (310)
├── prueba/          rojo/ (247)  amarillo/ (102)  verde/ (214)  apagado/ (169)  peatonal_rojo/ (148)  peatonal_verde/ (109)
└── metadatos.csv
```

| Clase | Qué es |
|---|---|
| `rojo`, `amarillo`, `verde` | Semáforo vehicular con esa luz encendida |
| `apagado` | Semáforo sin luz visible: apagado, de lado o de espaldas |
| `peatonal_rojo` | Semáforo peatonal con el muñeco quieto encendido |
| `peatonal_verde` | Semáforo peatonal con el muñeco caminando encendido |

- **Origen:** fotos de calle de [Mapillary](https://www.mapillary.com), licencia [CC BY-SA 4.0](https://creativecommons.org/licenses/by-sa/4.0/). Ciudades: Medellín (1.104), Cali (996), Bogotá (594), Barranquilla (464), Cartagena (188), Pereira, Bucaramanga y Manizales.
- **Recorte:** la caja del semáforo que detecta Mapillary, ampliada un 15 % por lado.
- **Etiquetas:** cada recorte se revisó a mano. Se excluyeron los que tenían rojo y amarillo encendidos a la vez (fase de "prepárese"), las flechas sueltas, los de bicicleta y los ilegibles. 14 fotos dudosas se sacaron a `dataset_semaforos_colombia_excluidas/` tras una revisión con validación cruzada.
- **Separación:** por esquina (~70 m). Una misma esquina nunca aparece en entrenamiento y en prueba a la vez. Como máximo 6 fotos por esquina y clase en las ampliaciones, para que un semáforo fotografiado muchas veces no domine.
- **`metadatos.csv`:** para cada archivo, su conjunto, clase, ciudad, esquina, coordenadas, fecha, **autor y URL de la foto en Mapillary** (necesarios para dar crédito según la licencia).

Las clases no tienen exactamente la misma cantidad: el amarillo es escaso en las fotos de calle porque esa luz dura solo unos segundos por ciclo.
