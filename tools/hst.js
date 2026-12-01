// Reads an MT4 HST v401 history file (148-byte header, 60-byte records).
const fs = require("fs");
const path = require("path");

function historyDir() {
  const dir = process.env.MT4_HISTORY;
  if (!dir) {
    console.error("Set MT4_HISTORY to the terminal's history\\<server> folder.");
    process.exit(2);
  }
  return dir;
}

function read(file) {
  const b = fs.readFileSync(file);
  const n = (b.length - 148) / 60;
  const bars = [];
  for (let i = 0; i < n; i++) {
    const o = 148 + i * 60;
    bars.push({
      t: Number(b.readBigInt64LE(o)),
      o: b.readDoubleLE(o + 8),
      h: b.readDoubleLE(o + 16),
      l: b.readDoubleLE(o + 24),
      c: b.readDoubleLE(o + 32),
      v: Number(b.readBigInt64LE(o + 40)),
      s: b.readInt32LE(o + 48),
      rv: Number(b.readBigInt64LE(o + 52)),
    });
  }
  const unused = [];
  for (let i = 0; i < 13; i++) unused.push(b.readInt32LE(96 + i * 4));
  return { digits: b.readInt32LE(84), period: b.readInt32LE(80), unused, bars };
}

const history = (name) => read(path.join(historyDir(), name));

module.exports = { read, history, historyDir };
