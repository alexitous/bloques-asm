# Bloques ASM

Un clon de Minecraft escrito **a mano en ensamblador de WebAssembly** (formato de texto `.wat`).

▶ **Jugar:** https://alexitous.github.io/bloques-asm/

Todo el juego está en [`src/game.wat`](src/game.wat), unas 640 líneas de instrucciones wasm:

- generación del mundo (128×128×64) con ruido de valor, colinas, playas de arena y árboles
- física del jugador: gravedad, salto, auto‑salto en escalones y colisiones AABB contra los vóxeles
- romper y poner 8 tipos de bloque, con un raycast desde la mirilla
- render por **raycasting de vóxeles** (DDA de Amanatides‑Woo) píxel a píxel, texturas procedurales de 16×16, sombreado por cara, niebla, cielo en degradado, contorno del bloque apuntado y mirilla
- seno y coseno propios (polinomio de Taylor), porque wasm no trae trigonometría

`main.js` solo lee el teclado, el ratón o la pantalla táctil, llama a `frame()` y copia el framebuffer al `<canvas>`.

## Controles

- **PC:** clic para capturar el ratón, WASD para moverse, espacio para saltar, clic izquierdo rompe, clic derecho pone, 1‑8 o la rueda eligen bloque, N crea un mundo nuevo
- **Móvil:** joystick a la izquierda, arrastra en la derecha para mirar, ⛏ rompe, ▣ pone y ⤒ salta

## Compilar y probar

```sh
./build.sh                    # wat2wasm src/game.wat -o game.wasm (paquete wabt)
npm i && node tools/shot.mjs  # prueba en Chromium headless y guarda capturas en shots/
```
