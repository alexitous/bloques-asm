// Anfitrión mínimo: carga game.wasm, le pasa la entrada y copia su framebuffer al canvas.
// Toda la lógica del juego y el render están en src/game.wat.
const qs = new URLSearchParams(location.search);
const mobile = matchMedia('(pointer: coarse)').matches || qs.has('touch');
if (mobile) document.body.classList.add('mobile');

const cvs = document.getElementById('c');
const ctx = cvs.getContext('2d');
const hud = document.getElementById('hud');
const help = document.getElementById('help');

const bytes = await (await fetch('game.wasm')).arrayBuffer();
const { instance } = await WebAssembly.instantiate(bytes, {});
const ex = instance.exports;

const H = +qs.get('h') || (mobile ? 150 : 180);
let W = 320, img;
function fit() {
  W = Math.max(160, Math.min(400, Math.round(H * innerWidth / innerHeight)));
  ex.resize(W, H);
  cvs.width = W; cvs.height = H;
  img = new ImageData(new Uint8ClampedArray(ex.memory.buffer, ex.fb(), W * H * 4), W, H);
}
let seed = +qs.get('seed') || (Math.random() * 1e9) | 0;
ex.init(seed, W, H);
fit();
addEventListener('resize', fit);

// --- barra de bloques
const NAMES = ['Hierba', 'Tierra', 'Piedra', 'Tronco', 'Hojas', 'Arena', 'Tablas', 'Ladrillo'];
const COLORS = ['#6aaa40', '#86603f', '#808080', '#685233', '#3f962c', '#ded2a5', '#b8945e', '#a0483a'];
let sel = 1;
const bar = document.getElementById('bar');
COLORS.forEach((c, i) => {
  const d = document.createElement('div');
  d.style.background = c; d.title = NAMES[i];
  d.innerHTML = `<span>${i + 1}</span>`;
  d.addEventListener('pointerdown', (e) => { e.stopPropagation(); setSel(i + 1); });
  bar.appendChild(d);
});
function setSel(n) { sel = ((n - 1 + 8) % 8) + 1; [...bar.children].forEach((d, i) => d.classList.toggle('on', i + 1 === sel)); }
setSel(1);

// --- entrada
const keys = new Set();
let ldx = 0, ldy = 0, act = 0, jumpBtn = false, joy = [0, 0];
addEventListener('keydown', (e) => {
  keys.add(e.code);
  if (e.code.startsWith('Digit')) { const n = +e.code.slice(5); if (n >= 1 && n <= 8) setSel(n); }
  if (e.code === 'KeyN') newWorld();
});
addEventListener('keyup', (e) => keys.delete(e.code));
addEventListener('blur', () => keys.clear());

if (!mobile) {
  help.addEventListener('click', () => cvs.requestPointerLock());
  cvs.addEventListener('click', () => { if (document.pointerLockElement !== cvs) cvs.requestPointerLock(); });
  document.addEventListener('pointerlockchange', () => { help.style.display = document.pointerLockElement === cvs ? 'none' : 'flex'; });
  addEventListener('mousemove', (e) => { if (document.pointerLockElement === cvs) { ldx += e.movementX; ldy += e.movementY; } });
  cvs.addEventListener('mousedown', (e) => { if (document.pointerLockElement === cvs) act = e.button === 2 ? 2 : e.button === 0 ? 1 : act; });
  cvs.addEventListener('contextmenu', (e) => e.preventDefault());
  addEventListener('wheel', (e) => setSel(sel + Math.sign(e.deltaY)));
} else {
  help.addEventListener('pointerdown', () => { help.style.display = 'none'; document.documentElement.requestFullscreen?.().catch(() => {}); });
  const stick = document.getElementById('stick'), knob = document.getElementById('knob');
  let stickId = null, lookId = null, lx = 0, ly = 0;
  const center = () => { const r = stick.getBoundingClientRect(); return [r.left + r.width / 2, r.top + r.height / 2]; };
  const moveStick = (t) => {
    const [cx, cy] = center();
    let dx = t.clientX - cx, dy = t.clientY - cy;
    const m = Math.hypot(dx, dy), R = 50;
    if (m > R) { dx *= R / m; dy *= R / m; }
    knob.style.transform = `translate(${dx}px,${dy}px)`;
    joy = [dx / R, -dy / R];
  };
  addEventListener('touchstart', (e) => {
    for (const t of e.changedTouches) {
      if (t.target.closest('.btn, #bar, #new')) continue;
      if (t.clientX < innerWidth * 0.4 && stickId === null) { stickId = t.identifier; moveStick(t); }
      else if (lookId === null) { lookId = t.identifier; lx = t.clientX; ly = t.clientY; }
    }
  }, { passive: false });
  addEventListener('touchmove', (e) => {
    e.preventDefault();
    for (const t of e.changedTouches) {
      if (t.identifier === stickId) moveStick(t);
      if (t.identifier === lookId) { ldx += (t.clientX - lx) * 1.3; ldy += (t.clientY - ly) * 1.3; lx = t.clientX; ly = t.clientY; }
    }
  }, { passive: false });
  const end = (e) => {
    for (const t of e.changedTouches) {
      if (t.identifier === stickId) { stickId = null; joy = [0, 0]; knob.style.transform = ''; }
      if (t.identifier === lookId) lookId = null;
    }
  };
  addEventListener('touchend', end); addEventListener('touchcancel', end);
  const hold = (id, fn) => {
    const el = document.getElementById(id); let iv;
    el.addEventListener('pointerdown', (e) => { e.stopPropagation(); fn(true); iv = setInterval(() => fn(true, true), 280); });
    const up = () => { clearInterval(iv); fn(false); };
    el.addEventListener('pointerup', up); el.addEventListener('pointercancel', up); el.addEventListener('pointerleave', up);
  };
  hold('bJump', (d) => { jumpBtn = d; });
  hold('bBreak', (d) => { if (d) act = 1; });
  hold('bPlace', (d, rep) => { if (d && !rep) act = 2; });
}

function newWorld() { seed = (Math.random() * 1e9) | 0; ex.init(seed, W, H); }
document.getElementById('new').addEventListener('click', (e) => { e.stopPropagation(); newWorld(); });

function input() {
  const k = (...c) => c.some((x) => keys.has(x));
  let mx = (k('KeyD', 'ArrowRight') ? 1 : 0) - (k('KeyA', 'ArrowLeft') ? 1 : 0) + joy[0];
  let mz = (k('KeyW', 'ArrowUp') ? 1 : 0) - (k('KeyS', 'ArrowDown') ? 1 : 0) + joy[1];
  const m = Math.hypot(mx, mz); if (m > 1) { mx /= m; mz /= m; }
  return [mx, mz, (k('Space') || jumpBtn) ? 1 : 0];
}

// --- bucle
let last = performance.now(), fpsT = 0, fpsN = 0, fps = 0, cost = 0;
function frame(dt, inp, a = act) {
  const t0 = performance.now();
  ex.frame(dt, inp[0], inp[1], inp[2], ldx, ldy, a, sel);
  ldx = ldy = 0; act = 0;
  ctx.putImageData(img, 0, 0);
  cost = cost * 0.9 + (performance.now() - t0) * 0.1;
}
function tick(now) {
  const dt = (now - last) / 1000; last = now;
  frame(dt, input());
  fpsN++; fpsT += dt;
  if (fpsT > 0.5) { fps = Math.round(fpsN / fpsT); fpsN = 0; fpsT = 0; }
  hud.textContent = `${fps} fps · ${W}×${H} · wasm ${cost.toFixed(1)} ms · x${ex.px.value.toFixed(0)} y${ex.py.value.toFixed(0)} z${ex.pz.value.toFixed(0)}`;
  requestAnimationFrame(tick);
}

// API para pruebas automáticas (?capture desactiva el bucle)
window.lab = {
  ex,
  step(n = 1, inp = {}) {
    for (let i = 0; i < n; i++) frame(1 / 30, [inp.mx || 0, inp.mz || 0, inp.jump ? 1 : 0], i === 0 ? (inp.act || 0) : 0);
    return this.state();
  },
  look(dx, dy) { ldx += dx; ldy += dy; },
  sel: setSel,
  state: () => ({ p: [ex.px.value, ex.py.value, ex.pz.value], ground: ex.ground.value, tgt: ex.tgt.value,
    t: [ex.tx.value, ex.ty.value, ex.tz.value], W, H }),
  ready: true,
};
if (qs.has('capture')) help.style.display = 'none';
else requestAnimationFrame(tick);
