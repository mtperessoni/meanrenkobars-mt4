// Offline regression check: a line-by-line JS port of Engine.mqh plus the builder's
// timeframe cascade, run on the terminal's own history and compared by OHLC sequence with
// every reference Mean Renko file (<SYMBOL><period>.hst) of the given periods.
// Keep it in step with Engine.mqh.
// Usage: MT4_HISTORY=<history\server folder> node reference-check.js <period> [period...]
const fs = require("fs");
const path = require("path");
const { read, historyDir } = require("./hst");

const TFS = [1, 5, 15, 30, 60, 240, 1440, 10080];

function candles(dir, sym) {
  const out = [];
  let limit = Infinity;
  for (const tf of TFS) {
    let bars;
    try { bars = read(path.join(dir, `${sym}${tf}.hst`)).bars; } catch { continue; }
    for (const k of bars) {
      if (k.t >= limit) continue;
      if (tf !== 1 && k.t + tf * 60 > limit) continue;
      out.push(k);
    }
    limit = Math.min(limit, bars[0].t);
  }
  return out.sort((a, b) => a.t - b.t);
}

function engine(brick) {
  const half = brick / 2;
  const closed = [];
  let cur = null, last = 0, upd = [];
  const open = (o, t) => {
    cur = { t: last > 0 && t <= last ? last + 1 : t, o, h: o, l: o, c: o, v: 0 };
    last = cur.t;
  };
  const price = (p, t) => {
    if (!cur) open(Math.round(p / half) * half, t);
    for (;;) {
      const up = p > cur.o + brick, down = p < cur.o - brick;
      if (!up && !down) { cur.h = Math.max(cur.h, p); cur.l = Math.min(cur.l, p); cur.c = p; return; }
      const c = up ? cur.o + brick : cur.o - brick;
      if (up) cur.h = c; else cur.l = c;
      cur.c = c;
      upd.push(cur);
      open((cur.o + c) / 2, t);
    }
  };
  const candle = (k, pt) => {
    const P = (x) => Math.round(x / pt);
    const o = P(k.o), h = P(k.h), l = P(k.l), c = P(k.c);
    upd = [];
    price(o, k.t);
    if (c >= o) { price(l, k.t); price(h, k.t); } else { price(h, k.t); price(l, k.t); }
    price(c, k.t);
    const n = upd.length + 1, q = Math.floor(k.v / n);
    upd.forEach((b) => (b.v += q));
    cur.v += k.v - q * (n - 1);
    closed.push(...upd);
  };
  return { candle, closed };
}

function lcs(A, B) {
  const n = A.length, m = B.length;
  const dp = Array.from({ length: n + 1 }, () => new Uint16Array(m + 1));
  for (let i = n - 1; i >= 0; i--)
    for (let j = m - 1; j >= 0; j--)
      dp[i][j] = A[i] === B[j] ? dp[i + 1][j + 1] + 1 : Math.max(dp[i + 1][j], dp[i][j + 1]);
  return dp[0][0];
}

const periods = process.argv.slice(2);
if (!periods.length) {
  console.error("Usage: node reference-check.js <period> [period...]");
  process.exit(2);
}
const pattern = new RegExp(`^([A-Z]+)(${periods.join("|")})\\.hst$`);
const dir = historyDir();
let worst = 100;
for (const f of fs.readdirSync(dir).filter((x) => pattern.test(x))) {
  const sym = f.match(pattern)[1];
  const ref = read(path.join(dir, f));
  const d = ref.digits, pt = 10 ** -d;
  const ob = ref.bars;
  const brick = Math.round(Math.abs(ob[1].c - ob[1].o) / pt);
  const e = engine(brick);
  const src = candles(dir, sym);
  for (const k of src) e.candle(k, pt);
  // A running terminal writes its M1 history to disk late, so only judge reference bricks
  // the history on disk can explain.
  const covered = src[src.length - 1].t;
  const ours = e.closed.filter((b) => b.t >= ob[0].t - 7200 && b.t <= ob[ob.length - 1].t + 7200);
  const kO = (b) => [b.o, b.c, b.h, b.l].map((x) => x.toFixed(d)).join("/");
  const kU = (b) => [b.o, b.c, b.h, b.l].map((x) => (x * pt).toFixed(d)).join("/");
  const A = ob.slice(1, -1).filter((b) => b.t < covered).map(kO);
  const match = lcs(A, ours.map(kU));
  const pct = (100 * match) / A.length;
  worst = Math.min(worst, pct);
  console.log(`${f.padEnd(14)} brick ${brick} pts: ${match}/${A.length} reference bricks reproduced (${pct.toFixed(1)}%)`);
}
process.exit(worst >= 99 ? 0 : 1);
