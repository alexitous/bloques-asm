;; ============================================================================
;;  BLOQUES ASM v2: clon de Minecraft escrito a mano en WebAssembly (texto).
;;
;;  Todo el juego está aquí: generación del mundo (isla con océano), física,
;;  romper/poner bloques, texturas generadas al arrancar y un trazador de
;;  rayos de vóxeles con:
;;    - sombras del sol (un segundo rayo hacia el sol)
;;    - oclusión ambiental suave por esquina (como la "iluminación suave")
;;    - agua con reflejos, refracción, olas y fresnel
;;    - hojas y cristal con transparencia por texel
;;    - cielo con sol, halo y nubes cúbicas que se mueven, niebla
;;  El JS solo pasa la entrada, reparte filas entre hilos y copia la imagen.
;;
;;  Memoria:
;;    8192     texturas: 16 bloques * 3 caras * 16x16 RGBA (cara 0 arriba,
;;             1 abajo, 2 lado)
;;    65536    framebuffer RGBA (máx. 640x360)
;;    1048576  mundo 128 (x) * 128 (z) * 64 (y); índice x + z*128 + y*16384
;;  Bloques: 0 aire, 1 hierba, 2 tierra, 3 piedra, 4 tronco, 5 hojas,
;;           6 arena, 7 tablas, 8 ladrillo, 9 cristal, 10 agua
;; ============================================================================
(module
  (memory (export "memory") 32)

  (global $TEX i32 (i32.const 8192))
  (global $FB i32 (i32.const 65536))
  (global $WORLD i32 (i32.const 1048576))
  (global $SEA i32 (i32.const 20))
  (global $MAXD f32 (f32.const 76))
  (global $TANF f32 (f32.const 0.72))
  ;; dirección del sol (normalizada)
  (global $LX f32 (f32.const 0.458)) (global $LY f32 (f32.const 0.814)) (global $LZ f32 (f32.const 0.356))

  (global $W (export "W") (mut i32) (i32.const 320))
  (global $H (export "H") (mut i32) (i32.const 180))
  (global $seed (mut i32) (i32.const 1))
  (global $time (export "time") (mut f32) (f32.const 0))
  (global $maxh (mut i32) (i32.const 63))

  ;; jugador (pies)
  (global $px (export "px") (mut f32) (f32.const 64))
  (global $py (export "py") (mut f32) (f32.const 40))
  (global $pz (export "pz") (mut f32) (f32.const 64))
  (global $vy (mut f32) (f32.const 0))
  (global $yaw (export "yaw") (mut f32) (f32.const 0))
  (global $pitch (export "pitch") (mut f32) (f32.const 0))
  (global $ground (export "ground") (mut i32) (i32.const 0))
  (global $inwater (export "inwater") (mut i32) (i32.const 0))
  (global $acc (mut f32) (f32.const 0))
  (global $syaw (mut f32) (f32.const 0))
  (global $cyaw (mut f32) (f32.const 1))

  ;; cámara
  (global $ex (mut f32) (f32.const 0)) (global $ey (mut f32) (f32.const 0)) (global $ez (mut f32) (f32.const 0))
  (global $fx (mut f32) (f32.const 0)) (global $fy (mut f32) (f32.const 0)) (global $fz (mut f32) (f32.const 1))
  (global $rx (mut f32) (f32.const -1)) (global $rz (mut f32) (f32.const 0))
  (global $ux (mut f32) (f32.const 0)) (global $uy (mut f32) (f32.const 1)) (global $uz (mut f32) (f32.const 0))
  (global $uw (mut i32) (i32.const 0))          ;; ojo bajo el agua

  ;; resultado del último trace
  (global $hx (mut i32) (i32.const 0)) (global $hy (mut i32) (i32.const 0)) (global $hz (mut i32) (i32.const 0))
  (global $hside (mut i32) (i32.const 0)) (global $hstep (mut i32) (i32.const 0))
  (global $ht (mut f32) (f32.const 0))
  (global $hu (mut f32) (f32.const 0)) (global $hv (mut f32) (f32.const 0))
  (global $hface (mut i32) (i32.const 0)) (global $htu (mut i32) (i32.const 0)) (global $htv (mut i32) (i32.const 0))
  (global $hpx (mut f32) (f32.const 0)) (global $hpy (mut f32) (f32.const 0)) (global $hpz (mut f32) (f32.const 0))
  ;; celda delante de la cara tocada (para la oclusión ambiental)
  (global $cx (mut i32) (i32.const 0)) (global $cy (mut i32) (i32.const 0)) (global $cz (mut i32) (i32.const 0))

  ;; bloque apuntado (t) y celda donde se pondría uno nuevo (q)
  (global $tgt (export "tgt") (mut i32) (i32.const 0))
  (global $tx (export "tx") (mut i32) (i32.const 0))
  (global $ty (export "ty") (mut i32) (i32.const 0))
  (global $tz (export "tz") (mut i32) (i32.const 0))
  (global $qx (mut i32) (i32.const 0)) (global $qy (mut i32) (i32.const 0)) (global $qz (mut i32) (i32.const 0))
  ;; última modificación del mundo (para avisar a los otros hilos)
  (global $edit (export "edit") (mut i32) (i32.const 0))
  (global $edx (export "edx") (mut i32) (i32.const 0))
  (global $edy (export "edy") (mut i32) (i32.const 0))
  (global $edz (export "edz") (mut i32) (i32.const 0))
  (global $edb (export "edb") (mut i32) (i32.const 0))

  ;; ------------------------------------------------------------------ mundo
  (func $get (export "get") (param $x i32) (param $y i32) (param $z i32) (result i32)
    (if (i32.lt_s (local.get $y) (i32.const 0)) (then (return (i32.const 3))))
    (if (i32.ge_s (local.get $y) (i32.const 64)) (then (return (i32.const 0))))
    ;; fuera de la isla: océano infinito con fondo de arena
    (if (i32.or (i32.ge_u (local.get $x) (i32.const 128)) (i32.ge_u (local.get $z) (i32.const 128)))
      (then (return
        (select
          (select (i32.const 6) (i32.const 10) (i32.lt_s (local.get $y) (i32.sub (global.get $SEA) (i32.const 6))))
          (i32.const 0)
          (i32.le_s (local.get $y) (global.get $SEA))))))
    (i32.load8_u (i32.add (global.get $WORLD)
      (i32.add (local.get $x)
        (i32.add (i32.shl (local.get $z) (i32.const 7)) (i32.shl (local.get $y) (i32.const 14)))))))

  (func $set (export "set") (param $x i32) (param $y i32) (param $z i32) (param $b i32)
    (if (i32.or (i32.ge_u (local.get $y) (i32.const 64))
          (i32.or (i32.ge_u (local.get $x) (i32.const 128)) (i32.ge_u (local.get $z) (i32.const 128))))
      (then (return)))
    (if (i32.and (i32.ne (local.get $b) (i32.const 0)) (i32.gt_s (local.get $y) (global.get $maxh)))
      (then (global.set $maxh (local.get $y))))
    (i32.store8 (i32.add (global.get $WORLD)
      (i32.add (local.get $x)
        (i32.add (i32.shl (local.get $z) (i32.const 7)) (i32.shl (local.get $y) (i32.const 14)))))
      (local.get $b)))

  ;; sólido para la física (el agua no; los bordes de la isla son pared)
  (func $solid (param $x i32) (param $y i32) (param $z i32) (result i32)
    (local $b i32)
    (if (i32.or (i32.ge_u (local.get $x) (i32.const 128)) (i32.ge_u (local.get $z) (i32.const 128)))
      (then (return (i32.const 1))))
    (local.set $b (call $get (local.get $x) (local.get $y) (local.get $z)))
    (i32.and (i32.ne (local.get $b) (i32.const 0)) (i32.ne (local.get $b) (i32.const 10))))

  ;; tapa la luz ambiental (para la oclusión): todo menos aire, agua y cristal
  (func $occl (param $x i32) (param $y i32) (param $z i32) (result i32)
    (local $b i32)
    (local.set $b (call $get (local.get $x) (local.get $y) (local.get $z)))
    (i32.and (i32.ne (local.get $b) (i32.const 0))
             (i32.ge_u (i32.sub (local.get $b) (i32.const 9)) (i32.const 2))))

  ;; ----------------------------------------------------------- matemáticas
  (func $hash (param $x i32) (param $z i32) (param $s i32) (result i32)
    (local $h i32)
    (local.set $h (i32.add
      (i32.add (i32.mul (local.get $x) (i32.const 374761393)) (i32.mul (local.get $z) (i32.const 668265263)))
      (i32.mul (local.get $s) (i32.const 1442695041))))
    (local.set $h (i32.mul (i32.xor (local.get $h) (i32.shr_u (local.get $h) (i32.const 13)))
                           (i32.const 1274126177)))
    (i32.xor (local.get $h) (i32.shr_u (local.get $h) (i32.const 16))))

  (func $rnd (param $x i32) (param $z i32) (param $s i32) (result f32)
    (f32.mul (f32.convert_i32_u (i32.and (call $hash (local.get $x) (local.get $z) (local.get $s)) (i32.const 65535)))
             (f32.const 0.0000152587890625)))

  (func $lerp (param $a f32) (param $b f32) (param $t f32) (result f32)
    (f32.add (local.get $a) (f32.mul (f32.sub (local.get $b) (local.get $a)) (local.get $t))))

  (func $ifloor (param $v f32) (result i32)
    (i32.trunc_f32_s (f32.floor (local.get $v))))

  (func $frac (param $v f32) (result f32)
    (f32.sub (local.get $v) (f32.floor (local.get $v))))

  (func $clamp (param $v f32) (param $lo f32) (param $hi f32) (result f32)
    (f32.min (f32.max (local.get $v) (local.get $lo)) (local.get $hi)))

  (func $smooth (param $t f32) (result f32)
    (f32.mul (f32.mul (local.get $t) (local.get $t)) (f32.sub (f32.const 3) (f32.mul (f32.const 2) (local.get $t)))))

  (func $noise (param $x f32) (param $z f32) (param $cell f32) (param $s i32) (result f32)
    (local $gx f32) (local $gz f32) (local $ix i32) (local $iz i32) (local $tx f32) (local $tz f32)
    (local.set $gx (f32.div (local.get $x) (local.get $cell)))
    (local.set $gz (f32.div (local.get $z) (local.get $cell)))
    (local.set $ix (call $ifloor (local.get $gx)))
    (local.set $iz (call $ifloor (local.get $gz)))
    (local.set $tx (call $smooth (call $frac (local.get $gx))))
    (local.set $tz (call $smooth (call $frac (local.get $gz))))
    (call $lerp
      (call $lerp (call $rnd (local.get $ix) (local.get $iz) (local.get $s))
                  (call $rnd (i32.add (local.get $ix) (i32.const 1)) (local.get $iz) (local.get $s))
                  (local.get $tx))
      (call $lerp (call $rnd (local.get $ix) (i32.add (local.get $iz) (i32.const 1)) (local.get $s))
                  (call $rnd (i32.add (local.get $ix) (i32.const 1)) (i32.add (local.get $iz) (i32.const 1)) (local.get $s))
                  (local.get $tx))
      (local.get $tz)))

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

  ;; ---------------------------------------------------------------- color
  (func $c255 (param $v f32) (result i32)
    (i32.trunc_f32_u (call $clamp (local.get $v) (f32.const 0) (f32.const 255))))

  (func $rgb (param $r f32) (param $g f32) (param $b f32) (result i32)
    (i32.or (i32.or (i32.or (call $c255 (local.get $r))
      (i32.shl (call $c255 (local.get $g)) (i32.const 8)))
      (i32.shl (call $c255 (local.get $b)) (i32.const 16)))
      (i32.const 0xff000000)))

  ;; canal (0 R, 8 G, 16 B) como f32
  (func $ch (param $c i32) (param $s i32) (result f32)
    (f32.convert_i32_u (i32.and (i32.shr_u (local.get $c) (local.get $s)) (i32.const 255))))

  (func $mixc (param $a i32) (param $b i32) (param $k f32) (result i32)
    (call $rgb
      (call $lerp (call $ch (local.get $a) (i32.const 0)) (call $ch (local.get $b) (i32.const 0)) (local.get $k))
      (call $lerp (call $ch (local.get $a) (i32.const 8)) (call $ch (local.get $b) (i32.const 8)) (local.get $k))
      (call $lerp (call $ch (local.get $a) (i32.const 16)) (call $ch (local.get $b) (i32.const 16)) (local.get $k))))

  (func $mulc (param $c i32) (param $r f32) (param $g f32) (param $b f32) (result i32)
    (call $rgb (f32.mul (call $ch (local.get $c) (i32.const 0)) (local.get $r))
               (f32.mul (call $ch (local.get $c) (i32.const 8)) (local.get $g))
               (f32.mul (call $ch (local.get $c) (i32.const 16)) (local.get $b))))

  ;; ------------------------------------------------------------- texturas
  (func $tn (param $u i32) (param $v i32) (param $s i32) (result f32)
    (call $rnd (local.get $u) (local.get $v) (local.get $s)))

  ;; ruido suave que se repite cada 16 texels
  (func $tsm (param $u i32) (param $v i32) (param $s i32) (result f32)
    (local $iu i32) (local $iv i32) (local $fu f32) (local $fv f32)
    (local.set $iu (i32.shr_u (local.get $u) (i32.const 2)))
    (local.set $iv (i32.shr_u (local.get $v) (i32.const 2)))
    (local.set $fu (call $smooth (f32.mul (f32.convert_i32_u (i32.and (local.get $u) (i32.const 3))) (f32.const 0.25))))
    (local.set $fv (call $smooth (f32.mul (f32.convert_i32_u (i32.and (local.get $v) (i32.const 3))) (f32.const 0.25))))
    (call $lerp
      (call $lerp (call $rnd (i32.and (local.get $iu) (i32.const 3)) (i32.and (local.get $iv) (i32.const 3)) (local.get $s))
                  (call $rnd (i32.and (i32.add (local.get $iu) (i32.const 1)) (i32.const 3)) (i32.and (local.get $iv) (i32.const 3)) (local.get $s))
                  (local.get $fu))
      (call $lerp (call $rnd (i32.and (local.get $iu) (i32.const 3)) (i32.and (i32.add (local.get $iv) (i32.const 1)) (i32.const 3)) (local.get $s))
                  (call $rnd (i32.and (i32.add (local.get $iu) (i32.const 1)) (i32.const 3)) (i32.and (i32.add (local.get $iv) (i32.const 1)) (i32.const 3)) (local.get $s))
                  (local.get $fu))
      (local.get $fv)))

  (func $tgrass (param $u i32) (param $v i32) (result i32)
    (local $k f32)
    (local.set $k (f32.add (f32.add (f32.const 0.8) (f32.mul (f32.const 0.22) (call $tn (local.get $u) (local.get $v) (i32.const 101))))
                           (f32.mul (f32.const 0.22) (f32.sub (call $tsm (local.get $u) (local.get $v) (i32.const 102)) (f32.const 0.5)))))
    (call $rgb (f32.mul (f32.const 92) (local.get $k)) (f32.mul (f32.const 150) (local.get $k)) (f32.mul (f32.const 52) (local.get $k))))

  (func $tdirt (param $u i32) (param $v i32) (result i32)
    (local $n f32) (local $k f32)
    (local.set $n (call $tn (local.get $u) (local.get $v) (i32.const 201)))
    (local.set $k (f32.add (f32.const 0.8) (f32.mul (f32.const 0.28) (local.get $n))))
    (if (f32.gt (local.get $n) (f32.const 0.93)) (then (local.set $k (f32.const 0.6))))
    (if (f32.lt (local.get $n) (f32.const 0.05)) (then (local.set $k (f32.const 1.18))))
    (call $rgb (f32.mul (f32.const 134) (local.get $k)) (f32.mul (f32.const 96) (local.get $k)) (f32.mul (f32.const 66) (local.get $k))))

  ;; color del texel (u, v) de la cara f del bloque b
  (func $gentex (param $b i32) (param $f i32) (param $u i32) (param $v i32) (result i32)
    (local $n f32) (local $m f32) (local $k f32) (local $d i32) (local $r i32) (local $o i32)
    (local.set $n (call $tn (local.get $u) (local.get $v) (i32.add (i32.mul (local.get $b) (i32.const 7)) (local.get $f))))
    (local.set $m (call $tsm (local.get $u) (local.get $v) (i32.add (i32.mul (local.get $b) (i32.const 3)) (i32.const 11))))
    ;; 1 hierba
    (if (i32.eq (local.get $b) (i32.const 1)) (then
      (if (i32.eq (local.get $f) (i32.const 1)) (then (return (call $tdirt (local.get $u) (local.get $v)))))
      (if (i32.eqz (local.get $f)) (then (return (call $tgrass (local.get $u) (local.get $v)))))
      (local.set $d (i32.add (i32.const 2) (i32.and (call $hash (local.get $u) (i32.const 0) (i32.const 91)) (i32.const 3))))
      (if (i32.lt_s (local.get $v) (local.get $d)) (then (return (call $tgrass (local.get $u) (local.get $v)))))
      (return (call $tdirt (local.get $u) (local.get $v)))))
    ;; 2 tierra
    (if (i32.eq (local.get $b) (i32.const 2)) (then (return (call $tdirt (local.get $u) (local.get $v)))))
    ;; 3 piedra: manchas suaves y vetas
    (if (i32.eq (local.get $b) (i32.const 3)) (then
      (local.set $k (f32.add (f32.add (f32.const 0.7) (f32.mul (f32.const 0.25) (local.get $m))) (f32.mul (f32.const 0.13) (local.get $n))))
      (if (f32.lt (f32.abs (f32.sub (local.get $m) (f32.const 0.5))) (f32.const 0.05))
        (then (local.set $k (f32.mul (local.get $k) (f32.const 0.8)))))
      (return (call $rgb (f32.mul (f32.const 128) (local.get $k)) (f32.mul (f32.const 128) (local.get $k)) (f32.mul (f32.const 130) (local.get $k))))))
    ;; 4 tronco
    (if (i32.eq (local.get $b) (i32.const 4)) (then
      (if (i32.lt_u (local.get $f) (i32.const 2)) (then
        (local.set $d (i32.sub (i32.shl (local.get $u) (i32.const 1)) (i32.const 15)))
        (local.set $d (select (local.get $d) (i32.sub (i32.const 0) (local.get $d)) (i32.ge_s (local.get $d) (i32.const 0))))
        (local.set $r (i32.sub (i32.shl (local.get $v) (i32.const 1)) (i32.const 15)))
        (local.set $r (select (local.get $r) (i32.sub (i32.const 0) (local.get $r)) (i32.ge_s (local.get $r) (i32.const 0))))
        (local.set $d (i32.shr_u (select (local.get $d) (local.get $r) (i32.gt_s (local.get $d) (local.get $r))) (i32.const 1)))
        (if (i32.ne (local.get $d) (i32.const 7)) (then
          (local.set $k (f32.mul (select (f32.const 0.84) (f32.const 1) (i32.and (local.get $d) (i32.const 1)))
                                 (f32.add (f32.const 0.92) (f32.mul (f32.const 0.12) (local.get $n)))))
          (return (call $rgb (f32.mul (f32.const 184) (local.get $k)) (f32.mul (f32.const 148) (local.get $k)) (f32.mul (f32.const 92) (local.get $k))))))))
      ;; corteza: vetas verticales
      (local.set $k (f32.add (f32.add (f32.const 0.66) (f32.mul (f32.const 0.24) (call $tn (local.get $u) (i32.const 0) (i32.const 44))))
                             (f32.mul (f32.const 0.14) (local.get $n))))
      (if (f32.gt (call $tn (local.get $u) (i32.shr_u (local.get $v) (i32.const 2)) (i32.const 45)) (f32.const 0.8))
        (then (local.set $k (f32.mul (local.get $k) (f32.const 0.72)))))
      (return (call $rgb (f32.mul (f32.const 106) (local.get $k)) (f32.mul (f32.const 82) (local.get $k)) (f32.mul (f32.const 50) (local.get $k))))))
    ;; 5 hojas: con huecos transparentes
    (if (i32.eq (local.get $b) (i32.const 5)) (then
      (if (f32.lt (local.get $n) (f32.const 0.24)) (then (return (i32.const 0))))
      (local.set $k (f32.add (f32.const 0.58) (f32.mul (f32.const 0.5) (call $tn (local.get $u) (local.get $v) (i32.const 55)))))
      (return (call $rgb (f32.mul (f32.const 66) (local.get $k)) (f32.mul (f32.const 156) (local.get $k)) (f32.mul (f32.const 44) (local.get $k))))))
    ;; 6 arena
    (if (i32.eq (local.get $b) (i32.const 6)) (then
      (local.set $k (f32.add (f32.const 0.9) (f32.mul (f32.const 0.12) (local.get $n))))
      (if (f32.gt (local.get $n) (f32.const 0.94)) (then (local.set $k (f32.const 0.8))))
      (return (call $rgb (f32.mul (f32.const 220) (local.get $k)) (f32.mul (f32.const 205) (local.get $k)) (f32.mul (f32.const 156) (local.get $k))))))
    ;; 7 tablas: 4 tablones con veta y juntas
    (if (i32.eq (local.get $b) (i32.const 7)) (then
      (local.set $r (i32.shr_u (local.get $v) (i32.const 2)))
      (local.set $k (f32.add (f32.add (f32.const 0.84) (f32.mul (f32.const 0.11)
                      (call $tn (local.get $v) (i32.shr_u (i32.add (local.get $u) (i32.mul (local.get $r) (i32.const 5))) (i32.const 3)) (i32.const 77))))
                      (f32.mul (f32.const 0.05) (local.get $n))))
      (if (i32.eq (local.get $u) (i32.and (i32.add (i32.mul (local.get $r) (i32.const 7)) (i32.const 5)) (i32.const 15)))
        (then (local.set $k (f32.const 0.64))))
      (if (i32.eq (i32.and (local.get $v) (i32.const 3)) (i32.const 3)) (then (local.set $k (f32.const 0.56))))
      (return (call $rgb (f32.mul (f32.const 186) (local.get $k)) (f32.mul (f32.const 150) (local.get $k)) (f32.mul (f32.const 94) (local.get $k))))))
    ;; 8 ladrillo
    (if (i32.eq (local.get $b) (i32.const 8)) (then
      (local.set $r (i32.shr_u (local.get $v) (i32.const 2)))
      (local.set $o (i32.add (local.get $u) (i32.shl (i32.and (local.get $r) (i32.const 1)) (i32.const 2))))
      (if (i32.or (i32.eq (i32.and (local.get $v) (i32.const 3)) (i32.const 3)) (i32.eq (i32.and (local.get $o) (i32.const 7)) (i32.const 7)))
        (then
          (local.set $k (f32.add (f32.const 0.88) (f32.mul (f32.const 0.12) (local.get $n))))
          (return (call $rgb (f32.mul (f32.const 196) (local.get $k)) (f32.mul (f32.const 190) (local.get $k)) (f32.mul (f32.const 178) (local.get $k))))))
      (local.set $k (f32.add (f32.add (f32.const 0.8) (f32.mul (f32.const 0.24) (call $tn (i32.shr_u (local.get $o) (i32.const 3)) (local.get $r) (i32.const 88))))
                             (f32.mul (f32.const 0.08) (local.get $n))))
      (return (call $rgb (f32.mul (f32.const 156) (local.get $k)) (f32.mul (f32.const 66) (local.get $k)) (f32.mul (f32.const 50) (local.get $k))))))
    ;; 9 cristal: marco y reflejos, el resto transparente
    (if (i32.eq (local.get $b) (i32.const 9)) (then
      (if (i32.or (i32.or (i32.eqz (local.get $u)) (i32.eq (local.get $u) (i32.const 15)))
                  (i32.or (i32.eqz (local.get $v)) (i32.eq (local.get $v) (i32.const 15))))
        (then (return (call $rgb (f32.const 214) (f32.const 232) (f32.const 238)))))
      (local.set $d (i32.sub (local.get $u) (local.get $v)))
      (if (i32.and (i32.or (i32.eq (local.get $d) (i32.const 4)) (i32.eq (local.get $d) (i32.const 5)))
                   (i32.and (i32.gt_s (local.get $u) (i32.const 5)) (i32.lt_s (local.get $u) (i32.const 12))))
        (then (return (call $rgb (f32.const 240) (f32.const 250) (f32.const 255)))))
      (return (i32.const 0))))
    ;; 10 agua
    (local.set $k (f32.add (f32.add (f32.const 0.85) (f32.mul (f32.const 0.2) (local.get $m))) (f32.mul (f32.const 0.05) (local.get $n))))
    (call $rgb (f32.mul (f32.const 45) (local.get $k)) (f32.mul (f32.const 95) (local.get $k)) (f32.mul (f32.const 175) (local.get $k))))

  (func $maketex
    (local $b i32) (local $f i32) (local $i i32)
    (local.set $b (i32.const 1))
    (block $bd (loop $bl
      (br_if $bd (i32.gt_s (local.get $b) (i32.const 10)))
      (local.set $f (i32.const 0))
      (block $fd (loop $fl
        (br_if $fd (i32.gt_s (local.get $f) (i32.const 2)))
        (local.set $i (i32.const 0))
        (block $id (loop $il
          (br_if $id (i32.ge_s (local.get $i) (i32.const 256)))
          (i32.store
            (i32.add (global.get $TEX)
              (i32.shl (i32.add (i32.shl (i32.add (i32.mul (local.get $b) (i32.const 3)) (local.get $f)) (i32.const 8)) (local.get $i)) (i32.const 2)))
            (call $gentex (local.get $b) (local.get $f) (i32.and (local.get $i) (i32.const 15)) (i32.shr_u (local.get $i) (i32.const 4))))
          (local.set $i (i32.add (local.get $i) (i32.const 1)))
          (br $il)))
        (local.set $f (i32.add (local.get $f) (i32.const 1)))
        (br $fl)))
      (local.set $b (i32.add (local.get $b) (i32.const 1)))
      (br $bl))))

  (func $texel (param $b i32) (param $face i32) (param $tu i32) (param $tv i32) (result i32)
    (i32.load (i32.add (global.get $TEX)
      (i32.shl (i32.add (i32.shl (i32.add (i32.mul (local.get $b) (i32.const 3)) (local.get $face)) (i32.const 8))
                        (i32.add (i32.shl (local.get $tv) (i32.const 4)) (local.get $tu)))
               (i32.const 2)))))

  (func (export "tex") (result i32) (global.get $TEX))

  ;; ------------------------------------------------------- generar mundo
  (func $top (param $x i32) (param $z i32) (result i32)
    (local $y i32)
    (local.set $y (i32.const 63))
    (block $done
      (loop $l
        (br_if $done (i32.lt_s (local.get $y) (i32.const 0)))
        (br_if $done (call $solid (local.get $x) (local.get $y) (local.get $z)))
        (local.set $y (i32.sub (local.get $y) (i32.const 1)))
        (br $l)))
    (local.get $y))

  (func $tree (param $x i32) (param $z i32)
    (local $h i32) (local $th i32) (local $dy i32) (local $dx i32) (local $dz i32) (local $r i32) (local $i i32)
    (local.set $h (call $top (local.get $x) (local.get $z)))
    (if (i32.ne (call $get (local.get $x) (local.get $h) (local.get $z)) (i32.const 1)) (then (return)))
    (local.set $th (i32.add (i32.const 4)
      (i32.rem_u (call $hash (local.get $x) (local.get $z) (i32.add (global.get $seed) (i32.const 3))) (i32.const 3))))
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
          (if (i32.eqz (i32.and
                (i32.and (i32.eq (i32.mul (local.get $dx) (local.get $dx)) (i32.mul (local.get $r) (local.get $r)))
                         (i32.eq (i32.mul (local.get $dz) (local.get $dz)) (i32.mul (local.get $r) (local.get $r))))
                (i32.or (i32.ge_s (local.get $dy) (local.get $th))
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
    (local.set $i (i32.const 1))
    (block $tdone (loop $tl
      (br_if $tdone (i32.gt_s (local.get $i) (local.get $th)))
      (call $set (local.get $x) (i32.add (local.get $h) (local.get $i)) (local.get $z) (i32.const 4))
      (local.set $i (i32.add (local.get $i) (i32.const 1)))
      (br $tl))))

  (func $gen
    (local $x i32) (local $z i32) (local $y i32) (local $h i32) (local $b i32) (local $e i32) (local $hf f32)
    (memory.fill (global.get $WORLD) (i32.const 0) (i32.const 1048576))
    (global.set $maxh (global.get $SEA))
    (local.set $x (i32.const 0))
    (block $xdone (loop $xl
      (br_if $xdone (i32.ge_s (local.get $x) (i32.const 128)))
      (local.set $z (i32.const 0))
      (block $zdone (loop $zl
        (br_if $zdone (i32.ge_s (local.get $z) (i32.const 128)))
        ;; altura: colinas grandes + detalle + montañas
        (local.set $hf (f32.add (f32.const 15)
          (f32.add
            (f32.mul (call $noise (f32.convert_i32_s (local.get $x)) (f32.convert_i32_s (local.get $z))
                                  (f32.const 42) (global.get $seed)) (f32.const 22))
            (f32.mul (call $noise (f32.convert_i32_s (local.get $x)) (f32.convert_i32_s (local.get $z))
                                  (f32.const 12) (i32.add (global.get $seed) (i32.const 1))) (f32.const 6)))))
        (local.set $hf (f32.add (local.get $hf)
          (f32.mul (f32.const 26) (f32.max (f32.const 0)
            (f32.sub (call $noise (f32.convert_i32_s (local.get $x)) (f32.convert_i32_s (local.get $z))
                                  (f32.const 30) (i32.add (global.get $seed) (i32.const 2))) (f32.const 0.62))))))
        ;; la isla baja hacia el mar cerca de los bordes
        (local.set $e (select (local.get $x) (i32.sub (i32.const 127) (local.get $x)) (i32.lt_s (local.get $x) (i32.const 64))))
        (local.set $y (select (local.get $z) (i32.sub (i32.const 127) (local.get $z)) (i32.lt_s (local.get $z) (i32.const 64))))
        (local.set $e (select (local.get $e) (local.get $y) (i32.lt_s (local.get $e) (local.get $y))))
        (if (i32.lt_s (local.get $e) (i32.const 20))
          (then (local.set $hf (f32.sub (local.get $hf) (f32.mul (f32.convert_i32_s (i32.sub (i32.const 20) (local.get $e))) (f32.const 0.9))))))
        (local.set $h (i32.trunc_f32_s (f32.max (local.get $hf) (f32.const 4))))
        (local.set $y (i32.const 0))
        (block $ydone (loop $yl
          (br_if $ydone (i32.gt_s (local.get $y) (select (local.get $h) (global.get $SEA) (i32.gt_s (local.get $h) (global.get $SEA)))))
          (local.set $b
            (select (i32.const 10)
              (select (i32.const 3)
                (select (i32.const 6)
                  (select (i32.const 1) (i32.const 2) (i32.eq (local.get $y) (local.get $h)))
                  (i32.le_s (local.get $h) (i32.add (global.get $SEA) (i32.const 1))))
                (i32.lt_s (local.get $y) (i32.sub (local.get $h) (i32.const 3))))
              (i32.gt_s (local.get $y) (local.get $h))))
          ;; cimas de montaña desnudas
          (if (i32.and (i32.gt_s (local.get $h) (i32.const 40)) (i32.eq (local.get $b) (i32.const 1)))
            (then (local.set $b (i32.const 3))))
          (call $set (local.get $x) (local.get $y) (local.get $z) (local.get $b))
          (local.set $y (i32.add (local.get $y) (i32.const 1)))
          (br $yl)))
        (local.set $z (i32.add (local.get $z) (i32.const 1)))
        (br $zl)))
      (local.set $x (i32.add (local.get $x) (i32.const 1)))
      (br $xl)))
    (local.set $x (i32.const 3))
    (block $x2done (loop $x2l
      (br_if $x2done (i32.gt_s (local.get $x) (i32.const 124)))
      (local.set $z (i32.const 3))
      (block $z2done (loop $z2l
        (br_if $z2done (i32.gt_s (local.get $z) (i32.const 124)))
        (if (f32.lt (call $rnd (local.get $x) (local.get $z) (i32.add (global.get $seed) (i32.const 9))) (f32.const 0.014))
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

  (func $step (param $dt f32) (param $mx f32) (param $mz f32) (param $jump i32)
    (local $vx f32) (local $vz f32) (local $n f32) (local $blocked i32) (local $spd f32)
    (global.set $inwater (i32.eq (call $get (call $ifloor (global.get $px)) (call $ifloor (f32.add (global.get $py) (f32.const 0.5)))
                                            (call $ifloor (global.get $pz))) (i32.const 10)))
    (local.set $spd (select (f32.const 2.6) (f32.const 4.4) (global.get $inwater)))
    (local.set $vx (f32.mul (f32.sub (f32.mul (global.get $syaw) (local.get $mz)) (f32.mul (global.get $cyaw) (local.get $mx))) (local.get $spd)))
    (local.set $vz (f32.mul (f32.add (f32.mul (global.get $cyaw) (local.get $mz)) (f32.mul (global.get $syaw) (local.get $mx))) (local.get $spd)))
    (local.set $n (f32.add (global.get $px) (f32.mul (local.get $vx) (local.get $dt))))
    (if (call $collide (local.get $n) (global.get $py) (global.get $pz))
      (then (local.set $blocked (i32.const 1)))
      (else (global.set $px (local.get $n))))
    (local.set $n (f32.add (global.get $pz) (f32.mul (local.get $vz) (local.get $dt))))
    (if (call $collide (global.get $px) (global.get $py) (local.get $n))
      (then (local.set $blocked (i32.const 1)))
      (else (global.set $pz (local.get $n))))
    (if (global.get $inwater)
      (then
        ;; nadar: poca gravedad, rozamiento y saltar = subir
        (global.set $vy (f32.mul (global.get $vy) (f32.const 0.96)))
        (global.set $vy (f32.sub (global.get $vy) (f32.mul (f32.const 9) (local.get $dt))))
        (if (i32.or (local.get $jump) (local.get $blocked))
          (then (global.set $vy (f32.min (f32.add (global.get $vy) (f32.mul (f32.const 30) (local.get $dt))) (f32.const 4)))))
        (global.set $vy (f32.max (global.get $vy) (f32.const -4))))
      (else
        (if (i32.and (global.get $ground) (i32.or (local.get $jump) (local.get $blocked)))
          (then (global.set $vy (f32.const 8.2)) (global.set $ground (i32.const 0))))
        (global.set $vy (f32.max (f32.sub (global.get $vy) (f32.mul (f32.const 26) (local.get $dt))) (f32.const -45)))))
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
  ;; coordenadas de la cara tocada por el último trace
  (func $faceuv (param $ox f32) (param $oy f32) (param $oz f32) (param $dx f32) (param $dy f32) (param $dz f32)
    (local $u f32) (local $v f32)
    (global.set $hpx (f32.add (local.get $ox) (f32.mul (local.get $dx) (global.get $ht))))
    (global.set $hpy (f32.add (local.get $oy) (f32.mul (local.get $dy) (global.get $ht))))
    (global.set $hpz (f32.add (local.get $oz) (f32.mul (local.get $dz) (global.get $ht))))
    (if (i32.eqz (global.get $hside))
      (then (local.set $u (global.get $hpz)) (local.set $v (global.get $hpy)) (global.set $hface (i32.const 2)))
      (else (if (i32.eq (global.get $hside) (i32.const 1))
        (then (local.set $u (global.get $hpx)) (local.set $v (global.get $hpz))
              (global.set $hface (select (i32.const 0) (i32.const 1) (f32.lt (local.get $dy) (f32.const 0)))))
        (else (local.set $u (global.get $hpx)) (local.set $v (global.get $hpy)) (global.set $hface (i32.const 2))))))
    (global.set $hu (call $frac (local.get $u)))
    (global.set $hv (call $frac (local.get $v)))
    (global.set $htu (i32.and (i32.trunc_f32_s (f32.mul (global.get $hu) (f32.const 16))) (i32.const 15)))
    (global.set $htv (i32.and (i32.trunc_f32_s (f32.mul (global.get $hv) (f32.const 16))) (i32.const 15)))
    (if (i32.eq (global.get $hface) (i32.const 2))
      (then (global.set $htv (i32.sub (i32.const 15) (global.get $htv))))))

  ;; DDA por la rejilla (Amanatides & Woo). Devuelve el bloque tocado o 0.
  ;; mode 0: normal; 1: el agua es aire; 2: sombra (agua y cristal son aire,
  ;; las hojas son opacas)
  (func $trace (param $ox f32) (param $oy f32) (param $oz f32)
               (param $dx f32) (param $dy f32) (param $dz f32) (param $maxd f32) (param $mode i32) (result i32)
    (local $ix i32) (local $iy i32) (local $iz i32) (local $sx i32) (local $sy i32) (local $sz i32)
    (local $tdx f32) (local $tdy f32) (local $tdz f32) (local $tmx f32) (local $tmy f32) (local $tmz f32)
    (local $t f32) (local $side i32) (local $b i32) (local $pb i32)
    (local.set $ix (call $ifloor (local.get $ox)))
    (local.set $iy (call $ifloor (local.get $oy)))
    (local.set $iz (call $ifloor (local.get $oz)))
    (local.set $pb (call $get (local.get $ix) (local.get $iy) (local.get $iz)))
    (if (f32.gt (local.get $dx) (f32.const 0))
      (then (local.set $sx (i32.const 1))
            (local.set $tdx (f32.div (f32.const 1) (local.get $dx)))
            (local.set $tmx (f32.mul (f32.sub (f32.convert_i32_s (i32.add (local.get $ix) (i32.const 1))) (local.get $ox)) (local.get $tdx))))
      (else (if (f32.lt (local.get $dx) (f32.const 0))
        (then (local.set $sx (i32.const -1))
              (local.set $tdx (f32.div (f32.const -1) (local.get $dx)))
              (local.set $tmx (f32.mul (f32.sub (local.get $ox) (f32.convert_i32_s (local.get $ix))) (local.get $tdx))))
        (else (local.set $tdx (f32.const 1e30)) (local.set $tmx (f32.const 1e30))))))
    (if (f32.gt (local.get $dy) (f32.const 0))
      (then (local.set $sy (i32.const 1))
            (local.set $tdy (f32.div (f32.const 1) (local.get $dy)))
            (local.set $tmy (f32.mul (f32.sub (f32.convert_i32_s (i32.add (local.get $iy) (i32.const 1))) (local.get $oy)) (local.get $tdy))))
      (else (if (f32.lt (local.get $dy) (f32.const 0))
        (then (local.set $sy (i32.const -1))
              (local.set $tdy (f32.div (f32.const -1) (local.get $dy)))
              (local.set $tmy (f32.mul (f32.sub (local.get $oy) (f32.convert_i32_s (local.get $iy))) (local.get $tdy))))
        (else (local.set $tdy (f32.const 1e30)) (local.set $tmy (f32.const 1e30))))))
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
      ;; por encima de todo lo construido y subiendo: no hay nada más
      (if (i32.and (i32.gt_s (local.get $iy) (global.get $maxh)) (i32.ge_s (local.get $sy) (i32.const 0)))
        (then (return (i32.const 0))))
      (local.set $b (call $get (local.get $ix) (local.get $iy) (local.get $iz)))
      (block $next
        (br_if $next (i32.eqz (local.get $b)))
        (if (i32.eq (local.get $b) (i32.const 10))
          (then (br_if $next (i32.or (local.get $mode) (i32.eq (local.get $pb) (i32.const 10))))))
        (if (i32.eq (local.get $b) (i32.const 9))
          (then (br_if $next (i32.or (i32.eq (local.get $mode) (i32.const 2)) (i32.eq (local.get $pb) (i32.const 9))))))
        (global.set $hx (local.get $ix)) (global.set $hy (local.get $iy)) (global.set $hz (local.get $iz))
        (global.set $hside (local.get $side)) (global.set $ht (local.get $t))
        (global.set $hstep (select (local.get $sx)
                             (select (local.get $sy) (local.get $sz) (i32.eq (local.get $side) (i32.const 1)))
                             (i32.eqz (local.get $side))))
        (call $faceuv (local.get $ox) (local.get $oy) (local.get $oz) (local.get $dx) (local.get $dy) (local.get $dz))
        ;; transparencia por texel en hojas y cristal
        (if (i32.or (i32.eq (local.get $b) (i32.const 9)) (i32.eq (local.get $b) (i32.const 5)))
          (then (br_if $next (i32.eqz (i32.shr_u
            (call $texel (local.get $b) (global.get $hface) (global.get $htu) (global.get $htv)) (i32.const 24))))))
        (return (local.get $b)))
      (local.set $pb (local.get $b))
      (br $l))
    (i32.const 0))

  ;; ------------------------------------------------------------ iluminación
  ;; ¿tapa la celda vecina (du, dv) en el plano de la cara?
  (func $nbs (param $du i32) (param $dv i32) (result i32)
    (if (result i32) (i32.eqz (global.get $hside))
      (then (call $occl (global.get $cx) (i32.add (global.get $cy) (local.get $dv)) (i32.add (global.get $cz) (local.get $du))))
      (else (if (result i32) (i32.eq (global.get $hside) (i32.const 1))
        (then (call $occl (i32.add (global.get $cx) (local.get $du)) (global.get $cy) (i32.add (global.get $cz) (local.get $dv))))
        (else (call $occl (i32.add (global.get $cx) (local.get $du)) (i32.add (global.get $cy) (local.get $dv)) (global.get $cz)))))))

  (func $corner (param $s1 i32) (param $s2 i32) (param $c i32) (result f32)
    (if (result f32) (i32.and (local.get $s1) (local.get $s2))
      (then (f32.const 0))
      (else (f32.convert_i32_s (i32.sub (i32.const 3) (i32.add (local.get $s1) (i32.add (local.get $s2) (local.get $c))))))))

  ;; oclusión ambiental suave: 0 (rincón) .. 3 (abierto), interpolada
  (func $ao (result f32)
    (local $l i32) (local $r i32) (local $d i32) (local $u i32)
    (global.set $cx (global.get $hx)) (global.set $cy (global.get $hy)) (global.set $cz (global.get $hz))
    (if (i32.eqz (global.get $hside)) (then (global.set $cx (i32.sub (global.get $hx) (global.get $hstep)))))
    (if (i32.eq (global.get $hside) (i32.const 1)) (then (global.set $cy (i32.sub (global.get $hy) (global.get $hstep)))))
    (if (i32.eq (global.get $hside) (i32.const 2)) (then (global.set $cz (i32.sub (global.get $hz) (global.get $hstep)))))
    (local.set $l (call $nbs (i32.const -1) (i32.const 0)))
    (local.set $r (call $nbs (i32.const 1) (i32.const 0)))
    (local.set $d (call $nbs (i32.const 0) (i32.const -1)))
    (local.set $u (call $nbs (i32.const 0) (i32.const 1)))
    (call $lerp
      (call $lerp (call $corner (local.get $l) (local.get $d) (call $nbs (i32.const -1) (i32.const -1)))
                  (call $corner (local.get $r) (local.get $d) (call $nbs (i32.const 1) (i32.const -1)))
                  (global.get $hu))
      (call $lerp (call $corner (local.get $l) (local.get $u) (call $nbs (i32.const -1) (i32.const 1)))
                  (call $corner (local.get $r) (local.get $u) (call $nbs (i32.const 1) (i32.const 1)))
                  (global.get $hu))
      (global.get $hv)))

  ;; color iluminado del punto tocado por el último trace.
  ;; q = 1: con sombras y oclusión; q = 0: barato (reflejos)
  (func $shade (param $b i32) (param $q i32) (result i32)
    (local $c i32) (local $nx f32) (local $ny f32) (local $nz f32) (local $ndl f32) (local $sun f32)
    (local $amb f32) (local $aof f32) (local $ox f32) (local $oy f32) (local $oz f32)
    (local.set $c (call $texel (local.get $b) (global.get $hface) (global.get $htu) (global.get $htv)))
    (if (i32.eqz (global.get $hside)) (then (local.set $nx (f32.convert_i32_s (i32.sub (i32.const 0) (global.get $hstep))))))
    (if (i32.eq (global.get $hside) (i32.const 1)) (then (local.set $ny (f32.convert_i32_s (i32.sub (i32.const 0) (global.get $hstep))))))
    (if (i32.eq (global.get $hside) (i32.const 2)) (then (local.set $nz (f32.convert_i32_s (i32.sub (i32.const 0) (global.get $hstep))))))
    (local.set $ndl (f32.max (f32.const 0)
      (f32.add (f32.add (f32.mul (local.get $nx) (global.get $LX)) (f32.mul (local.get $ny) (global.get $LY)))
               (f32.mul (local.get $nz) (global.get $LZ)))))
    ;; cielo: más luz desde arriba
    (local.set $amb (f32.add (f32.const 0.46) (f32.mul (f32.const 0.12) (local.get $ny))))
    (local.set $aof (f32.const 1))
    (local.set $sun (local.get $ndl))
    (if (local.get $q) (then
      (local.set $aof (f32.add (f32.const 0.5) (f32.mul (f32.const 0.1667) (call $ao))))
      (if (f32.gt (local.get $ndl) (f32.const 0)) (then
        (local.set $ox (f32.add (global.get $hpx) (f32.mul (local.get $nx) (f32.const 0.002))))
        (local.set $oy (f32.add (global.get $hpy) (f32.mul (local.get $ny) (f32.const 0.002))))
        (local.set $oz (f32.add (global.get $hpz) (f32.mul (local.get $nz) (f32.const 0.002))))
        (if (call $trace (local.get $ox) (local.get $oy) (local.get $oz)
                         (global.get $LX) (global.get $LY) (global.get $LZ) (f32.const 40) (i32.const 2))
          (then (local.set $sun (f32.const 0))))))))
    (call $mulc (local.get $c)
      (f32.mul (local.get $aof) (f32.add (f32.mul (local.get $amb) (f32.const 0.95)) (f32.mul (local.get $sun) (f32.const 0.98))))
      (f32.mul (local.get $aof) (f32.add (f32.mul (local.get $amb) (f32.const 1.02)) (f32.mul (local.get $sun) (f32.const 0.92))))
      (f32.mul (local.get $aof) (f32.add (f32.mul (local.get $amb) (f32.const 1.2)) (f32.mul (local.get $sun) (f32.const 0.8))))))

  ;; ------------------------------------------------------------------ cielo
  ;; degradado (sirve también como color de la niebla)
  (func $fogc (param $dy f32) (result i32)
    (local $k f32)
    (local.set $k (f32.sqrt (call $clamp (local.get $dy) (f32.const 0) (f32.const 1))))
    (call $rgb (call $lerp (f32.const 188) (f32.const 72) (local.get $k))
               (call $lerp (f32.const 216) (f32.const 128) (local.get $k))
               (call $lerp (f32.const 248) (f32.const 222) (local.get $k))))

  (func $sky (param $dx f32) (param $dy f32) (param $dz f32) (result i32)
    (local $c i32) (local $s f32) (local $g f32) (local $t f32) (local $x f32) (local $z f32) (local $i i32)
    (local.set $c (call $fogc (local.get $dy)))
    ;; sol y halo
    (local.set $s (f32.max (f32.const 0)
      (f32.add (f32.add (f32.mul (local.get $dx) (global.get $LX)) (f32.mul (local.get $dy) (global.get $LY)))
               (f32.mul (local.get $dz) (global.get $LZ)))))
    (local.set $g (local.get $s))
    (local.set $i (i32.const 0))
    (block $pd (loop $pl
      (br_if $pd (i32.ge_s (local.get $i) (i32.const 7)))
      (local.set $g (f32.mul (local.get $g) (local.get $g)))
      (local.set $i (i32.add (local.get $i) (i32.const 1)))
      (br $pl)))
    (local.set $c (call $mixc (local.get $c) (i32.const 0xffb4e6ff) (f32.min (f32.const 0.6) (f32.mul (local.get $g) (f32.const 0.9)))))
    (if (f32.gt (local.get $s) (f32.const 0.9985))
      (then (return (call $rgb (f32.const 255) (f32.const 252) (f32.const 235)))))
    ;; nubes cúbicas en un plano a y = 100 que se desplazan con el tiempo
    (if (f32.gt (local.get $dy) (f32.const 0.03)) (then
      (local.set $t (f32.div (f32.sub (f32.const 100) (global.get $ey)) (local.get $dy)))
      (local.set $x (f32.add (f32.add (global.get $ex) (f32.mul (local.get $dx) (local.get $t))) (f32.mul (global.get $time) (f32.const 2))))
      (local.set $z (f32.add (global.get $ez) (f32.mul (local.get $dz) (local.get $t))))
      (if (f32.gt (call $noise (f32.convert_i32_s (call $ifloor (f32.mul (local.get $x) (f32.const 0.0833))))
                               (f32.convert_i32_s (call $ifloor (f32.mul (local.get $z) (f32.const 0.0833))))
                               (f32.const 3.2) (i32.add (global.get $seed) (i32.const 50)))
                  (f32.const 0.6))
        (then (local.set $c (call $mixc (local.get $c) (i32.const 0xfffcf8f6)
                (f32.mul (f32.const 0.88) (call $clamp (f32.sub (f32.const 1.6) (f32.div (local.get $t) (f32.const 450))) (f32.const 0) (f32.const 1)))))))))
    (local.get $c))

  ;; ----------------------------------------------------------------- render
  (func $fogk (param $t f32) (result f32)
    (call $smooth (call $clamp (f32.div (f32.sub (local.get $t) (f32.const 38)) (f32.const 38)) (f32.const 0) (f32.const 1))))

  ;; color de un rayo desde el ojo
  (func $pixel (param $dx f32) (param $dy f32) (param $dz f32) (result i32)
    (local $b i32) (local $c i32) (local $t f32) (local $hx i32) (local $hy i32) (local $hz i32) (local $hu f32) (local $hv f32)
    (local $px f32) (local $py f32) (local $pz f32) (local $nx f32) (local $nz f32) (local $rdx f32) (local $rdy f32) (local $rdz f32)
    (local $dot f32) (local $fr f32) (local $refl i32) (local $k f32)
    (local.set $b (call $trace (global.get $ex) (global.get $ey) (global.get $ez)
                               (local.get $dx) (local.get $dy) (local.get $dz) (global.get $MAXD) (global.get $uw)))
    ;; bajo el agua: todo teñido de azul
    (if (global.get $uw) (then
      (if (i32.eqz (local.get $b))
        (then (local.set $c (call $sky (local.get $dx) (local.get $dy) (local.get $dz))) (local.set $t (f32.const 20)))
        (else (local.set $t (global.get $ht)) (local.set $c (call $shade (local.get $b) (i32.const 1)))))
      (return (call $mixc (call $mulc (local.get $c) (f32.const 0.55) (f32.const 0.8) (f32.const 1))
                          (i32.const 0xff70421a)
                          (call $clamp (f32.add (f32.const 0.25) (f32.div (local.get $t) (f32.const 16))) (f32.const 0) (f32.const 1))))))
    (if (i32.eqz (local.get $b)) (then (return (call $sky (local.get $dx) (local.get $dy) (local.get $dz)))))
    (local.set $t (global.get $ht))
    (if (i32.eq (local.get $b) (i32.const 10)) (then
      ;; agua: normal con olas, reflejo + refracción mezclados por fresnel
      (local.set $px (global.get $hpx)) (local.set $py (global.get $hpy)) (local.set $pz (global.get $hpz))
      (local.set $nx (f32.add (f32.mul (f32.const 0.035) (call $sin (f32.add (f32.mul (local.get $px) (f32.const 1.9)) (f32.mul (global.get $time) (f32.const 1.6)))))
                              (f32.mul (f32.const 0.025) (call $sin (f32.add (f32.mul (local.get $pz) (f32.const 2.7)) (f32.add (local.get $px) (f32.mul (global.get $time) (f32.const 2.1))))))))
      (local.set $nz (f32.add (f32.mul (f32.const 0.035) (call $sin (f32.sub (f32.mul (local.get $pz) (f32.const 2.2)) (f32.mul (global.get $time) (f32.const 1.3)))))
                              (f32.mul (f32.const 0.025) (call $sin (f32.add (f32.mul (local.get $px) (f32.const 3.1)) (f32.sub (local.get $pz) (f32.mul (global.get $time) (f32.const 1.7))))))))
      ;; d·n con n ~ (nx, 1, nz)
      (local.set $dot (f32.add (f32.add (f32.mul (local.get $dx) (local.get $nx)) (local.get $dy)) (f32.mul (local.get $dz) (local.get $nz))))
      (local.set $rdx (f32.sub (local.get $dx) (f32.mul (f32.mul (f32.const 2) (local.get $dot)) (local.get $nx))))
      (local.set $rdy (f32.abs (f32.sub (local.get $dy) (f32.mul (f32.const 2) (local.get $dot)))))
      (local.set $rdz (f32.sub (local.get $dz) (f32.mul (f32.mul (f32.const 2) (local.get $dot)) (local.get $nz))))
      (local.set $k (f32.sub (f32.const 1) (f32.min (f32.const 1) (f32.abs (local.get $dot)))))
      (local.set $fr (f32.add (f32.const 0.04) (f32.mul (f32.const 0.96)
        (f32.mul (f32.mul (local.get $k) (local.get $k)) (f32.mul (f32.mul (local.get $k) (local.get $k)) (local.get $k))))))
      ;; reflejo
      (local.set $b (call $trace (local.get $px) (f32.add (local.get $py) (f32.const 0.002)) (local.get $pz)
                                 (local.get $rdx) (local.get $rdy) (local.get $rdz) (f32.const 40) (i32.const 1)))
      (local.set $refl (if (result i32) (local.get $b)
        (then (call $mixc (call $shade (local.get $b) (i32.const 0)) (call $fogc (local.get $rdy)) (call $fogk (global.get $ht))))
        (else (call $sky (local.get $rdx) (local.get $rdy) (local.get $rdz)))))
      ;; lo que hay bajo la superficie, más azul cuanto más hondo
      (local.set $b (call $trace (local.get $px) (f32.sub (local.get $py) (f32.const 0.002)) (local.get $pz)
                                 (f32.add (local.get $dx) (f32.mul (local.get $nx) (f32.const 0.5))) (local.get $dy)
                                 (f32.add (local.get $dz) (f32.mul (local.get $nz) (f32.const 0.5))) (f32.const 24) (i32.const 1)))
      (local.set $c (if (result i32) (local.get $b)
        (then (call $mulc (call $shade (local.get $b) (i32.const 0)) (f32.const 0.62) (f32.const 0.86) (f32.const 1)))
        (else (i32.const 0xff6e3c14))))
      (local.set $k (if (result f32) (local.get $b)
        (then (f32.sub (f32.const 1) (f32.div (f32.const 1) (f32.add (f32.const 1) (f32.mul (global.get $ht) (f32.const 0.45))))))
        (else (f32.const 1))))
      (local.set $c (call $mixc (local.get $c) (i32.const 0xff6e3c14) (f32.mul (local.get $k) (f32.const 0.92))))
      (local.set $c (call $mixc (local.get $c) (local.get $refl) (f32.add (f32.const 0.12) (f32.mul (local.get $fr) (f32.const 0.88)))))
      (return (call $mixc (local.get $c) (call $fogc (local.get $dy)) (call $fogk (local.get $t))))))
    ;; bloque normal
    (local.set $hx (global.get $hx)) (local.set $hy (global.get $hy)) (local.set $hz (global.get $hz))
    (local.set $hu (global.get $hu)) (local.set $hv (global.get $hv))
    (local.set $c (call $shade (local.get $b) (i32.const 1)))
    ;; contorno del bloque apuntado
    (if (i32.and (global.get $tgt)
          (i32.and (i32.and (i32.eq (local.get $hx) (global.get $tx)) (i32.eq (local.get $hy) (global.get $ty)))
                   (i32.eq (local.get $hz) (global.get $tz))))
      (then (if (i32.or (i32.or (f32.lt (local.get $hu) (f32.const 0.025)) (f32.gt (local.get $hu) (f32.const 0.975)))
                        (i32.or (f32.lt (local.get $hv) (f32.const 0.025)) (f32.gt (local.get $hv) (f32.const 0.975))))
              (then (local.set $c (call $mulc (local.get $c) (f32.const 0.15) (f32.const 0.15) (f32.const 0.15)))))))
    (call $mixc (local.get $c) (call $fogc (local.get $dy)) (call $fogk (local.get $t))))

  (func $invert (param $x i32) (param $y i32)
    (local $a i32)
    (local.set $a (i32.add (global.get $FB)
      (i32.shl (i32.add (i32.mul (local.get $y) (global.get $W)) (local.get $x)) (i32.const 2))))
    (i32.store (local.get $a) (i32.xor (i32.load (local.get $a)) (i32.const 0x00ffffff))))

  ;; dibuja las filas y0, y0+ystep, ... (cada hilo hace las suyas)
  (func $render (export "render") (param $y0 i32) (param $ystep i32)
    (local $x i32) (local $y i32) (local $p i32) (local $i i32) (local $cxp i32) (local $cyp i32)
    (local $sx f32) (local $sy f32) (local $dx f32) (local $dy f32) (local $dz f32) (local $inv f32) (local $aspect f32)
    (local.set $aspect (f32.div (f32.convert_i32_s (global.get $W)) (f32.convert_i32_s (global.get $H))))
    (local.set $y (local.get $y0))
    (block $ydone (loop $yl
      (br_if $ydone (i32.ge_s (local.get $y) (global.get $H)))
      (local.set $p (i32.add (global.get $FB) (i32.shl (i32.mul (local.get $y) (global.get $W)) (i32.const 2))))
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
        (i32.store (local.get $p)
          (call $pixel (f32.mul (local.get $dx) (local.get $inv)) (f32.mul (local.get $dy) (local.get $inv)) (f32.mul (local.get $dz) (local.get $inv))))
        (local.set $p (i32.add (local.get $p) (i32.const 4)))
        (local.set $x (i32.add (local.get $x) (i32.const 1)))
        (br $xl)))
      (local.set $y (i32.add (local.get $y) (local.get $ystep)))
      (br $yl)))
    ;; punto de mira (solo en las filas de este hilo)
    (local.set $cxp (i32.shr_s (global.get $W) (i32.const 1)))
    (local.set $cyp (i32.shr_s (global.get $H) (i32.const 1)))
    (local.set $i (i32.const -5))
    (block $cdone (loop $cl
      (br_if $cdone (i32.gt_s (local.get $i) (i32.const 5)))
      (local.set $y (i32.add (local.get $cyp) (local.get $i)))
      (if (i32.eqz (i32.rem_s (i32.sub (local.get $cyp) (local.get $y0)) (local.get $ystep)))
        (then (call $invert (i32.add (local.get $cxp) (local.get $i)) (local.get $cyp))))
      (if (i32.and (i32.ne (local.get $i) (i32.const 0))
                   (i32.eqz (i32.rem_s (i32.sub (local.get $y) (local.get $y0)) (local.get $ystep))))
        (then (call $invert (local.get $cxp) (local.get $y))))
      (local.set $i (i32.add (local.get $i) (i32.const 1)))
      (br $cl))))

  ;; ----------------------------------------------------------------- juego
  (func $camera
    (local $sp f32) (local $cp f32)
    (global.set $syaw (call $sin (global.get $yaw)))
    (global.set $cyaw (call $cos (global.get $yaw)))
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
    (global.set $ez (global.get $pz))
    (global.set $uw (i32.eq (call $get (call $ifloor (global.get $ex)) (call $ifloor (global.get $ey)) (call $ifloor (global.get $ez)))
                            (i32.const 10))))

  (func $pick
    (global.set $tgt (i32.const 0))
    (if (call $trace (global.get $ex) (global.get $ey) (global.get $ez)
                     (global.get $fx) (global.get $fy) (global.get $fz) (f32.const 5) (i32.const 1))
      (then
        (global.set $tgt (i32.const 1))
        (global.set $tx (global.get $hx)) (global.set $ty (global.get $hy)) (global.set $tz (global.get $hz))
        (global.set $qx (global.get $hx)) (global.set $qy (global.get $hy)) (global.set $qz (global.get $hz))
        (if (i32.eqz (global.get $hside)) (then (global.set $qx (i32.sub (global.get $hx) (global.get $hstep)))))
        (if (i32.eq (global.get $hside) (i32.const 1)) (then (global.set $qy (i32.sub (global.get $hy) (global.get $hstep)))))
        (if (i32.eq (global.get $hside) (i32.const 2)) (then (global.set $qz (i32.sub (global.get $hz) (global.get $hstep))))))))

  (func $doedit (param $x i32) (param $y i32) (param $z i32) (param $b i32)
    (call $set (local.get $x) (local.get $y) (local.get $z) (local.get $b))
    (global.set $edit (i32.const 1))
    (global.set $edx (local.get $x)) (global.set $edy (local.get $y)) (global.set $edz (local.get $z)) (global.set $edb (local.get $b)))

  (func (export "fb") (result i32) (global.get $FB))

  (func (export "resize") (param $w i32) (param $h i32)
    (global.set $W (select (local.get $w) (i32.const 640) (i32.lt_s (local.get $w) (i32.const 640))))
    (global.set $H (select (local.get $h) (i32.const 360) (i32.lt_s (local.get $h) (i32.const 360)))))

  (func (export "teleport") (param $x f32) (param $y f32) (param $z f32) (param $yaw f32) (param $pitch f32)
    (global.set $px (local.get $x)) (global.set $py (local.get $y)) (global.set $pz (local.get $z))
    (global.set $yaw (local.get $yaw)) (global.set $pitch (local.get $pitch)) (global.set $vy (f32.const 0))
    (call $camera) (call $pick))

  ;; los hilos de render reciben aquí el estado del hilo principal
  (func (export "setcam") (param $x f32) (param $y f32) (param $z f32) (param $yaw f32) (param $pitch f32)
                          (param $time f32) (param $tgt i32) (param $tx i32) (param $ty i32) (param $tz i32)
    (global.set $px (local.get $x)) (global.set $py (local.get $y)) (global.set $pz (local.get $z))
    (global.set $yaw (local.get $yaw)) (global.set $pitch (local.get $pitch)) (global.set $time (local.get $time))
    (call $camera)
    (global.set $tgt (local.get $tgt))
    (global.set $tx (local.get $tx)) (global.set $ty (local.get $ty)) (global.set $tz (local.get $tz)))

  (func (export "init") (param $seed i32) (param $w i32) (param $h i32)
    (local $x i32) (local $z i32) (local $i i32)
    (global.set $seed (local.get $seed))
    (global.set $W (select (local.get $w) (i32.const 640) (i32.lt_s (local.get $w) (i32.const 640))))
    (global.set $H (select (local.get $h) (i32.const 360) (i32.lt_s (local.get $h) (i32.const 360))))
    (call $maketex)
    (call $gen)
    ;; aparecer en tierra firme cerca del centro
    (local.set $x (i32.const 64)) (local.set $z (i32.const 64))
    (block $found (loop $l
      (br_if $found (i32.ge_s (local.get $i) (i32.const 400)))
      (br_if $found (i32.and (i32.gt_s (call $top (local.get $x) (local.get $z)) (global.get $SEA))
                             (i32.eq (call $get (local.get $x) (call $top (local.get $x) (local.get $z)) (local.get $z)) (i32.const 1))))
      (local.set $i (i32.add (local.get $i) (i32.const 1)))
      (local.set $x (i32.add (i32.const 34) (i32.rem_u (call $hash (local.get $i) (i32.const 1) (global.get $seed)) (i32.const 60))))
      (local.set $z (i32.add (i32.const 34) (i32.rem_u (call $hash (local.get $i) (i32.const 2) (global.get $seed)) (i32.const 60))))
      (br $l)))
    (global.set $px (f32.add (f32.convert_i32_s (local.get $x)) (f32.const 0.5)))
    (global.set $pz (f32.add (f32.convert_i32_s (local.get $z)) (f32.const 0.5)))
    (global.set $py (f32.convert_i32_s (i32.add (call $top (local.get $x) (local.get $z)) (i32.const 1))))
    (global.set $vy (f32.const 0))
    (global.set $acc (f32.const 0))
    (global.set $yaw (f32.const 0.6))
    (global.set $pitch (f32.const -0.12))
    (call $camera))

  ;; lógica de un fotograma: entrada -> física -> acciones (sin dibujar)
  ;; act: 1 romper, 2 poner el bloque sel (1..9)
  (func $update (export "update") (param $dt f32) (param $mx f32) (param $mz f32) (param $jump i32)
                         (param $ldx f32) (param $ldy f32) (param $act i32) (param $sel i32)
    (local $n i32) (local $b i32)
    (global.set $edit (i32.const 0))
    (global.set $yaw (f32.sub (global.get $yaw) (f32.mul (local.get $ldx) (f32.const 0.0035))))
    (global.set $pitch (call $clamp (f32.sub (global.get $pitch) (f32.mul (local.get $ldy) (f32.const 0.0035)))
                                    (f32.const -1.55) (f32.const 1.55)))
    (global.set $syaw (call $sin (global.get $yaw)))
    (global.set $cyaw (call $cos (global.get $yaw)))
    (local.set $dt (call $clamp (local.get $dt) (f32.const 0) (f32.const 0.1)))
    (global.set $time (f32.add (global.get $time) (local.get $dt)))
    (global.set $acc (f32.add (global.get $acc) (local.get $dt)))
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
      (then (call $doedit (global.get $tx) (global.get $ty) (global.get $tz) (i32.const 0))
            (call $pick)))
    (if (i32.and (global.get $tgt)
          (i32.and (i32.eq (local.get $act) (i32.const 2))
                   (i32.and (i32.ge_s (local.get $sel) (i32.const 1)) (i32.le_s (local.get $sel) (i32.const 9)))))
      (then
        ;; solo en aire o agua
        (local.set $b (call $get (global.get $qx) (global.get $qy) (global.get $qz)))
        (if (i32.or (i32.eqz (local.get $b)) (i32.eq (local.get $b) (i32.const 10)))
          (then
            (call $set (global.get $qx) (global.get $qy) (global.get $qz) (local.get $sel))
            (if (call $collide (global.get $px) (global.get $py) (global.get $pz))
              (then (call $set (global.get $qx) (global.get $qy) (global.get $qz) (local.get $b)))
              (else (call $doedit (global.get $qx) (global.get $qy) (global.get $qz) (local.get $sel))))))
        (call $pick))))

  ;; un fotograma completo en un solo hilo
  (func (export "frame") (param $dt f32) (param $mx f32) (param $mz f32) (param $jump i32)
                         (param $ldx f32) (param $ldy f32) (param $act i32) (param $sel i32)
    (call $update (local.get $dt) (local.get $mx) (local.get $mz) (local.get $jump)
                  (local.get $ldx) (local.get $ldy) (local.get $act) (local.get $sel))
    (call $render (i32.const 0) (i32.const 1)))
)
