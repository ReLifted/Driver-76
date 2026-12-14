# Driver '76 — Port nativo para PC (Windows x64)

Port nativo para Windows x64 de **Driver '76** (edición europea `ULES-00740` v1.01 de PSP) mediante recompilación estática AOT a C++20 con [PSPRecomp](https://github.com/batatinhafcbatatinha-pixel/PSPRecomp) y renderizado DirectX 12.

> Este repositorio **no incluye** la ISO ni ningún archivo con derechos de autor del juego. Debes aportar tu propia copia legal de PSP.

## Estado actual

- Verificación SHA-256 de la imagen `ULES-00740` v1.01 y extracción segura de los 15 archivos del disco y del índice de `ALL.PSP` (2.638 recursos, 52 vídeos PMF y 161 pistas ATRAC3).
- Arranque nativo en Windows x64 con DirectX 12, selección automática de español y tarjeta de memoria virtual (`SAVEDATA/`) con guardado y carga de perfiles.
- Reproducción nativa de vídeos PSMF/PMF y decodificación de pistas de música y voces ATRAC3 mediante FFmpeg.
- Despacho del gestor de interrupción VBlank (`#0`) y presentación de fotogramas 3D en partida por hardware en DirectX 12.
- Soporte para resoluciones hasta 4K / escritorio, mandos (SDL3 y XInput) y teclado/ratón.

## Requisitos

- Windows 10/11 de 64 bits con GPU compatible con DirectX 12.
- Visual Studio 2022/Build Tools con el conjunto de herramientas de C++ para x64, CMake y Ninja.
- Python 3.10+ y Git en el `PATH`.
- Tu copia en formato ISO de **Driver '76 (Europe)** (`ULES-00740` v1.01).

## Compilación y ejecución

1. Copia tu ISO en la carpeta local `game-files/` (excluida de Git).
2. Ejecuta la compilación completa:
   ```cmd
   build.cmd
   ```
3. Inicia el juego:
   ```cmd
   run.cmd
   ```
   Puedes indicar el nombre de perfil que se enviará al teclado virtual de PSP al crear una partida:
   ```cmd
   run.cmd --profile-name "Piloto"
   ```

## Controles de PC (teclado, ratón y mando)

### Teclado y ratón
- `W`: **Acelerar** en coche (doble toque: nitro) / avanzar a pie
- `S`: **Frenar / Marcha atrás** en coche / retroceder a pie (mantén `Mayús Izq.` o `Alt Izq.` a pie para retroceder sin girar la cámara)
- `A` / `D`: **Girar izquierda / derecha** y moverse lateralmente
- `Espacio`: **Freno de mano** (`O`)
- `F` o `E`: **Subir / bajar del vehículo** (`/_\`)
- `Clic izquierdo`: **Disparar** (`R`)
- `Clic derecho`: **Apuntar / Fijar objetivo** (`L`)
- `Clic central` o `C`: **Mirar atrás**
- `V`: **Thrill Cam / Cámara lenta**
- `H`: **Claxon**
- `Q` / `X` o `Rueda del ratón`: **Cambiar objetivo, arma o canción**
- `R`: **Recargar** / Cargar o crear perfil en el menú (`[]`)
- `Flechas`: **Navegar menús** (cruceta)
- `Enter`: **Aceptar / Confirmar** en menús (`X`)
- `Retroceso` (Backspace): **Atrás / Cancelar** en menús (`O`)
- `Esc`: **Pausa / Saltar escenas** (`Start`)
- `M` o `Tab`: **Mapa** (`Select`)

### Mando (Xbox, PlayStation y genéricos vía SDL3 / XInput)
- Stick izquierdo: dirección y movimiento
- `RT` / `A` (`X`): **Acelerar**
- `LT` / `X` (`[]`): **Frenar / Marcha atrás**
- `B` (`O`): **Freno de mano**
- `Y` (`/_\`): **Subir / bajar del vehículo**
- `RB` / `LB`: **Disparar** / **Apuntar y fijar objetivo**
- Cruceta, `Start` y `Select`/`Back`: menús, pausa y mapa

## Configuración gráfica (4K, pantalla completa, filtrado)

Tras la primera compilación se genera `build/native/bin/PSPNative.ini` (conservado entre compilaciones). Por defecto utiliza la resolución nativa del escritorio tanto para salida como para renderizado 3D (`ResolutionMode=Desktop`, `InternalResolutionMode=Desktop`, `Fullscreen=true`).

En ese archivo puedes ajustar `InternalResolutionMode`, `MSAA`, `SMAA`, `AnisotropicFiltering`, `UpscaleFilter` (`Bilinear`, `FSR`, `DLSS`), `VSync` y `Volume`.

## Pruebas automatizadas

```cmd
python -m unittest discover -s tests
python driver76.py smoke --test-profile
python driver76.py smoke --test-gameplay
```

Las pruebas sin ventana usan una carpeta temporal aislada para no tocar tus partidas guardadas.
