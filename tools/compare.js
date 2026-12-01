// Compares our offline file with a reference Mean Renko file for the same symbol and brick size.
// Usage: node compare.js EURUSD <referencePeriod> <ourPeriod> [liveSinceIsoUtc]
// Matches bricks by OHLC (LCS), then reports time and volume equality for bricks after liveSince.
const { history } = require("./hst");

const [sym, refPeriod, ourPeriod, liveSince] = process.argv.slice(2);
const liveFrom = liveSince ? Date.parse(liveSince) / 1e3 : 0;
const ref = history(`${sym}${refPeriod}.hst`);
const ours = history(`${sym}${ourPeriod}.hst`);
const d = ref.digits;
const iso = (t) => new Date(t * 1e3).toISOString().slice(5, 19);
const key = (b) => [b.o, b.h, b.l, b.c].map((x) => x.toFixed(d)).join("/");

// Our first 50 bricks are warm-up from the build start; the grid converges after them.
const R = ref.bars.slice(0, -1);
const U = ours.bars.slice(50, -1);
const from = Math.max(R[0].t, U[0].t) - 1;
const A = R.filter((b) => b.t >= from);
const B = U.filter((b) => b.t >= from && b.t <= R[R.length - 1].t + 1);

const n = A.length, m = B.length;
const dp = Array.from({ length: n + 1 }, () => new Uint16Array(m + 1));
for (let i = n - 1; i >= 0; i--)
  for (let j = m - 1; j >= 0; j--)
    dp[i][j] = key(A[i]) === key(B[j]) ? dp[i + 1][j + 1] + 1 : Math.max(dp[i + 1][j], dp[i][j + 1]);

const pairs = [], onlyRef = [], onlyOurs = [];
let i = 0, j = 0;
while (i < n && j < m) {
  if (key(A[i]) === key(B[j])) pairs.push([A[i++], B[j++]]);
  else if (dp[i + 1][j] >= dp[i][j + 1]) onlyRef.push(A[i++]);
  else onlyOurs.push(B[j++]);
}
while (i < n) onlyRef.push(A[i++]);
while (j < m) onlyOurs.push(B[j++]);

const live = pairs.filter(([a]) => a.t >= liveFrom);
const timeEq = live.filter(([a, b]) => a.t === b.t).length;
const volEq = live.filter(([a, b]) => a.v === b.v).length;
console.log(`${sym} reference M${refPeriod} vs ours M${ourPeriod}: ${n} reference bricks (${iso(A[0].t)} .. ${iso(A[n - 1].t)}), OHLC match ${pairs.length} (${((100 * pairs.length) / n).toFixed(1)}%), only reference ${onlyRef.length}, only ours ${onlyOurs.length}`);
if (liveFrom) console.log(`   since ${liveSince}: ${live.length} matched bricks, time exact ${timeEq}, volume exact ${volEq}`);
for (const b of onlyRef.slice(0, 3)) console.log("   only reference", iso(b.t), key(b), b.v);
for (const b of onlyOurs.slice(0, 3)) console.log("   only ours     ", iso(b.t), key(b), b.v);
const rL = ref.bars[ref.bars.length - 1], uL = ours.bars[ours.bars.length - 1];
console.log("   forming: reference", iso(rL.t), key(rL), rL.v, " ours", iso(uL.t), key(uL), uL.v);
