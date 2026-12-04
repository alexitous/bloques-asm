# Bloques ASM

Un clon de Minecraft escrito **a mano en ensamblador de WebAssembly** (formato de texto `.wat`).

▶ **Jugar:** https://alexitous.github.io/bloques-asm/

Todo el juego está en [`src/game.wat`](src/game.wat), unas 1000 líneas de instrucciones wasm escritas a mano:

- **Mundo**: isla de 128×128×64 rodeada de océano, con colinas, montañas de piedra, playas y árboles
- **Física**: gravedad, salto, auto‑salto en escalones, nadar y colisiones contra los vóxeles
- **Bloques**: romper y poner 9 tipos (hierba, tierra, piedra, tronco, hojas, arena, tablas, ladrillo y cristal)
- **Texturas** de 16×16 generadas por código al arrancar
- **Trazador de rayos de vóxeles** (DDA de Amanatides‑Woo) píxel a píxel:
  - sombras del sol, con un segundo rayo por píxel
  - oclusión ambiental suave por esquina, como la "iluminación suave" de Minecraft
  - agua con olas, reflejos, refracción y fresnel
  - hojas y cristal con transparencia por texel
  - cielo con sol, halo, nubes cúbicas que se mueven y niebla
- Seno y coseno propios (polinomio de Taylor), porque wasm no trae trigonometría

`main.js` solo lee los controles, reparte las filas de la imagen entre varios Web Workers (cada uno con su copia del wasm) y ajusta la resolución según lo que tarda cada fotograma.

## Controles

- **PC:** clic para capturar el ratón, WASD para moverse, espacio para saltar, clic izquierdo rompe, clic derecho pone, 1‑9 o la rueda eligen bloque, N crea un mundo nuevo
- **Móvil:** joystick a la izquierda, arrastra en la derecha para mirar, ⛏ rompe, ▣ pone y ⤒ salta

## Compilar y probar

```sh
./build.sh                    # wat2wasm src/game.wat -o game.wasm (paquete wabt)
npm i && node tools/shot.mjs  # prueba en Chromium headless y guarda capturas en shots/
```
