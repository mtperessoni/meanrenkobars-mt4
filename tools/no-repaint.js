// Checks that every brick closed before a restart survives it unchanged, and that the
// current file keeps increasing times and every brick on the half-brick grid.
// Usage: node no-repaint.js <folder with copies of our .hst files taken before the restart>
const fs = require("fs");
const path = require("path");
const { read, history } = require("./hst");

const dir = process.argv[2];
let failed = false;
for (const f of fs.readdirSync(dir).filter((x) => x.endsWith(".hst"))) {
  const before = read(path.join(dir, f)).bars;
  const now = history(f);
  const d = now.digits;
  const b = now.bars;
  const key = (x) => [x.t, x.o.toFixed(d), x.h.toFixed(d), x.l.toFixed(d), x.c.toFixed(d), x.v, x.s, x.rv].join("/");
  const at = new Map(b.map((x, i) => [x.t, i]));
  const closed = before.slice(0, -1);
  let same = 0, trimmed = 0;
  const changed = [];
  for (const x of closed) {
    const i = at.get(x.t);
    if (i === undefined) trimmed++;
    else if (key(b[i]) === key(x)) same++;
    else changed.push([x, b[i]]);
  }
  const increasing = b.every((x, i) => i === 0 || x.t > b[i - 1].t);
  const brick = Math.round(Math.abs(b[1].c - b[1].o) * 10 ** d);
  const onGrid = b.slice(0, -1).every((x) => {
    const o = Math.round(x.o * 10 ** d), c = Math.round(x.c * 10 ** d);
    return Math.abs(c - o) === brick && o % (brick / 2) === 0 && c % (brick / 2) === 0;
  });
  if (changed.length || !increasing || !onGrid) failed = true;
  console.log(`${f}: closed before ${closed.length}, unchanged ${same}, changed ${changed.length}, trimmed ${trimmed}; now ${b.length} records, times increasing ${increasing}, on grid ${onGrid}`);
  for (const [x, y] of changed.slice(0, 3)) console.log("   changed", key(x), "->", key(y));
}
process.exit(failed ? 1 : 0);
