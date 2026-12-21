import { deflateSync } from "node:zlib";

export function sensor({ width = 19, height = 17, depth = 16, tiled = false, compression = 1, predictor = 1,
  orientation = 1, preview = false, crop, active, samples, jpeg, big = false, white, linear = false, calibration = [] } = {}) {
  const header = Buffer.alloc(4096);
  const put = (b, i, n, v) => big ? b.writeUIntBE(v, i, n) : b.writeUIntLE(v, i, n);
  header.write(big ? "MM" : "II");
  put(header, 2, 2, 42);
  put(header, 4, 4, 8);
  let extra = 1024;
  const directory = (offset, tags) => {
    put(header, offset, 2, tags.length);
    tags.sort((a, b) => a[0] - b[0]).forEach(([key, type, values], i) => {
      const pos = offset + 2 + 12 * i;
      const size = { 1: 1, 3: 2, 4: 4, 10: 8, 13: 4 }[type];
      put(header, pos, 2, key);
      put(header, pos + 2, 2, type);
      put(header, pos + 4, 4, values.length);
      let base = pos + 8;
      if (size * values.length > 4) {
        base = extra;
        put(header, pos + 8, 4, extra);
        extra += size * values.length;
      }
      values.forEach((v, j) => {
        if (type === 10) {
          put(header, base + 8 * j, 4, v >>> 0);
          put(header, base + 8 * j + 4, 4, 100);
        } else put(header, base + size * j, size, v);
      });
    });
  };
  const planes = linear ? 3 : 1;
  const blocks = [], offsets = [], lengths = [];
  const w = tiled ? 16 : width, h = tiled ? 16 : jpeg ? height : 5;
  let start = header.length;
  for (let y = 0; y < height; y += h) {
    for (let x = 0; x < width; x += w) {
      const rows = tiled ? h : Math.min(h, height - y);
      const rowBytes = Math.ceil(w * planes * depth / 8);
      const bytes = Buffer.alloc(rows * rowBytes);
      for (let j = 0; j < rows; j++) {
        const previous = [0, 0, 0];
        for (let i = 0; i < w * planes; i++) {
          const k = ((y + j) * width + x) * planes + i;
          const sample = samples?.[k] ?? (k * 31 + 149) % 1024;
          const value = (sample - (predictor === 2 ? previous[i % planes] : 0)) & ((1 << depth) - 1);
          previous[i % planes] = sample;
          if (depth === 16) put(bytes, j * rowBytes + i * 2, 2, value);
          else for (let bit = 0; bit < depth; bit++) {
            const p = i * depth + bit;
            bytes[j * rowBytes + (p >> 3)] |= ((value >> (depth - 1 - bit)) & 1) << (7 - (p & 7));
          }
        }
      }
      const block = jpeg ?? (compression === 1 ? bytes : deflateSync(bytes));
      blocks.push(block);
      offsets.push(start);
      lengths.push(block.length);
      start += block.length;
    }
  }
  const global = [[50706, 1, [1, 4, 0, 0]], [50721, 10, [324, -154, -50, -97, 188, 4, 6, -20, 106]], [274, 3, [orientation]]];
  const tags = [[256, 4, [width]], [257, 4, [height]], [258, 3, Array(planes).fill(depth)], [259, 3, [compression]],
    [262, 3, [linear ? 34892 : 32803]], [277, 3, [planes]], ...calibration, [317, 3, [predictor]],
    [50717, 4, Array.isArray(white) ? white : Array(planes).fill(white ?? (1 << depth) - 1)], [tiled ? 324 : 273, 4, offsets], [tiled ? 325 : 279, 4, lengths]];
  if (!linear) tags.push([33421, 3, [2, 2]], [33422, 1, [0, 1, 1, 2]]);
  if (tiled) tags.push([322, 4, [w]], [323, 4, [h]]);
  else tags.push([278, 4, [h]]);
  if (active) tags.push([50829, 4, active]);
  if (crop) tags.push([50719, 4, crop.slice(0, 2)], [50720, 4, crop.slice(2)]);
  if (preview) {
    directory(8, [...global, [254, 4, [1]], [262, 3, [2]], [330, 13, [512]]]);
    directory(512, tags);
  } else directory(8, [...global, ...tags]);
  return Buffer.concat([header, ...blocks]);
}
