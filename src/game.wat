;; ============================================================================
;;  BLOQUES ASM: un clon de Minecraft escrito a mano en WebAssembly (texto).
;;  Aquí está todo el juego: generación del mundo, física, colisiones, romper
;;  y poner bloques, texturas procedurales y el render (raycasting de vóxeles
;;  por DDA, píxel a píxel). El JS solo lee la entrada y copia el framebuffer
;;  a un <canvas>.
;;
;;  Memoria:
;;    256    tabla de colores: 16 bytes por bloque (4 colores RGBA)
;;    4096   framebuffer RGBA (máx. 400x225)
;;    393216 mundo 128 (x) * 128 (z) * 64 (y), 1 byte por bloque
;;           índice = x + z*128 + y*16384
;;  Bloques: 0 aire, 1 hierba, 2 tierra, 3 piedra, 4 tronco, 5 hojas,
;;           6 arena, 7 tablas, 8 ladrillo
;; ============================================================================
(module
  (memory (export "memory") 24)

  (global $FB i32 (i32.const 4096))
  (global $WORLD i32 (i32.const 393216))
  (global $TAB i32 (i32.const 256))
  (global $MAXD f32 (f32.const 44))
  (global $TANF f32 (f32.const 0.7))          ;; tan(fov/2), unos 70 grados

  (global $W (export "W") (mut i32) (i32.const 320))
  (global $H (export "H") (mut i32) (i32.const 180))
  (global $seed (mut i32) (i32.const 1))

  ;; jugador (pies)
  (global $px (export "px") (mut f32) (f32.const 64))
  (global $py (export "py") (mut f32) (f32.const 40))
  (global $pz (export "pz") (mut f32) (f32.const 64))
  (global $vy (mut f32) (f32.const 0))
  (global $yaw (export "yaw") (mut f32) (f32.const 0))
  (global $pitch (export "pitch") (mut f32) (f32.const 0))
  (global $ground (export "ground") (mut i32) (i32.const 0))
  (global $acc (mut f32) (f32.const 0))
  (global $syaw (mut f32) (f32.const 0))
  (global $cyaw (mut f32) (f32.const 1))

  ;; cámara: ojo, delante, derecha, arriba
  (global $ex (mut f32) (f32.const 0)) (global $ey (mut f32) (f32.const 0)) (global $ez (mut f32) (f32.const 0))
  (global $fx (mut f32) (f32.const 0)) (global $fy (mut f32) (f32.const 0)) (global $fz (mut f32) (f32.const 1))
  (global $rx (mut f32) (f32.const -1)) (global $rz (mut f32) (f32.const 0))
  (global $ux (mut f32) (f32.const 0)) (global $uy (mut f32) (f32.const 1)) (global $uz (mut f32) (f32.const 0))

  ;; resultado del último trace
  (global $hx (mut i32) (i32.const 0)) (global $hy (mut i32) (i32.const 0)) (global $hz (mut i32) (i32.const 0))
  (global $hside (mut i32) (i32.const 0)) (global $hstep (mut i32) (i32.const 0))
  (global $ht (mut f32) (f32.const 0))

  ;; bloque apuntado (t) y celda donde se pondría uno nuevo (q)
  (global $tgt (export "tgt") (mut i32) (i32.const 0))
  (global $tx (export "tx") (mut i32) (i32.const 0))
  (global $ty (export "ty") (mut i32) (i32.const 0))
  (global $tz (export "tz") (mut i32) (i32.const 0))
  (global $qx (mut i32) (i32.const 0)) (global $qy (mut i32) (i32.const 0)) (global $qz (mut i32) (i32.const 0))

  ;; colores: por bloque c1 c2 (ruido) c3 c4 (variante), bytes R G B A
  (data (i32.const 256)
    "\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00"   ;; 0 aire
    "\86\60\43\ff\6e\4e\36\ff\6a\aa\40\ff\54\8c\32\ff"   ;; 1 hierba (tierra | césped)
    "\86\60\43\ff\6e\4e\36\ff\86\60\43\ff\6e\4e\36\ff"   ;; 2 tierra
    "\80\80\80\ff\68\68\68\ff\91\91\91\ff\5a\5a\5a\ff"   ;; 3 piedra
    "\68\52\33\ff\4e\3d\25\ff\b0\8e\58\ff\8c\6e\42\ff"   ;; 4 tronco (corteza | anillos)
    "\40\96\2c\ff\2c\6e\1e\ff\19\46\14\ff\19\46\14\ff"   ;; 5 hojas
    "\de\d2\a5\ff\cc\c0\94\ff\de\d2\a5\ff\cc\c0\94\ff"   ;; 6 arena
    "\b8\94\5e\ff\a0\80\50\ff\6e\56\34\ff\6e\56\34\ff"   ;; 7 tablas
    "\a0\48\3a\ff\88\3a\2e\ff\c4\bc\b0\ff\c4\bc\b0\ff")  ;; 8 ladrillo

  ;; ------------------------------------------------------------------ mundo
  (func $get (export "get") (param $x i32) (param $y i32) (param $z i32) (result i32)
    (if (i32.lt_s (local.get $y) (i32.const 0)) (then (return (i32.const 3))))
    (if (i32.or (i32.ge_s (local.get $y) (i32.const 64))
          (i32.or (i32.ge_u (local.get $x) (i32.const 128)) (i32.ge_u (local.get $z) (i32.const 128))))
      (then (return (i32.const 0))))
    (i32.load8_u (i32.add (global.get $WORLD)
      (i32.add (local.get $x)
        (i32.add (i32.shl (local.get $z) (i32.const 7)) (i32.shl (local.get $y) (i32.const 14)))))))

  (func $set (export "set") (param $x i32) (param $y i32) (param $z i32) (param $b i32)
    (if (i32.or (i32.ge_u (local.get $y) (i32.const 64))
          (i32.or (i32.ge_u (local.get $x) (i32.const 128)) (i32.ge_u (local.get $z) (i32.const 128))))
      (then (return)))
    (i32.store8 (i32.add (global.get $WORLD)
      (i32.add (local.get $x)
        (i32.add (i32.shl (local.get $z) (i32.const 7)) (i32.shl (local.get $y) (i32.const 14)))))
      (local.get $b)))

  ;; sólido para la física: fuera del mundo en horizontal = pared invisible
  (func $solid (param $x i32) (param $y i32) (param $z i32) (result i32)
    (if (i32.or (i32.ge_u (local.get $x) (i32.const 128)) (i32.ge_u (local.get $z) (i32.const 128)))
      (then (return (i32.const 1))))
    (i32.ne (call $get (local.get $x) (local.get $y) (local.get $z)) (i32.const 0)))

  ;; ----------------------------------------------------------- matemáticas
  (func $hash (param $x i32) (param $z i32) (param $s i32) (result i32)
    (local $h i32)
    (local.set $h (i32.add
      (i32.add (i32.mul (local.get $x) (i32.const 374761393)) (i32.mul (local.get $z) (i32.const 668265263)))
      (i32.mul (local.get $s) (i32.const 1442695041))))
    (local.set $h (i32.mul (i32.xor (local.get $h) (i32.shr_u (local.get $h) (i32.const 13)))
                           (i32.const 1274126177)))
    (i32.xor (local.get $h) (i32.shr_u (local.get $h) (i32.const 16))))

  ;; aleatorio en [0,1)
  (func $rnd (param $x i32) (param $z i32) (param $s i32) (result f32)
    (f32.mul (f32.convert_i32_u (i32.and (call $hash (local.get $x) (local.get $z) (local.get $s)) (i32.const 65535)))
             (f32.const 0.0000152587890625)))

  (func $lerp (param $a f32) (param $b f32) (param $t f32) (result f32)
    (f32.add (local.get $a) (f32.mul (f32.sub (local.get $b) (local.get $a)) (local.get $t))))

  (func $ifloor (param $v f32) (result i32)
    (i32.trunc_f32_s (f32.floor (local.get $v))))

  (func $clamp (param $v f32) (param $lo f32) (param $hi f32) (result f32)
    (f32.min (f32.max (local.get $v) (local.get $lo)) (local.get $hi)))

  ;; ruido de valor 2D con interpolación suave
  (func $noise (param $x f32) (param $z f32) (param $cell f32) (param $s i32) (result f32)
    (local $gx f32) (local $gz f32) (local $ix i32) (local $iz i32) (local $tx f32) (local $tz f32)
    (local.set $gx (f32.div (local.get $x) (local.get $cell)))
    (local.set $gz (f32.div (local.get $z) (local.get $cell)))
    (local.set $ix (call $ifloor (local.get $gx)))
    (local.set $iz (call $ifloor (local.get $gz)))
    (local.set $tx (f32.sub (local.get $gx) (f32.floor (local.get $gx))))
    (local.set $tz (f32.sub (local.get $gz) (f32.floor (local.get $gz))))
    (local.set $tx (f32.mul (f32.mul (local.get $tx) (local.get $tx))
                            (f32.sub (f32.const 3) (f32.mul (f32.const 2) (local.get $tx)))))
    (local.set $tz (f32.mul (f32.mul (local.get $tz) (local.get $tz))
                            (f32.sub (f32.const 3) (f32.mul (f32.const 2) (local.get $tz)))))
    (call $lerp
      (call $lerp (call $rnd (local.get $ix) (local.get $iz) (local.get $s))
                  (call $rnd (i32.add (local.get $ix) (i32.const 1)) (local.get $iz) (local.get $s))
                  (local.get $tx))
      (call $lerp (call $rnd (local.get $ix) (i32.add (local.get $iz) (i32.const 1)) (local.get $s))
                  (call $rnd (i32.add (local.get $ix) (i32.const 1)) (i32.add (local.get $iz) (i32.const 1)) (local.get $s))
                  (local.get $tx))
      (local.get $tz)))

  ;; seno: reducción a [-pi/2, pi/2] y polinomio de Taylor de grado 9
  (func $sin (param $x f32) (result f32)
    (local $x2 f32)
    (local.set $x (f32.sub (local.get $x)
      (f32.mul (f32.const 6.2831853) (f32.nearest (f32.mul (local.get $x) (f32.const 0.15915494))))))
    (if (f32.gt (local.get $x) (f32.const 1.5707963))
      (then (local.set $x (f32.sub (f32.const 3.1415927) (local.get $x)))))
    (if (f32.lt (local.get $x) (f32.const -1.5707963))
      (then (local.set $x (f32.sub (f32.const -3.1415927) (local.get $x)))))
    (local.set $x2 (f32.mul (local.get $x) (local.get $x)))
    (f32.mul (local.get $x)
      (f32.add (f32.const 1)
        (f32.mul (local.get $x2)
          (f32.add (f32.const -0.16666667)
            (f32.mul (local.get $x2)
              (f32.add (f32.const 0.008333333)
                (f32.mul (local.get $x2)
                  (f32.add (f32.const -0.0001984127)
                    (f32.mul (local.get $x2) (f32.const 0.0000027557319)))))))))))

  (func $cos (param $x f32) (result f32)
    (call $sin (f32.add (local.get $x) (f32.const 1.5707963))))

  ;; ------------------------------------------------------- generar mundo
  (func $top (param $x i32) (param $z i32) (result i32)
    (local $y i32)
    (local.set $y (i32.const 63))
    (block $done
      (loop $l
        (br_if $done (i32.lt_s (local.get $y) (i32.const 0)))
        (br_if $done (call $get (local.get $x) (local.get $y) (local.get $z)))
        (local.set $y (i32.sub (local.get $y) (i32.const 1)))
        (br $l)))
    (local.get $y))

  (func $tree (param $x i32) (param $z i32)
    (local $h i32) (local $th i32) (local $dy i32) (local $dx i32) (local $dz i32) (local $r i32) (local $i i32)
    (local.set $h (call $top (local.get $x) (local.get $z)))
    (if (i32.ne (call $get (local.get $x) (local.get $h) (local.get $z)) (i32.const 1)) (then (return)))
    (local.set $th (i32.add (i32.const 4)
      (i32.and (call $hash (local.get $x) (local.get $z) (i32.add (global.get $seed) (i32.const 3))) (i32.const 1))))
    ;; copa
    (local.set $dy (i32.sub (local.get $th) (i32.const 2)))
    (block $ydone (loop $yl
      (br_if $ydone (i32.gt_s (local.get $dy) (i32.add (local.get $th) (i32.const 1))))
      (local.set $r (select (i32.const 1) (i32.const 2) (i32.ge_s (local.get $dy) (local.get $th))))
      (local.set $dx (i32.sub (i32.const 0) (local.get $r)))
      (block $xdone (loop $xl
        (br_if $xdone (i32.gt_s (local.get $dx) (local.get $r)))
        (local.set $dz (i32.sub (i32.const 0) (local.get $r)))
        (block $zdone (loop $zl
          (br_if $zdone (i32.gt_s (local.get $dz) (local.get $r)))
          ;; esquinas: a veces sí, a veces no (y nunca en la punta)
          (if (i32.eqz (i32.and
                (i32.and (i32.eq (i32.mul (local.get $dx) (local.get $dx)) (i32.mul (local.get $r) (local.get $r)))
                         (i32.eq (i32.mul (local.get $dz) (local.get $dz)) (i32.mul (local.get $r) (local.get $r))))
                (i32.or (i32.eq (local.get $r) (i32.const 1))
                        (i32.and (call $hash (i32.add (local.get $x) (local.get $dx)) (i32.add (local.get $z) (local.get $dz))
                                             (i32.add (local.get $dy) (global.get $seed))) (i32.const 1)))))
            (then
              (local.set $i (i32.add (local.get $h) (local.get $dy)))
              (if (i32.eqz (call $get (i32.add (local.get $x) (local.get $dx)) (local.get $i) (i32.add (local.get $z) (local.get $dz))))
                (then (call $set (i32.add (local.get $x) (local.get $dx)) (local.get $i)
                                 (i32.add (local.get $z) (local.get $dz)) (i32.const 5))))))
          (local.set $dz (i32.add (local.get $dz) (i32.const 1)))
          (br $zl)))
        (local.set $dx (i32.add (local.get $dx) (i32.const 1)))
        (br $xl)))
      (local.set $dy (i32.add (local.get $dy) (i32.const 1)))
      (br $yl)))
    ;; tronco
    (local.set $i (i32.const 1))
    (block $tdone (loop $tl
      (br_if $tdone (i32.gt_s (local.get $i) (local.get $th)))
      (call $set (local.get $x) (i32.add (local.get $h) (local.get $i)) (local.get $z) (i32.const 4))
      (local.set $i (i32.add (local.get $i) (i32.const 1)))
      (br $tl))))

  (func $gen
    (local $x i32) (local $z i32) (local $y i32) (local $h i32) (local $b i32)
    (memory.fill (global.get $WORLD) (i32.const 0) (i32.const 1048576))
    (local.set $x (i32.const 0))
    (block $xdone (loop $xl
      (br_if $xdone (i32.ge_s (local.get $x) (i32.const 128)))
      (local.set $z (i32.const 0))
      (block $zdone (loop $zl
        (br_if $zdone (i32.ge_s (local.get $z) (i32.const 128)))
        ;; altura = colinas grandes + detalle
        (local.set $h (i32.trunc_f32_s (f32.add (f32.const 13)
          (f32.add
            (f32.mul (call $noise (f32.convert_i32_s (local.get $x)) (f32.convert_i32_s (local.get $z))
                                  (f32.const 40) (global.get $seed)) (f32.const 26))
            (f32.mul (call $noise (f32.convert_i32_s (local.get $x)) (f32.convert_i32_s (local.get $z))
                                  (f32.const 11) (i32.add (global.get $seed) (i32.const 1))) (f32.const 7))))))
        (local.set $y (i32.const 0))
        (block $ydone (loop $yl
          (br_if $ydone (i32.gt_s (local.get $y) (local.get $h)))
          (local.set $b
            (select (i32.const 3)
              (select (i32.const 6)
                (select (i32.const 1) (i32.const 2) (i32.eq (local.get $y) (local.get $h)))
                (i32.le_s (local.get $h) (i32.const 20)))
              (i32.lt_s (local.get $y) (i32.sub (local.get $h) (i32.const 3)))))
          (call $set (local.get $x) (local.get $y) (local.get $z) (local.get $b))
          (local.set $y (i32.add (local.get $y) (i32.const 1)))
          (br $yl)))
        (local.set $z (i32.add (local.get $z) (i32.const 1)))
        (br $zl)))
      (local.set $x (i32.add (local.get $x) (i32.const 1)))
      (br $xl)))
    ;; árboles
    (local.set $x (i32.const 3))
    (block $x2done (loop $x2l
      (br_if $x2done (i32.gt_s (local.get $x) (i32.const 124)))
      (local.set $z (i32.const 3))
      (block $z2done (loop $z2l
        (br_if $z2done (i32.gt_s (local.get $z) (i32.const 124)))
        (if (f32.lt (call $rnd (local.get $x) (local.get $z) (i32.add (global.get $seed) (i32.const 9))) (f32.const 0.012))
          (then (call $tree (local.get $x) (local.get $z))))
        (local.set $z (i32.add (local.get $z) (i32.const 1)))
        (br $z2l)))
      (local.set $x (i32.add (local.get $x) (i32.const 1)))
      (br $x2l))))

  ;; ---------------------------------------------------------------- física
  (func $collide (export "collide") (param $x f32) (param $y f32) (param $z f32) (result i32)
    (local $x0 i32) (local $x1 i32) (local $y0 i32) (local $y1 i32) (local $z0 i32) (local $z1 i32)
    (local $i i32) (local $j i32) (local $k i32)
    (local.set $x0 (call $ifloor (f32.sub (local.get $x) (f32.const 0.3))))
    (local.set $x1 (call $ifloor (f32.add (local.get $x) (f32.const 0.3))))
    (local.set $y0 (call $ifloor (local.get $y)))
    (local.set $y1 (call $ifloor (f32.add (local.get $y) (f32.const 1.79))))
    (local.set $z0 (call $ifloor (f32.sub (local.get $z) (f32.const 0.3))))
    (local.set $z1 (call $ifloor (f32.add (local.get $z) (f32.const 0.3))))
    (local.set $i (local.get $x0))
    (block $idone (loop $il
      (br_if $idone (i32.gt_s (local.get $i) (local.get $x1)))
      (local.set $j (local.get $y0))
      (block $jdone (loop $jl
        (br_if $jdone (i32.gt_s (local.get $j) (local.get $y1)))
        (local.set $k (local.get $z0))
        (block $kdone (loop $kl
          (br_if $kdone (i32.gt_s (local.get $k) (local.get $z1)))
          (if (call $solid (local.get $i) (local.get $j) (local.get $k)) (then (return (i32.const 1))))
          (local.set $k (i32.add (local.get $k) (i32.const 1)))
          (br $kl)))
        (local.set $j (i32.add (local.get $j) (i32.const 1)))
        (br $jl)))
      (local.set $i (i32.add (local.get $i) (i32.const 1)))
      (br $il)))
    (i32.const 0))

  ;; un paso fijo de física. mx = lateral, mz = adelante (-1..1)
  (func $step (param $dt f32) (param $mx f32) (param $mz f32) (param $jump i32)
    (local $vx f32) (local $vz f32) (local $n f32) (local $blocked i32)
    (local.set $vx (f32.mul (f32.sub (f32.mul (global.get $syaw) (local.get $mz)) (f32.mul (global.get $cyaw) (local.get $mx)))
                            (f32.const 4.4)))
    (local.set $vz (f32.mul (f32.add (f32.mul (global.get $cyaw) (local.get $mz)) (f32.mul (global.get $syaw) (local.get $mx)))
                            (f32.const 4.4)))
    (local.set $n (f32.add (global.get $px) (f32.mul (local.get $vx) (local.get $dt))))
    (if (call $collide (local.get $n) (global.get $py) (global.get $pz))
      (then (local.set $blocked (i32.const 1)))
      (else (global.set $px (local.get $n))))
    (local.set $n (f32.add (global.get $pz) (f32.mul (local.get $vz) (local.get $dt))))
    (if (call $collide (global.get $px) (global.get $py) (local.get $n))
      (then (local.set $blocked (i32.const 1)))
      (else (global.set $pz (local.get $n))))
    ;; salto (y auto-salto al chocar con un escalón)
    (if (i32.and (global.get $ground) (i32.or (local.get $jump) (local.get $blocked)))
      (then (global.set $vy (f32.const 8.2)) (global.set $ground (i32.const 0))))
    (global.set $vy (f32.max (f32.sub (global.get $vy) (f32.mul (f32.const 26) (local.get $dt))) (f32.const -45)))
    (local.set $n (f32.add (global.get $py) (f32.mul (global.get $vy) (local.get $dt))))
    (if (call $collide (global.get $px) (local.get $n) (global.get $pz))
      (then
        (if (f32.lt (global.get $vy) (f32.const 0))
          (then
            (global.set $ground (i32.const 1))
            (local.set $n (f32.add (f32.floor (local.get $n)) (f32.const 1)))
            (if (i32.eqz (call $collide (global.get $px) (local.get $n) (global.get $pz)))
              (then (global.set $py (local.get $n))))))
        (global.set $vy (f32.const 0)))
      (else
        (global.set $py (local.get $n))
        (global.set $ground (i32.const 0)))))

  ;; ------------------------------------------------------------- raycasting
  ;; DDA por la rejilla (Amanatides & Woo). Devuelve el bloque tocado o 0.
  (func $trace (param $ox f32) (param $oy f32) (param $oz f32)
               (param $dx f32) (param $dy f32) (param $dz f32) (param $maxd f32) (result i32)
    (local $ix i32) (local $iy i32) (local $iz i32) (local $sx i32) (local $sy i32) (local $sz i32)
    (local $tdx f32) (local $tdy f32) (local $tdz f32) (local $tmx f32) (local $tmy f32) (local $tmz f32)
    (local $t f32) (local $side i32) (local $b i32)
    (local.set $ix (call $ifloor (local.get $ox)))
    (local.set $iy (call $ifloor (local.get $oy)))
    (local.set $iz (call $ifloor (local.get $oz)))
    ;; eje X
    (if (f32.gt (local.get $dx) (f32.const 0))
      (then (local.set $sx (i32.const 1))
            (local.set $tdx (f32.div (f32.const 1) (local.get $dx)))
            (local.set $tmx (f32.mul (f32.sub (f32.convert_i32_s (i32.add (local.get $ix) (i32.const 1))) (local.get $ox)) (local.get $tdx))))
      (else (if (f32.lt (local.get $dx) (f32.const 0))
        (then (local.set $sx (i32.const -1))
              (local.set $tdx (f32.div (f32.const -1) (local.get $dx)))
              (local.set $tmx (f32.mul (f32.sub (local.get $ox) (f32.convert_i32_s (local.get $ix))) (local.get $tdx))))
        (else (local.set $tdx (f32.const 1e30)) (local.set $tmx (f32.const 1e30))))))
    ;; eje Y
    (if (f32.gt (local.get $dy) (f32.const 0))
      (then (local.set $sy (i32.const 1))
            (local.set $tdy (f32.div (f32.const 1) (local.get $dy)))
            (local.set $tmy (f32.mul (f32.sub (f32.convert_i32_s (i32.add (local.get $iy) (i32.const 1))) (local.get $oy)) (local.get $tdy))))
      (else (if (f32.lt (local.get $dy) (f32.const 0))
        (then (local.set $sy (i32.const -1))
              (local.set $tdy (f32.div (f32.const -1) (local.get $dy)))
              (local.set $tmy (f32.mul (f32.sub (local.get $oy) (f32.convert_i32_s (local.get $iy))) (local.get $tdy))))
        (else (local.set $tdy (f32.const 1e30)) (local.set $tmy (f32.const 1e30))))))
    ;; eje Z
    (if (f32.gt (local.get $dz) (f32.const 0))
      (then (local.set $sz (i32.const 1))
            (local.set $tdz (f32.div (f32.const 1) (local.get $dz)))
            (local.set $tmz (f32.mul (f32.sub (f32.convert_i32_s (i32.add (local.get $iz) (i32.const 1))) (local.get $oz)) (local.get $tdz))))
      (else (if (f32.lt (local.get $dz) (f32.const 0))
        (then (local.set $sz (i32.const -1))
              (local.set $tdz (f32.div (f32.const -1) (local.get $dz)))
              (local.set $tmz (f32.mul (f32.sub (local.get $oz) (f32.convert_i32_s (local.get $iz))) (local.get $tdz))))
        (else (local.set $tdz (f32.const 1e30)) (local.set $tmz (f32.const 1e30))))))
    (loop $l
      (if (i32.and (f32.lt (local.get $tmx) (local.get $tmy)) (f32.lt (local.get $tmx) (local.get $tmz)))
        (then (local.set $ix (i32.add (local.get $ix) (local.get $sx)))
              (local.set $t (local.get $tmx))
              (local.set $tmx (f32.add (local.get $tmx) (local.get $tdx)))
              (local.set $side (i32.const 0)))
        (else (if (f32.lt (local.get $tmy) (local.get $tmz))
          (then (local.set $iy (i32.add (local.get $iy) (local.get $sy)))
                (local.set $t (local.get $tmy))
                (local.set $tmy (f32.add (local.get $tmy) (local.get $tdy)))
                (local.set $side (i32.const 1)))
          (else (local.set $iz (i32.add (local.get $iz) (local.get $sz)))
                (local.set $t (local.get $tmz))
                (local.set $tmz (f32.add (local.get $tmz) (local.get $tdz)))
                (local.set $side (i32.const 2))))))
      (if (f32.gt (local.get $t) (local.get $maxd)) (then (return (i32.const 0))))
      ;; por encima del mundo y subiendo: cielo
      (if (i32.and (i32.ge_s (local.get $iy) (i32.const 64)) (i32.ge_s (local.get $sy) (i32.const 0)))
        (then (return (i32.const 0))))
      (local.set $b (call $get (local.get $ix) (local.get $iy) (local.get $iz)))
      (if (local.get $b)
        (then
          (global.set $hx (local.get $ix)) (global.set $hy (local.get $iy)) (global.set $hz (local.get $iz))
          (global.set $hside (local.get $side)) (global.set $ht (local.get $t))
          (global.set $hstep (select (local.get $sx)
                               (select (local.get $sy) (local.get $sz) (i32.eq (local.get $side) (i32.const 1)))
                               (i32.eqz (local.get $side))))
          (return (local.get $b))))
      (br $l))
    (i32.const 0))

  ;; ------------------------------------------------------------- texturas
  (func $pick2 (param $addr i32) (param $n i32) (result i32)
    (i32.load (select (i32.add (local.get $addr) (i32.const 4)) (local.get $addr)
                      (i32.ge_u (local.get $n) (i32.const 140)))))

  (func $iabs (param $v i32) (result i32)
    (select (local.get $v) (i32.sub (i32.const 0) (local.get $v)) (i32.ge_s (local.get $v) (i32.const 0))))

  ;; color del texel (tu,tv) de 16x16. face: 0 arriba, 1 abajo, 2 lado
  (func $texel (param $b i32) (param $face i32) (param $tu i32) (param $tv i32) (result i32)
    (local $n i32) (local $base i32) (local $d i32)
    (local.set $n (i32.and (call $hash (local.get $tu) (local.get $tv) (local.get $b)) (i32.const 255)))
    (local.set $base (i32.add (global.get $TAB) (i32.shl (local.get $b) (i32.const 4))))
    ;; hierba: césped arriba y una franja irregular en el lateral
    (if (i32.eq (local.get $b) (i32.const 1)) (then
      (if (i32.or (i32.eqz (local.get $face))
                  (i32.and (i32.eq (local.get $face) (i32.const 2))
                           (i32.lt_s (local.get $tv) (i32.add (i32.const 3) (i32.and (local.get $n) (i32.const 1))))))
        (then (return (call $pick2 (i32.add (local.get $base) (i32.const 8)) (local.get $n)))))))
    ;; tronco: anillos arriba/abajo, corteza a rayas en los lados
    (if (i32.eq (local.get $b) (i32.const 4)) (then
      (if (i32.lt_u (local.get $face) (i32.const 2)) (then
        (local.set $d (call $iabs (i32.sub (i32.shl (local.get $tu) (i32.const 1)) (i32.const 15))))
        (local.set $n (call $iabs (i32.sub (i32.shl (local.get $tv) (i32.const 1)) (i32.const 15))))
        (local.set $d (i32.shr_u (select (local.get $d) (local.get $n) (i32.gt_s (local.get $d) (local.get $n))) (i32.const 1)))
        (if (i32.eq (local.get $d) (i32.const 7)) (then (return (i32.load (i32.add (local.get $base) (i32.const 4))))))
        (return (i32.load (i32.add (local.get $base)
          (i32.add (i32.const 8) (i32.shl (i32.and (local.get $d) (i32.const 1)) (i32.const 2))))))))
      (return (i32.load (select (i32.add (local.get $base) (i32.const 4)) (local.get $base)
        (i32.eqz (i32.and (i32.add (i32.mul (local.get $tu) (i32.const 7)) (i32.shr_u (local.get $n) (i32.const 7)))
                          (i32.const 3))))))))
    ;; hojas: huecos oscuros
    (if (i32.eq (local.get $b) (i32.const 5)) (then
      (if (i32.gt_u (local.get $n) (i32.const 185))
        (then (return (i32.load (i32.add (local.get $base) (i32.const 8))))))))
    ;; tablas: juntas horizontales cada 4 y verticales escalonadas
    (if (i32.eq (local.get $b) (i32.const 7)) (then
      (if (i32.or (i32.eq (i32.and (local.get $tv) (i32.const 3)) (i32.const 3))
                  (i32.eqz (i32.and (i32.add (local.get $tu) (i32.mul (i32.shr_u (local.get $tv) (i32.const 2)) (i32.const 5)))
                                    (i32.const 15))))
        (then (return (i32.load (i32.add (local.get $base) (i32.const 8))))))))
    ;; ladrillo: mortero
    (if (i32.eq (local.get $b) (i32.const 8)) (then
      (if (i32.or (i32.eq (i32.and (local.get $tv) (i32.const 3)) (i32.const 3))
                  (i32.eq (i32.and (i32.add (local.get $tu)
                                            (i32.shl (i32.and (i32.shr_u (local.get $tv) (i32.const 2)) (i32.const 1)) (i32.const 2)))
                                   (i32.const 7))
                          (i32.const 7)))
        (then (return (i32.load (i32.add (local.get $base) (i32.const 8))))))))
    (call $pick2 (local.get $base) (local.get $n)))

  ;; ---------------------------------------------------------------- colores
  ;; color del cielo según la altura del rayo
  (func $sky (param $dy f32) (result i32)
    (local $k f32)
    (local.set $k (call $clamp (f32.mul (local.get $dy) (f32.const 1.4)) (f32.const 0) (f32.const 1)))
    (i32.or (i32.or (i32.or
      (i32.trunc_f32_u (call $lerp (f32.const 170) (f32.const 92) (local.get $k)))
      (i32.shl (i32.trunc_f32_u (call $lerp (f32.const 205) (f32.const 142) (local.get $k))) (i32.const 8)))
      (i32.shl (i32.trunc_f32_u (call $lerp (f32.const 255) (f32.const 232) (local.get $k))) (i32.const 16)))
      (i32.const 0xff000000)))

  ;; canal: luz y niebla (hacia el color del horizonte)
  (func $chan (param $c i32) (param $l f32) (param $fog f32) (param $sky f32) (result i32)
    (i32.trunc_f32_u (call $lerp (f32.mul (f32.convert_i32_u (i32.and (local.get $c) (i32.const 255))) (local.get $l))
                                 (local.get $sky) (local.get $fog))))

  (func $finish (param $c i32) (param $l f32) (param $fog f32) (result i32)
    (i32.or (i32.or (i32.or
      (call $chan (local.get $c) (local.get $l) (local.get $fog) (f32.const 170))
      (i32.shl (call $chan (i32.shr_u (local.get $c) (i32.const 8)) (local.get $l) (local.get $fog) (f32.const 205)) (i32.const 8)))
      (i32.shl (call $chan (i32.shr_u (local.get $c) (i32.const 16)) (local.get $l) (local.get $fog) (f32.const 255)) (i32.const 16)))
      (i32.const 0xff000000)))

  ;; ----------------------------------------------------------------- render
  (func $invert (param $x i32) (param $y i32)
    (local $a i32)
    (local.set $a (i32.add (global.get $FB)
      (i32.shl (i32.add (i32.mul (local.get $y) (global.get $W)) (local.get $x)) (i32.const 2))))
    (i32.store (local.get $a) (i32.xor (i32.load (local.get $a)) (i32.const 0x00ffffff))))

  (func $render
    (local $x i32) (local $y i32) (local $p i32) (local $b i32) (local $face i32) (local $tu i32) (local $tv i32)
    (local $sx f32) (local $sy f32) (local $dx f32) (local $dy f32) (local $dz f32) (local $inv f32)
    (local $aspect f32) (local $u f32) (local $v f32) (local $l f32) (local $t f32) (local $fog f32)
    (local.set $aspect (f32.div (f32.convert_i32_s (global.get $W)) (f32.convert_i32_s (global.get $H))))
    (local.set $p (global.get $FB))
    (local.set $y (i32.const 0))
    (block $ydone (loop $yl
      (br_if $ydone (i32.ge_s (local.get $y) (global.get $H)))
      (local.set $sy (f32.mul (global.get $TANF)
        (f32.sub (f32.const 1)
          (f32.div (f32.convert_i32_s (i32.add (i32.shl (local.get $y) (i32.const 1)) (i32.const 1)))
                   (f32.convert_i32_s (global.get $H))))))
      (local.set $x (i32.const 0))
      (block $xdone (loop $xl
        (br_if $xdone (i32.ge_s (local.get $x) (global.get $W)))
        (local.set $sx (f32.mul (f32.mul (global.get $TANF) (local.get $aspect))
          (f32.sub (f32.div (f32.convert_i32_s (i32.add (i32.shl (local.get $x) (i32.const 1)) (i32.const 1)))
                            (f32.convert_i32_s (global.get $W)))
                   (f32.const 1))))
        (local.set $dx (f32.add (global.get $fx) (f32.add (f32.mul (global.get $rx) (local.get $sx)) (f32.mul (global.get $ux) (local.get $sy)))))
        (local.set $dy (f32.add (global.get $fy) (f32.mul (global.get $uy) (local.get $sy))))
        (local.set $dz (f32.add (global.get $fz) (f32.add (f32.mul (global.get $rz) (local.get $sx)) (f32.mul (global.get $uz) (local.get $sy)))))
        (local.set $inv (f32.div (f32.const 1) (f32.sqrt
          (f32.add (f32.mul (local.get $dx) (local.get $dx))
                   (f32.add (f32.mul (local.get $dy) (local.get $dy)) (f32.mul (local.get $dz) (local.get $dz)))))))
        (local.set $dx (f32.mul (local.get $dx) (local.get $inv)))
        (local.set $dy (f32.mul (local.get $dy) (local.get $inv)))
        (local.set $dz (f32.mul (local.get $dz) (local.get $inv)))
        (local.set $b (call $trace (global.get $ex) (global.get $ey) (global.get $ez)
                                   (local.get $dx) (local.get $dy) (local.get $dz) (global.get $MAXD)))
        (if (i32.eqz (local.get $b))
          (then (i32.store (local.get $p) (call $sky (local.get $dy))))
          (else
            (local.set $t (global.get $ht))
            ;; coordenadas de textura según la cara tocada
            (if (i32.eqz (global.get $hside))
              (then (local.set $u (f32.add (global.get $ez) (f32.mul (local.get $dz) (local.get $t))))
                    (local.set $v (f32.add (global.get $ey) (f32.mul (local.get $dy) (local.get $t))))
                    (local.set $face (i32.const 2)) (local.set $l (f32.const 0.82)))
              (else (if (i32.eq (global.get $hside) (i32.const 1))
                (then (local.set $u (f32.add (global.get $ex) (f32.mul (local.get $dx) (local.get $t))))
                      (local.set $v (f32.add (global.get $ez) (f32.mul (local.get $dz) (local.get $t))))
                      (local.set $face (select (i32.const 0) (i32.const 1) (f32.lt (local.get $dy) (f32.const 0))))
                      (local.set $l (select (f32.const 1) (f32.const 0.55) (f32.lt (local.get $dy) (f32.const 0)))))
                (else (local.set $u (f32.add (global.get $ex) (f32.mul (local.get $dx) (local.get $t))))
                      (local.set $v (f32.add (global.get $ey) (f32.mul (local.get $dy) (local.get $t))))
                      (local.set $face (i32.const 2)) (local.set $l (f32.const 0.68))))))
            (local.set $tu (i32.and (i32.trunc_f32_s (f32.mul (f32.sub (local.get $u) (f32.floor (local.get $u))) (f32.const 16))) (i32.const 15)))
            (local.set $tv (i32.and (i32.trunc_f32_s (f32.mul (f32.sub (local.get $v) (f32.floor (local.get $v))) (f32.const 16))) (i32.const 15)))
            (if (i32.eq (local.get $face) (i32.const 2)) (then (local.set $tv (i32.sub (i32.const 15) (local.get $tv)))))
            ;; contorno del bloque apuntado
            (if (i32.and (global.get $tgt)
                  (i32.and (i32.and (i32.eq (global.get $hx) (global.get $tx)) (i32.eq (global.get $hy) (global.get $ty)))
                           (i32.eq (global.get $hz) (global.get $tz))))
              (then (if (i32.or (i32.or (i32.eqz (local.get $tu)) (i32.eq (local.get $tu) (i32.const 15)))
                                (i32.or (i32.eqz (local.get $tv)) (i32.eq (local.get $tv) (i32.const 15))))
                      (then (local.set $l (f32.mul (local.get $l) (f32.const 0.3)))))))
            (local.set $fog (call $clamp (f32.div (f32.sub (local.get $t) (f32.const 24)) (f32.const 20)) (f32.const 0) (f32.const 1)))
            (i32.store (local.get $p)
              (call $finish (call $texel (local.get $b) (local.get $face) (local.get $tu) (local.get $tv))
                            (local.get $l) (local.get $fog)))))
        (local.set $p (i32.add (local.get $p) (i32.const 4)))
        (local.set $x (i32.add (local.get $x) (i32.const 1)))
        (br $xl)))
      (local.set $y (i32.add (local.get $y) (i32.const 1)))
      (br $yl)))
    ;; punto de mira
    (local.set $x (i32.const -4))
    (block $cdone (loop $cl
      (br_if $cdone (i32.gt_s (local.get $x) (i32.const 4)))
      (call $invert (i32.add (i32.shr_s (global.get $W) (i32.const 1)) (local.get $x)) (i32.shr_s (global.get $H) (i32.const 1)))
      (if (local.get $x)
        (then (call $invert (i32.shr_s (global.get $W) (i32.const 1)) (i32.add (i32.shr_s (global.get $H) (i32.const 1)) (local.get $x)))))
      (local.set $x (i32.add (local.get $x) (i32.const 1)))
      (br $cl))))

  ;; ----------------------------------------------------------------- juego
  (func $camera
    (local $sp f32) (local $cp f32)
    (local.set $sp (call $sin (global.get $pitch)))
    (local.set $cp (call $cos (global.get $pitch)))
    (global.set $fx (f32.mul (global.get $syaw) (local.get $cp)))
    (global.set $fy (local.get $sp))
    (global.set $fz (f32.mul (global.get $cyaw) (local.get $cp)))
    (global.set $rx (f32.neg (global.get $cyaw)))
    (global.set $rz (global.get $syaw))
    (global.set $ux (f32.neg (f32.mul (local.get $sp) (global.get $syaw))))
    (global.set $uy (local.get $cp))
    (global.set $uz (f32.neg (f32.mul (local.get $sp) (global.get $cyaw))))
    (global.set $ex (global.get $px))
    (global.set $ey (f32.add (global.get $py) (f32.const 1.62)))
    (global.set $ez (global.get $pz)))

  ;; bloque al que mira el jugador (alcance 5)
  (func $pick
    (global.set $tgt (i32.const 0))
    (if (call $trace (global.get $ex) (global.get $ey) (global.get $ez)
                     (global.get $fx) (global.get $fy) (global.get $fz) (f32.const 5))
      (then
        (global.set $tgt (i32.const 1))
        (global.set $tx (global.get $hx)) (global.set $ty (global.get $hy)) (global.set $tz (global.get $hz))
        (global.set $qx (global.get $hx)) (global.set $qy (global.get $hy)) (global.set $qz (global.get $hz))
        (if (i32.eqz (global.get $hside)) (then (global.set $qx (i32.sub (global.get $hx) (global.get $hstep)))))
        (if (i32.eq (global.get $hside) (i32.const 1)) (then (global.set $qy (i32.sub (global.get $hy) (global.get $hstep)))))
        (if (i32.eq (global.get $hside) (i32.const 2)) (then (global.set $qz (i32.sub (global.get $hz) (global.get $hstep))))))))

  (func (export "fb") (result i32) (global.get $FB))

  (func (export "resize") (param $w i32) (param $h i32)
    (global.set $W (select (local.get $w) (i32.const 400) (i32.lt_s (local.get $w) (i32.const 400))))
    (global.set $H (select (local.get $h) (i32.const 225) (i32.lt_s (local.get $h) (i32.const 225)))))

  (func (export "teleport") (param $x f32) (param $y f32) (param $z f32) (param $yaw f32) (param $pitch f32)
    (global.set $px (local.get $x)) (global.set $py (local.get $y)) (global.set $pz (local.get $z))
    (global.set $yaw (local.get $yaw)) (global.set $pitch (local.get $pitch)) (global.set $vy (f32.const 0)))

  (func (export "init") (param $seed i32) (param $w i32) (param $h i32)
    (global.set $seed (local.get $seed))
    (global.set $W (select (local.get $w) (i32.const 400) (i32.lt_s (local.get $w) (i32.const 400))))
    (global.set $H (select (local.get $h) (i32.const 225) (i32.lt_s (local.get $h) (i32.const 225))))
    (call $gen)
    (global.set $px (f32.const 64.5))
    (global.set $pz (f32.const 64.5))
    (global.set $py (f32.convert_i32_s (i32.add (call $top (i32.const 64) (i32.const 64)) (i32.const 1))))
    (global.set $vy (f32.const 0))
    (global.set $acc (f32.const 0))
    (global.set $yaw (f32.const 0.6))
    (global.set $pitch (f32.const -0.15)))

  ;; un fotograma: entrada -> física -> acciones -> render
  ;; act: 1 romper, 2 poner el bloque sel (1..8)
  (func (export "frame") (param $dt f32) (param $mx f32) (param $mz f32) (param $jump i32)
                         (param $ldx f32) (param $ldy f32) (param $act i32) (param $sel i32)
    (local $n i32)
    (global.set $yaw (f32.sub (global.get $yaw) (f32.mul (local.get $ldx) (f32.const 0.0035))))
    (global.set $pitch (call $clamp (f32.sub (global.get $pitch) (f32.mul (local.get $ldy) (f32.const 0.0035)))
                                    (f32.const -1.55) (f32.const 1.55)))
    (global.set $syaw (call $sin (global.get $yaw)))
    (global.set $cyaw (call $cos (global.get $yaw)))
    (global.set $acc (f32.add (global.get $acc) (call $clamp (local.get $dt) (f32.const 0) (f32.const 0.1))))
    (block $done (loop $l
      (br_if $done (f32.lt (global.get $acc) (f32.const 0.008333333)))
      (br_if $done (i32.ge_s (local.get $n) (i32.const 16)))
      (call $step (f32.const 0.008333333) (local.get $mx) (local.get $mz) (local.get $jump))
      (global.set $acc (f32.sub (global.get $acc) (f32.const 0.008333333)))
      (local.set $n (i32.add (local.get $n) (i32.const 1)))
      (br $l)))
    (call $camera)
    (call $pick)
    (if (i32.and (global.get $tgt) (i32.eq (local.get $act) (i32.const 1)))
      (then (call $set (global.get $tx) (global.get $ty) (global.get $tz) (i32.const 0))
            (call $pick)))
    (if (i32.and (global.get $tgt)
          (i32.and (i32.eq (local.get $act) (i32.const 2))
                   (i32.and (i32.ge_s (local.get $sel) (i32.const 1)) (i32.le_s (local.get $sel) (i32.const 8)))))
      (then
        (if (i32.eqz (call $get (global.get $qx) (global.get $qy) (global.get $qz)))
          (then
            (call $set (global.get $qx) (global.get $qy) (global.get $qz) (local.get $sel))
            ;; no se puede poner un bloque dentro del jugador
            (if (call $collide (global.get $px) (global.get $py) (global.get $pz))
              (then (call $set (global.get $qx) (global.get $qy) (global.get $qz) (i32.const 0))))))
        (call $pick)))
    (call $render))
)
