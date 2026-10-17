# Ciclo de vida de cámara

## Causa de la carrera

La implementación anterior invalidaba una inicialización mediante un contador,
pero no serializaba `initialize`, `suspend`, `resume` y `close`. El controlador
se guardaba en `_controller` únicamente después de completar
`CameraController.initialize()`. Si Android notificaba `inactive/resumed` durante
ese `await`, `suspend()` no encontraba el controlador provisional para cerrarlo
y `resume()` podía crear otro. El primer controlador terminaba después y se
desmontaba mientras el segundo configuraba superficies, condición coherente con
`Surface setup failed: Some Surfaces are invalid` y recargas de la vista.

El cierre tampoco esperaba el `Future` del frame activo. Por ello una inferencia
podía finalizar después de detener el stream o de abandonar la superficie.

## Política implementada

- Un único worker serializa todas las transiciones.
- `initialize` y `resume` son idempotentes.
- Un contador de generación invalida inicializaciones, frames y resultados de
  sesiones anteriores.
- Al detener: se rechazan frames nuevos, se detiene el stream, se espera el
  frame/inferencia activo y finalmente se libera el controlador.
- Los errores desactivan el deseo de ejecución y quedan estables hasta un
  reintento explícito del usuario.
- `close` es idempotente y la pantalla bloquea actualizaciones tardías.

## Preview, ImageAnalysis e ImageCapture

Esta pantalla consume `CameraPreview` y `startImageStream`, equivalentes a
preview y análisis. No existe ninguna llamada a `takePicture` ni un consumidor
de captura fotográfica. La API pública de `CameraController` usada por el
proyecto no configura un caso de uso ImageCapture independiente que pueda
retirarse selectivamente; por ello no se eliminó ni alteró funcionalidad del
plugin. La corrección se limita a impedir sesiones y superficies superpuestas.
