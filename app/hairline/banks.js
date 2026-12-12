/**
 * Banks: one block, two rows of four round keys. Only one row is up at a time;
 * the other is sunk flush in its collars. In the row that is up, the current
 * key stands tallest and bright and its neighbours step down from it. Pointing
 * at a key of the up row steps the choice along to it; pointing at the sunk
 * row sinks the one and raises the other four, staggered out from the pointer.
 * After the fourth key of each row sits the bank's lamp, one dot for the far
 * row and two for the near: pointing there levels the row (no key chosen).
 *
 * The slider is the position: 1-4 the far row's keys, 5 its lamp, 6-9 the near
 * row's keys, 10 its lamp. Rest is that position; the pointer previews another.
 *
 * The pattern: discrete items. One tween per key, a stagger by distance, and a
 * hit test on bands along the rows in the target pose (never the pose on
 * screen), the near row first, so a key rising under the pointer keeps it.
 */
const {
  Cam, circ, clamp, facing, fit, lerp, poly, prism, proj, r2, ringAt, rrect, unproj,
  tdone, tset, tval, tween, disposer, flatDot, mk, place, pointer, put, reflect, register, solid,
} = HL;

const DX = 24, DY = 36, R = 8, T = 14, LX = 94;          // column step, row step, key radius, block height, the lamps' x
const X0 = -16, X1 = 106, Y0 = -16, Y1 = DY + 16;        // the block's footprint
const SUNK = 1.2, STEPS = [18, 12, 9.5, 8.5], FLOOR = 8.5; // a key's height above the block: sunk, or by its distance from the chosen one
const STEP = 45, RH = 9;                                 // the stagger in ms, and a band's half-width in world units

/** A ring moved to stand on (x, y). */
const at = (ring, x, y) => ring.map((q) => ({ u: q.u + x, v: q.v + y, nu: q.nu, nv: q.nv }));
/** The slider's number as a state: b the row that is up, s the key chosen in it (4: none, the lamp). */
const decode = (v) => { const k = clamp(Math.round(v), 1, 10) - 1; return { b: k > 4 ? 1 : 0, s: k % 5 }; };
const same = (p, q) => (p && q ? p.b === q.b && p.s === q.s : p === q);
const caption = (p) => (p ? "AB"[p.b] + (p.s > 3 ? " clean" : p.s + 1) : "rest");
/** How high key i of row r stands in state st. The step down from the chosen key reaches a floor (rule 03). */
const height = (r, i, st) => (r !== st.b ? SUNK : st.s > 3 ? FLOOR : STEPS[Math.abs(i - st.s)]);

function mount({ stage, svg, read }, value) {
  const bag = disposer();
  let home = decode(value), act = null;

  // The camera is fitted to the block with its far row at full height, the tallest pose there is.
  const C = Cam(45, 0.5, 2);
  fit(C, [[X0, Y0, 0], [X1, Y0, 0], [X1, Y1, 0], [X0, Y1, 0], [X0, Y0, T + STEPS[0]], [X1, Y0, T + STEPS[0]]], 200, 160);
  const P = proj(C), front = facing(C);

  // back to front: the mirror, the block, what lies on its top, then the keys by x + y
  const g = mk("g", {}, svg);
  const outer = rrect(X0, Y0, X1, Y1, 11, 8), inner = rrect(X0 + 1.8, Y0 + 1.8, X1 - 1.8, Y1 - 1.8, 9.2, 8);
  reflect(svg, g, P, front, outer, 0, 12);
  put(solid(g), prism(P, front, outer, inner, 0, T));

  const keys = [], lamps = [];
  for (let r = 0; r < 2; r++) {
    for (let i = 0; i < 4; i++) {
      // the collar a key rides in: all that shows of a bore when its key is down
      mk("path", { d: poly(ringAt(P, at(circ(R + 2.6, 28), i * DX, r * DY), T)), class: "nf lo" }, g);
      keys.push({ r, i, ring: at(circ(R, 28), i * DX, r * DY), inner: at(circ(R - 1.6, 28), i * DX, r * DY), h: tween(height(r, i, home)), drawn: null });
    }
    // the bank's lamp, after its fourth key: one dot for the far row, two for the near
    for (let k = 0; k <= r; k++) {
      const el = flatDot(g, C, 1.5, "dot off");
      place(el, P(LX + (k - r / 2) * 6, r * DY, T));
      lamps.push({ r, el });
    }
  }
  keys.sort((a, b) => a.i * DX + a.r * DY - (b.i * DX + b.r * DY));
  for (const k of keys) k.el = solid(g);

  const B = register(stage, (_dt, now) => {
    let moving = false;
    for (const k of keys) {
      const h = r2(tval(k.h, now));
      if (h !== k.drawn) { k.drawn = h; put(k.el, prism(P, front, k.ring, k.inner, T, T + h)); }
      if (!tdone(k.h, now)) moving = true;
    }
    return moving;
  });
  bag.add(B.unregister);

  /** Sends every key to its place in state st, staggered out from column `from`, and moves the one bright mark. */
  function show(st, from) {
    const now = performance.now();
    for (const k of keys) {
      tset(k.h, height(k.r, k.i, st), now, Math.abs(k.i - from) * STEP);
      k.el.sil.classList.toggle("hi", k.r === st.b && k.i === st.s);
    }
    // a lamp is dim while its row is down, medium while it is up, and the bright mark when no key is chosen
    for (const l of lamps) {
      const up = l.r === st.b;
      l.el.classList.toggle("off", !up);
      l.el.classList.toggle("m", up && st.s < 4);
    }
    B.wake();
  }

  /**
   * What the point is over, as a state, or null. Each row is a band along its keys, from the block's top up to
   * where its keys can stand in the TARGET pose: full height for the row that is up, flush for the other. The
   * near row is asked first, as it is painted last. Nothing here reads a tween, so a moving key cannot flip it.
   */
  function hit([sx, sy]) {
    const st = act || home;
    for (const r of [1, 0]) {
      const top = st.b === r ? STEPS[0] : SUNK, y = r * DY;
      const a = unproj(C, sx, sy, T), b = unproj(C, sx, sy, T + top);
      if (y < a[1] - RH || y > b[1] + RH) continue;
      const t = clamp((y - a[1]) / (b[1] - a[1]), 0, 1), x = lerp(a[0], b[0], t);
      if (x < -DX / 2 || x > LX + RH) continue;
      if (x <= 3 * DX + RH + 1) return { b: r, s: clamp(Math.round(x / DX), 0, 3) };
      if (t * top <= 3) return { b: r, s: 4 }; // the lamp lies flat: only its own spot counts
    }
    return null;
  }

  /** Makes p the choice (null: back to the slider's position). The stagger spreads from the key picked, or the one let go. */
  function choose(p) {
    if (same(p, act)) return;
    const from = (p || act).s;
    act = p;
    show(p || home, from);
    read.textContent = caption(p);
  }

  show(home, home.s);
  bag.add(pointer(stage, { move: (p) => choose(hit(p)), leave: () => choose(null) }));
  bag.add(() => svg.replaceChildren());

  return {
    set: (v) => { home = decode(v); if (!act) show(home, home.s); },
    destroy: bag.dispose,
  };
}

hairline({
  name: "banks",
  means: "Two banks of four keys in one block: a tap steps along the row that is up, a hold sinks it and raises the other four.",
  rules: [1, 2, 5, 10],
  range: [1, 3, 10],
  tour: [[264, 162], [111, 149], [179, 172], null],
  mount,
});
