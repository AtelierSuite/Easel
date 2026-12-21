import { floatFixtures, sensor } from "./dng.mjs";
import { compressedPDF, mappedPDF, pdfObjects, typePDF } from "./pdf.mjs";
// Smoke tests for the engine, in Node: makes, renders, saves and reopens
// documents. Pass paths to .psd, .pxd, .png or .jpg files to open them too.
//
//   node engine/tests/smoke.mjs [files...]

import { readFile } from "node:fs/promises";
import { fileURLToPath } from "node:url";
import { basename } from "node:path";
import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { zip } from "../../app/files.js";
import { Engine } from "../engine.js";

const web = fileURLToPath(new URL("../../", import.meta.url));
const wasm = await readFile(process.env.EASEL_WASM ?? `${web}build/easel-engine.wasm`);
const engine = await Engine.load(wasm, { stdout: () => {}, stderr: (line) => console.warn("[engine]", line) });

let failures = 0;
async function test(name, body) {
  const start = performance.now();
  try {
    await body();
    console.log(`ok   ${name} (${Math.round(performance.now() - start)} ms)`);
  } catch (error) {
    failures += 1;
    console.log(`FAIL ${name}\n     ${error.stack || error}`);
  }
}

function call(request, payload) {
  const result = engine.call(request, payload);
  assert.equal(result.response.ok, true, result.response.error);
  return result;
}

function pixel(bytes, width, x, y) {
  const i = (y * width + x) * 4;
  return [...bytes.subarray(i, i + 4)];
}

function near(actual, expected, tolerance = 2) {
  assert.ok(actual.every((v, i) => Math.abs(v - expected[i]) <= tolerance), `${actual} is not ${expected}`);
}

/** A picture's bytes as the page hands over what it decoded itself. */
function rawPixels(width, height, fill) {
  const bytes = new Uint8Array(17 + width * height * 4);
  bytes.set(new TextEncoder().encode("EaselRGBA"));
  new DataView(bytes.buffer).setUint32(9, width, true);
  new DataView(bytes.buffer).setUint32(13, height, true);
  for (let y = 0; y < height; y++) {
    for (let x = 0; x < width; x++) bytes.set(fill(x, y), 17 + (y * width + x) * 4);
  }
  return bytes;
}

await test("a new document renders its fill", () => {
  const { response } = call({ op: "new", width: 64, height: 48, fill: [1, 0, 0, 1] });
  assert.equal(response.width, 64);
  assert.equal(response.rows.length, 1);
  const { response: size, payload } = call({ op: "render", doc: response.doc });
  assert.equal(size.width, 64);
  near(pixel(payload, 64, 10, 10), [255, 0, 0, 255]);
});

let pictureDoc;
await test("a picture opens as one layer, upright", () => {
  const picture = rawPixels(40, 30, (x, y) => (y < 15 ? [0, 0, 255, 255] : [0, 255, 0, 128]));
  const { response } = call({ op: "open", name: "picture.heic" }, picture);
  pictureDoc = response.doc;
  assert.equal(response.width, 40);
  const { payload } = call({ op: "render", doc: response.doc });
  near(pixel(payload, 40, 5, 5), [0, 0, 255, 255]);
  near(pixel(payload, 40, 5, 25), [0, 255, 0, 128]);
});

let png;
await test("PNG round trip", () => {
  png = call({ op: "export", doc: pictureDoc, format: "png" }).payload;
  assert.deepEqual([...png.subarray(1, 4)], [0x50, 0x4e, 0x47]);
  const { response } = call({ op: "open", name: "again.png" }, png);
  const { payload } = call({ op: "render", doc: response.doc });
  near(pixel(payload, 40, 5, 5), [0, 0, 255, 255]);
  near(pixel(payload, 40, 5, 25), [0, 255, 0, 128]);
});

await test("a document knows whether it has changes to save", () => {
  const { response } = call({ op: "new", width: 16, height: 16, fill: [1, 1, 1, 1] });
  const doc = response.doc;
  assert.equal(response.edited, false);
  assert.deepEqual(response.losses, []);
  assert.equal(call({ op: "update", doc, id: response.rows[0].id, opacity: 0.5 }).response.edited, true);
  call({ op: "export", doc, format: "png" });
  assert.equal(call({ op: "saved", doc }).response.edited, false);
  call({ op: "close", doc });
});

await test("JPEG export reads back", () => {
  const jpeg = call({ op: "export", doc: pictureDoc, format: "jpeg" }).payload;
  assert.deepEqual([...jpeg.subarray(0, 2)], [0xff, 0xd8]);
  const { response } = call({ op: "open", name: "again.jpg" }, jpeg);
  const { payload } = call({ op: "render", doc: response.doc });
  near(pixel(payload, 40, 5, 5), [0, 0, 255, 255], 12);
});

await test("Photoshop round trip keeps layers and blend modes", () => {
  const { response } = call({ op: "new", width: 32, height: 32, fill: [1, 1, 1, 1] });
  const doc = response.doc;
  const layer = response.rows[0].id;
  call({ op: "update", doc, id: layer, opacity: 0.5, name: "Base" });
  const psd = call({ op: "export", doc, format: "psd" }).payload;
  assert.equal(new TextDecoder().decode(psd.subarray(0, 4)), "8BPS");
  const reopened = call({ op: "open", name: "round.psd" }, psd).response;
  assert.equal(reopened.width, 32);
  const base = reopened.rows.find((row) => row.name === "Base");
  assert.ok(base, `layers: ${reopened.rows.map((r) => r.name)}`);
  assert.ok(Math.abs(base.opacity - 0.5) < 0.01);
  const { payload } = call({ op: "render", doc: reopened.doc });
  near(pixel(payload, 32, 16, 16), [255, 255, 255, 128], 3);
});

await test("hiding a layer leaves the canvas clear", () => {
  const { response } = call({ op: "new", width: 16, height: 16, fill: [0, 0, 0, 1] });
  const updated = call({ op: "update", doc: response.doc, id: response.rows[0].id, visible: false }).response;
  assert.equal(updated.rows[0].visible, false);
  const { payload } = call({ op: "render", doc: response.doc });
  near(pixel(payload, 16, 8, 8), [0, 0, 0, 0]);
});

await test("thumbnails and smaller renders", () => {
  const { response } = call({ op: "new", width: 400, height: 200, fill: [0, 0.5, 1, 1] });
  const small = call({ op: "render", doc: response.doc, maxSize: 100 });
  assert.equal(small.response.width, 100);
  assert.equal(small.response.height, 50);
  const thumb = call({ op: "thumbnail", doc: response.doc, layer: response.rows[0].id, size: 48 });
  assert.equal(thumb.response.width, 48);
  near(pixel(thumb.payload, 48, 10, 10), [0, 128, 255, 255], 3);
});

await test("an Easel package round trip", () => {
  const zip = call({ op: "export", doc: pictureDoc, format: "easel" }).payload;
  assert.deepEqual([...zip.subarray(0, 2)], [0x50, 0x4b]);
  const { response } = call({ op: "open", name: "copy.easel" }, zip);
  assert.equal(response.width, 40);
  const { payload } = call({ op: "render", doc: response.doc });
  near(pixel(payload, 40, 5, 5), [0, 0, 255, 255]);
});

await test("the sample draws its effects, filters and adjustment", () => {
  const { response } = call({ op: "sample" });
  assert.equal(response.rows.length, 8);
  const { payload } = call({ op: "render", doc: response.doc });
  // The badge's middle is blue, and its drop shadow darkens the sky below right of it.
  const badge = pixel(payload, 1200, 220, 220);
  assert.ok(badge[2] > 200 && badge[0] < 100, `badge ${badge}`);
  const shadow = pixel(payload, 1200, 300, 330), sky = pixel(payload, 1200, 300, 420);
  assert.ok(shadow[0] + shadow[1] + shadow[2] < sky[0] + sky[1] + sky[2], `shadow ${shadow}, sky ${sky}`);
  // The hills' blur softens their top edge.
  const edge = pixel(payload, 1200, 600, 540);
  assert.ok(edge[1] > 60 && edge[1] < 200, `edge ${edge}`);
});

await test("painting, filling, undo and redo", () => {
  const { response } = call({ op: "new", width: 64, height: 64, fill: [1, 1, 1, 1] });
  const doc = response.doc, layer = response.rows[0].id;
  const painted = call({ op: "stroke", doc, layer, kind: "paint", points: [8, 32, 1, 56, 32, 1], size: 8, color: [0, 0, 1, 1] }).response;
  assert.equal(painted.canUndo, true);
  near(pixel(call({ op: "render", doc }).payload, 64, 32, 32), [0, 0, 255, 255]);
  call({ op: "fill", doc, layer, x: 32, y: 8, color: [1, 0, 0, 1], tolerance: 0.1 });
  const filled = call({ op: "render", doc }).payload;
  near(pixel(filled, 64, 32, 8), [255, 0, 0, 255]);
  near(pixel(filled, 64, 32, 32), [0, 0, 255, 255]);
  call({ op: "stroke", doc, layer, kind: "erase", points: [32, 0, 1, 32, 63, 1], size: 6 });
  near(pixel(call({ op: "render", doc }).payload, 64, 32, 16), [0, 0, 0, 0]);
  call({ op: "undo", doc });
  call({ op: "undo", doc });
  const undone = call({ op: "render", doc }).payload;
  near(pixel(undone, 64, 32, 8), [255, 255, 255, 255]);
  near(pixel(undone, 64, 32, 32), [0, 0, 255, 255]);
  const redone = call({ op: "redo", doc }).response;
  assert.equal(redone.canRedo, true);
  near(pixel(call({ op: "render", doc }).payload, 64, 32, 8), [255, 0, 0, 255]);
});

await test("soft strokes paint and erase", () => {
  const { response } = call({ op: "new", width: 64, height: 64, fill: [1, 1, 1, 1] });
  const doc = response.doc, layer = response.rows[0].id;
  call({ op: "stroke", doc, layer, kind: "paint", points: [8, 16, 1, 56, 16, 1], size: 12, softness: 0.5, color: [0, 0, 1, 1] });
  call({ op: "stroke", doc, layer, kind: "erase", points: [8, 48, 1, 56, 48, 1], size: 12, softness: 0.5 });
  const { payload } = call({ op: "render", doc });
  const painted = pixel(payload, 64, 32, 16), erased = pixel(payload, 64, 32, 48);
  assert.ok(painted[2] > 200 && painted[0] < 120, `painted ${painted}`);
  assert.ok(erased[3] < 100, `erased ${erased}`);
});

await test("a selection confines painting, and clearing empties it", () => {
  const { response } = call({ op: "new", width: 64, height: 64, fill: [1, 1, 1, 1] });
  const doc = response.doc, layer = response.rows[0].id;
  const selected = call({ op: "select", doc, shape: "rectangle", rect: [0, 0, 32, 64] }).response;
  assert.match(selected.selection, /^M0 0/);
  call({ op: "stroke", doc, layer, points: [4, 32, 1, 60, 32, 1], size: 10, color: [1, 0, 0, 1] });
  let picture = call({ op: "render", doc }).payload;
  near(pixel(picture, 64, 16, 32), [255, 0, 0, 255]);
  near(pixel(picture, 64, 48, 32), [255, 255, 255, 255]);
  call({ op: "select", doc, shape: "invert" });
  call({ op: "clear", doc, layer });
  picture = call({ op: "render", doc }).payload;
  near(pixel(picture, 64, 48, 8), [0, 0, 0, 0]);
  near(pixel(picture, 64, 16, 8), [255, 255, 255, 255]);
  assert.equal(call({ op: "select", doc, shape: "none" }).response.selection, null);
});

await test("move, gradient, shape, text and crop", () => {
  const { response } = call({ op: "new", width: 64, height: 64, fill: [1, 1, 1, 1] });
  const doc = response.doc, layer = response.rows[0].id;
  call({ op: "gradient", doc, layer, line: [0, 0, 64, 0], stops: [0, 0, 0, 0, 1, 1, 0, 0, 1, 1] });
  let picture = call({ op: "render", doc }).payload;
  assert.ok(pixel(picture, 64, 4, 32)[2] < 40 && pixel(picture, 64, 60, 32)[2] > 200);
  const shape = call({ op: "shape", doc, layer, shape: "rectangle", line: [10, 10, 30, 30], color: [1, 0, 0, 1] }).response;
  assert.equal(shape.rows.find((row) => row.id === shape.added).type, "vector");
  near(pixel(call({ op: "render", doc }).payload, 64, 20, 20), [255, 0, 0, 255]);
  call({ op: "move", doc, layer: shape.added, dx: 20, dy: 0 });
  picture = call({ op: "render", doc }).payload;
  near(pixel(picture, 64, 40, 20), [255, 0, 0, 255]);
  assert.equal(call({ op: "hit", doc, x: 40, y: 20 }).response.layer, shape.added);
  const text = call({ op: "text", doc, layer, x: 32, y: 50, string: "Hi", color: [0, 0, 0, 1] }).response;
  assert.equal(text.rows.find((row) => row.id === text.added).type, "text");
  assert.equal(call({ op: "hit", doc, x: 32, y: 50, text: true }).response.string, "Hi");
  const cropped = call({ op: "crop", doc, rect: [8, 8, 40, 30] }).response;
  assert.equal(cropped.width, 40);
  assert.equal(cropped.height, 30);
});

await test("retouching strokes change only where they're drawn", () => {
  const stripes = () => rawPixels(64, 64, (x) => (x % 2 ? [255, 255, 255, 255] : [0, 0, 0, 255]));
  const strokes = [
    { kind: "blur" }, { kind: "mosaic" }, { kind: "motionBlur", angle: 0 }, { kind: "heal" }, { kind: "liquify" },
    { kind: "smudge" }, { kind: "tone", tone: "burn" }, { kind: "clone", dx: 1, dy: 0 },
  ];
  for (const stroke of strokes) {
    const { response } = call({ op: "open", name: "stripes.png" }, stripes());
    const before = call({ op: "render", doc: response.doc }).payload;
    call({ op: "stroke", doc: response.doc, layer: response.rows[0].id, points: [4, 32, 1, 60, 32, 1], size: 16, ...stroke });
    const after = call({ op: "render", doc: response.doc }).payload;
    const changed = (y) => [...Array(64).keys()].some((x) => pixel(after, 64, x, y)[0] !== pixel(before, 64, x, y)[0]);
    assert.ok(changed(32), `${stroke.kind} changed nothing`);
    assert.ok(!changed(4), `${stroke.kind} changed too much`);
  }
});

await test("the canvas's parts: the layer painted stands alone, the rest flattened", () => {
  const { response } = call({ op: "sample" });
  const doc = response.doc;
  // Top first: Vibrance, Title, Badge, the Sun group, Haze, Sun disc, Hills, Sky.
  const id = (name) => response.rows[["Vibrance", "Title", "Badge", "Sun", "Haze", "Sun disc", "Hills", "Sky"].indexOf(name)].id;
  // A tap passes over the adjustment on top to the badge seen there.
  assert.equal(call({ op: "hit", doc, x: 220, y: 220 }).response.layer, id("Badge"));
  // The adjustment on top flattens everything beneath it.
  assert.equal(call({ op: "canvas", doc, layer: id("Hills") }).response.parts.length, 1);
  call({ op: "update", doc, id: id("Vibrance"), visible: false });
  const { response: split, payload } = call({ op: "canvas", doc, layer: id("Hills"), maxSize: 600 });
  assert.equal(split.width, 600);
  assert.deepEqual(split.parts.map((part) => `${part.blendMode}${part.active ? "*" : ""}`), ["normal", "normal*", "normal", "multiply", "normal"]);
  assert.equal(payload.length, 600 * 400 * 4 * 5);
  const only = call({ op: "canvas", doc, layer: id("Hills"), maxSize: 600, only: "active" }).response;
  assert.deepEqual(only.rendered, [1]);
  assert.equal(only.key, split.key);
});

await test("a hidden or locked layer can't be painted on", () => {
  const { response } = call({ op: "new", width: 16, height: 16 });
  const doc = response.doc, layer = response.rows[0].id;
  call({ op: "update", doc, id: layer, locked: true });
  const result = engine.call({ op: "stroke", doc, layer, points: [8, 8, 1], size: 4 });
  assert.equal(result.response.ok, false);
});

await test("layers are added, copied, stacked, grouped, merged and deleted", () => {
  const { response } = call({ op: "new", width: 16, height: 16, fill: [1, 1, 1, 1] });
  const doc = response.doc, background = response.rows[0].id;
  const layers = (args) => call({ op: "layers", doc, ...args }).response;
  let r = layers({ action: "add", layer: background });
  const added = r.added;
  assert.equal(r.rows.length, 2);
  assert.equal(r.rows[0].id, added);
  r = layers({ action: "duplicate", layer: added });
  assert.equal(r.rows.length, 3);
  r = layers({ action: "moveBy", layer: added, offset: 1 });
  assert.equal(r.rows[0].id, added);
  r = layers({ action: "group", layer: added });
  const group = r.added;
  assert.equal(r.rows[0].kind, "group");
  assert.equal(r.groups.length, 1);
  r = layers({ action: "mergeGroup", group });
  assert.equal(r.groups.length, 0);
  assert.equal(r.rows.length, 3);
  r = layers({ action: "mergeDown", layer: r.added });
  assert.equal(r.rows.length, 2);
  r = layers({ action: "clip", layer: r.added, clipped: true });
  assert.equal(r.rows[0].clipped, true);
  r = layers({ action: "delete", layer: r.rows[0].id });
  assert.equal(r.rows.length, 1);
  assert.equal(engine.call({ op: "layers", doc, action: "delete", layer: background }).response.rows.length, 1);
  r = layers({ action: "addAdjustment", kind: "invert", layer: background });
  assert.equal(r.rows[0].type, "adjustment");
  assert.equal(r.rows[0].adjustment.kind, "invert");
  assert.ok(r.adjustmentKinds.flat().some((kind) => kind.id === "brightness"));
  const { payload } = call({ op: "render", doc });
  near(pixel(payload, 16, 4, 4), [0, 0, 0, 255]);
  call({ op: "update", doc, id: r.rows[0].id, fillOpacity: 0.5 });
});

await test("a mask hides where the brush paints and shows where the eraser does", () => {
  const { response } = call({ op: "new", width: 32, height: 32, fill: [1, 0, 0, 1] });
  const doc = response.doc, layer = response.rows[0].id;
  let r = call({ op: "layers", doc, action: "addMask", layer }).response;
  assert.equal(r.rows[0].masked, true);
  call({ op: "stroke", doc, layer, mask: true, kind: "paint", points: [16, 0, 1, 16, 32, 1], size: 10 });
  let { payload } = call({ op: "render", doc });
  near(pixel(payload, 32, 16, 16), [0, 0, 0, 0]);
  near(pixel(payload, 32, 2, 16), [255, 0, 0, 255]);
  call({ op: "stroke", doc, layer, mask: true, kind: "erase", points: [16, 0, 1, 16, 32, 1], size: 10 });
  ({ payload } = call({ op: "render", doc }));
  near(pixel(payload, 32, 16, 16), [255, 0, 0, 255]);
  assert.equal(engine.call({ op: "fill", doc, layer, mask: true, x: 1, y: 1 }).response.ok, false);
  call({ op: "layers", doc, action: "invertMask", layer });
  ({ payload } = call({ op: "render", doc }));
  near(pixel(payload, 32, 2, 16), [0, 0, 0, 0]);
  call({ op: "layers", doc, action: "enableMask", layer, enabled: false });
  ({ payload } = call({ op: "render", doc }));
  near(pixel(payload, 32, 2, 16), [255, 0, 0, 255]);
  r = call({ op: "layers", doc, action: "deleteMask", layer }).response;
  assert.equal(r.rows[0].masked, false);
});

await test("the pen draws a path, and its points move and go", () => {
  const { response } = call({ op: "new", width: 40, height: 40, fill: [1, 1, 1, 1] });
  const doc = response.doc, background = response.rows[0].id;
  const square = [[5, 5], [35, 5], [35, 35], [5, 35]].map(([x, y]) => ({ x, y, in: null, out: null, smooth: false }));
  let r = call({ op: "vector", doc, layer: background, action: "add", paths: [{ nodes: square, closed: true, fill: [0, 0, 1, 1], stroke: null, strokeWidth: 2 }] }).response;
  const layer = r.added;
  assert.equal(r.rows[0].type, "vector");
  let { payload } = call({ op: "render", doc });
  near(pixel(payload, 40, 20, 20), [0, 0, 255, 255]);
  let paths = call({ op: "paths", doc, layer }).response.paths;
  assert.equal(paths[0].nodes.length, 4);
  near([paths[0].nodes[2].x, paths[0].nodes[2].y], [35, 35], 0.01);
  paths[0].nodes[2] = { ...paths[0].nodes[2], x: 15, y: 15 };
  paths[0].nodes.pop();
  call({ op: "vector", doc, layer, action: "set", paths });
  ({ payload } = call({ op: "render", doc }));
  near(pixel(payload, 40, 30, 30), [255, 255, 255, 255]);
  paths = call({ op: "paths", doc, layer }).response.paths;
  assert.equal(paths[0].nodes.length, 3);
  near([paths[0].nodes[0].x, paths[0].nodes[0].y], [5, 5], 0.01);
  r = call({ op: "vector", doc, layer, action: "set", paths: [] }).response;
  assert.equal(r.rows.length, 1);
});

await test("paths take gradients, patterns, stroke styles and text, grow, outline and build", () => {
  const { response } = call({ op: "new", width: 60, height: 60, fill: [1, 1, 1, 1] });
  const doc = response.doc;
  const square = (x, y, s) => [[x, y], [x + s, y], [x + s, y + s], [x, y + s]].map(([x, y]) => ({ x, y, in: null, out: null, smooth: false }));
  const both = [square(5, 5, 30), square(20, 20, 30)].map((nodes) => ({ nodes, closed: true, fill: [1, 0, 0, 1], stroke: [0, 0, 0, 1], strokeWidth: 2 }));
  const layer = call({ op: "vector", doc, action: "add", paths: both }).response.added;
  const paths = () => call({ op: "paths", doc, layer }).response.paths;
  const pdf = Buffer.from(call({ op: "export", doc, format: "pdf", snapshot: true }).payload).toString("latin1");
  assert.match(pdf, /^%PDF-1.4/);
  assert.match(pdf, /B\*/);
  assert.match(pdf, /\/SMask/);
  for (const name of ["shapes.pdf", "illustration.ai"]) {
    const open = call({ op: "open", name }, Buffer.from(pdf, "latin1")).response;
    const vector = open.rows.find(row => row.type === "vector");
    assert.equal(open.rows.length, 2);
    assert.equal(call({ op: "paths", doc: open.doc, layer: vector.id }).response.paths.length, 2);
    near(pixel(call({ op: "render", doc: open.doc }).payload, 60, 12, 12), [255, 0, 0, 255]);
    call({ op: "close", doc: open.doc });
  }
  const xref = Number(pdf.match(/startxref\n(\d+)/)[1]);
  assert.equal(pdf.slice(xref, xref + 4), "xref");
  for (const [index, match] of [...pdf.slice(xref).matchAll(/(\d{10}) 00000 n/g)].entries()) {
    assert.ok(pdf.slice(Number(match[1])).startsWith((index + 1) + " 0 obj"));
  }
  const paint = (appearance) => call({ op: "vector", doc, layer, action: "style", path: 0, color: [0, 0, 1, 1], appearance, width: 1 });
  paint("fill");
  paint("stroke");
  near(pixel(call({ op: "render", doc }).payload, 60, 12, 12), [0, 0, 255, 255]);
  assert.match(new TextDecoder().decode(call({ op: "export", doc, format: "svg" }).payload), /#0000ff/i);
  paint("remove");
  paint("remove");
  near(pixel(call({ op: "render", doc }).payload, 60, 12, 12), [255, 0, 0, 255]);
  call({ op: "vector", doc, layer, action: "style", path: 0, gradient: "radial", angle: 30 });
  assert.equal(paths()[0].gradient.kind, "radial");
  assert.equal(paths()[0].gradient.angle, 30);
  call({ op: "vector", doc, layer, action: "style", path: 0, stops: [0, 1, 0, 0, 1, 0.5, 0, 1, 0, 1, 1, 0, 0, 1, 1] });
  assert.equal(paths()[0].gradient.stops.length, 3);
  assert.equal(paths()[1].gradient, null);
  call({ op: "vector", doc, layer, action: "style", pattern: "dots" });
  const exportSvg = () => new TextDecoder().decode(call({ op: "export", doc, format: "svg", snapshot: true }).payload);
  assert.match(exportSvg(), /<pattern [^>]*patternUnits="userSpaceOnUse"/);
  assert.match(exportSvg(), /<circle /);
  assert.equal(paths()[0].pattern, "dots");
  assert.equal(paths()[0].gradient, null);
  call({ op: "vector", doc, layer, action: "style", strokeStyle: { dash: "dashed", endArrow: "triangle" } });
  assert.equal(paths()[1].strokeStyle.dash, "dashed");
  call({ op: "vector", doc, layer, action: "style", path: 1, text: { string: "Hello" } });
  assert.match(exportSvg(), /<textPath xlink:href="#baseline[0-9]+" startOffset="0%">Hello<\/textPath>/);
  assert.match(exportSvg(), /fill="url\(#pattern[0-9]+\)"/);
  assert.equal(paths()[1].text.string, "Hello");
  assert.equal(paths()[1].stroke, null);
  call({ op: "vector", doc, layer, action: "style", path: 1, text: null });
  assert.equal(paths()[1].text, null);
  const faces = call({ op: "paths", doc, layer, faces: true }).response;
  assert.equal(faces.faces.length, 3);
  call({ op: "vector", doc, layer, action: "build", picked: faces.faces.map((_, i) => i) });
  assert.equal(paths().length, 1);
  const before = paths()[0].nodes.map((n) => n.x);
  call({ op: "vector", doc, layer, action: "offset", distance: 4 });
  assert.ok(Math.min(...paths()[0].nodes.map((n) => n.x)) < Math.min(...before));
  call({ op: "vector", doc, layer, action: "outline" });
  assert.equal(paths()[0].stroke, null);
});

await test("shapes combine exactly", () => {
  const { response } = call({ op: "new", width: 60, height: 60, fill: [1, 1, 1, 1] });
  const doc = response.doc;
  const square = (x, y, s) => [[x, y], [x + s, y], [x + s, y + s], [x, y + s]].map(([x, y]) => ({ x, y, in: null, out: null, smooth: false }));
  const both = [square(5, 5, 30), square(20, 20, 30)].map((nodes) => ({ nodes, closed: true, fill: [0, 0, 1, 1], stroke: null, strokeWidth: 1 }));
  const layer = call({ op: "vector", doc, action: "add", paths: both }).response.added;
  call({ op: "vector", doc, layer, action: "combine", operation: "subtract" });
  const { payload } = call({ op: "render", doc });
  near(pixel(payload, 60, 10, 10), [0, 0, 255, 255]);
  near(pixel(payload, 60, 27, 27), [255, 255, 255, 255]);
  near(pixel(payload, 60, 45, 45), [255, 255, 255, 255]);
  const nodes = call({ op: "paths", doc, layer }).response.paths[0].nodes;
  assert.equal(nodes.length, 6);
  const start = performance.now();
  const circle = Array.from({ length: 4 }, (_, i) => {
    const a = (i * Math.PI) / 2, k = 0.5523 * 20;
    const x = 30 + Math.cos(a) * 20, y = 30 + Math.sin(a) * 20;
    return { x, y, in: [x + Math.sin(a) * k, y - Math.cos(a) * k], out: [x - Math.sin(a) * k, y + Math.cos(a) * k], smooth: true };
  });
  const round = call({ op: "vector", doc, action: "add", paths: [{ nodes: circle, closed: true, fill: [1, 0, 0, 1], stroke: null, strokeWidth: 1 }] }).response.added;
  call({ op: "vector", doc, layer: round, action: "offset", distance: 5 });
  assert.ok(performance.now() - start < 3000);
  const grown = call({ op: "render", doc }).payload;
  near(pixel(grown, 60, 53, 30), [255, 0, 0, 255]);
  near(pixel(grown, 60, 57, 30), [255, 255, 255, 255]);
});

await test("brush tips paint, and symmetry mirrors the stroke", () => {
  const { response } = call({ op: "new", width: 40, height: 40, fill: [0, 0, 0, 0] });
  const doc = response.doc, layer = response.rows[0].id;
  call({ op: "stroke", doc, layer, kind: "paint", points: [5, 5, 1, 12, 12, 1], times: [0, 0.05], size: 6, color: [1, 0, 0, 1], tip: "chalk", symmetry: "both", dynamics: { taper: 0.2 } });
  const { payload } = call({ op: "render", doc });
  for (const [x, y] of [[8, 8], [31, 8], [8, 31], [31, 31]]) {
    const around = [-1, 0, 1].flatMap((dx) => [-1, 0, 1].map((dy) => pixel(payload, 40, x + dx, y + dy)[3]));
    assert.ok(Math.max(...around) > 0, `nothing painted near ${x}, ${y}`);
  }
  near(pixel(payload, 40, 20, 20), [0, 0, 0, 0]);
});

await test("a picture the page decoded stands in for its bytes", () => {
  const heic = new Uint8Array([0, 0, 0, 24, ...new TextEncoder().encode("ftypheic"), 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12]);
  let hash = 0x811c9dc5;
  for (const byte of heic) hash = Math.imul(hash ^ byte, 0x01000193) >>> 0;
  call({ op: "picture", key: `${heic.length}-${hash.toString(16)}` }, rawPixels(3, 2, () => [0, 0, 255, 255]));
  const { response } = call({ op: "open", name: "photo.heic" }, heic);
  assert.equal(response.width, 3);
  const { payload } = call({ op: "render", doc: response.doc });
  near(pixel(payload, 3, 1, 1), [0, 0, 255, 255]);
  assert.equal(engine.call({ op: "open", name: "photo.heic" }, heic).response.ok, false);
});

await test("transform bends a layer by its corners", () => {
  const { response } = call({ op: "new", width: 40, height: 40, fill: [1, 0, 0, 1] });
  const doc = response.doc, layer = response.rows[0].id;
  const handles = call({ op: "transform", doc, layer, action: "handles", mode: "distort" }).response;
  assert.deepEqual(handles.points, [0, 0, 40, 0, 40, 40, 0, 40]);
  assert.equal(call({ op: "transform", doc, layer, action: "handles", mode: "warp" }).response.points.length, 32);
  const points = [0, 0, 20, 0, 20, 20, 0, 20];
  const preview = call({ op: "transform", doc, layer, action: "preview", mode: "distort", points, maxSize: 20 });
  assert.equal(preview.response.width, 20);
  near(pixel(preview.payload, 20, 15, 15), [0, 0, 0, 0]);
  call({ op: "transform", doc, layer, action: "apply", mode: "distort", points });
  const { payload } = call({ op: "render", doc });
  near(pixel(payload, 40, 10, 10), [255, 0, 0, 255]);
  near(pixel(payload, 40, 30, 30), [0, 0, 0, 0]);
});

await test("a native-size region has the same pixels as the export", () => {
  const { payload } = call({ op: "region", doc: pictureDoc, x: 3, y: 13, width: 5, height: 6 });
  const whole = call({ op: "render", doc: pictureDoc }).payload;
  for (let y = 0; y < 6; y++) near(pixel(payload, 5, 1, y), pixel(whole, 40, 4, y + 13), 0);
});

await test("PDF gradient geometry and editable stops survive Illustrator and native copies", () => {
  const make = (kind, coords) => {
    const commands = "q 10 10 100 80 re W* n /Paint sh Q";
    return Buffer.from(pdfObjects([
      "<< /Type /Catalog /Pages 2 0 R >>",
      "<< /Type /Pages /Count 1 /Kids [3 0 R] >>",
      "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 120 100] /Resources << /Shading << /Paint 5 0 R >> >> /Contents 4 0 R >>",
      "<< /Length " + commands.length + " >>\nstream\n" + commands + "\nendstream",
      "<< /ShadingType " + kind + " /ColorSpace /DeviceRGB /Coords [" + coords + "] /Extend [true true] /Function 6 0 R >>",
      "<< /FunctionType 3 /Domain [0 1] /Functions [7 0 R 8 0 R] /Bounds [0.4] /Encode [0 1 0 1] >>",
      "<< /FunctionType 2 /Domain [0 1] /C0 [1 0 0] /C1 [0 1 0] /N 1 >>",
      "<< /FunctionType 2 /Domain [0 1] /C0 [0 1 0] /C1 [0 0 1] /N 1 >>",
    ]));
  };
  for (const [kind, coords] of [[2, "20 50 90 50"], [3, "30 50 0 30 50 60"]]) {
    let file = make(kind, coords);
    for (const name of ["gradient.ai", "gradient.easel.zip", "gradient.psd", "gradient.psb", "gradient.pdf"]) {
      const { doc, rows } = call({ op: "open", name }, file).response;
      assert.equal(rows[0].type, "vector");
      const [path] = call({ op: "paths", doc, layer: rows[0].id }).response.paths;
      assert.equal(path.gradient.kind, kind === 2 ? "linear" : "radial");
      assert.equal(path.gradient.stops.length, 3);
      assert.ok(Math.abs(path.gradient.stops[1].location - 0.4) < 1 / 4096);
      const image = call({ op: "render", doc }).payload;
      near(pixel(image, 120, 3, 50), [0, 0, 0, 0]);
      near(pixel(image, 120, kind === 2 ? 48 : 54, 50), [name.endsWith("ai") ? 0 : 255, 255, 0, 255], 8);
      if (name.endsWith("ai")) {
        call({ op: "vector", doc, layer: rows[0].id, path: 0, action: "style",
          stops: [0, 1, 0, 0, 1, 0.4, 1, 1, 0, 1, 1, 0, 0, 1, 1] });
      }
      near(pixel(image, 120, 99, 50), [0, 0, 255, 255]);
      const format = name.endsWith("ai") ? "easel" : name.endsWith("zip") ? "psd" : name.endsWith("psd") ? "psb" : "pdf";
      file = Buffer.from(call({ op: "export", doc, format, snapshot: true }).payload);
      if (format === "pdf") {
        assert.match(file.toString("latin1"), /\/FunctionType 3/);
        assert.doesNotMatch(file.toString("latin1"), /\/Subtype \/Image/);
      }
      call({ op: "close", doc });
    }
  }
  for (const coords of ["30 50 0 30 50 0", "30 50 0 30 50", "30 50 1 30 50 5"]) {
    assert.equal(engine.call({ op: "open", name: "bad.pdf" }, make(3, coords)).response.ok, false);
  }
});

await test("Illustrator paths retain custom dashes, phase and separate paint opacity in PDF", () => {
  const make = dash => {
    const commands = "q /Fade gs 1 0 0 rg 0 0 1 RG 4 w 2 J 2 j " + dash + " 10 10 80 80 re B* Q 100 20 10 10 re f";
    return Buffer.from(pdfObjects([
      "<< /Type /Catalog /Pages 2 0 R >>",
      "<< /Type /Pages /Count 1 /Kids [3 0 R] >>",
      "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 120 100] /Resources << /ExtGState << /Fade << /ca 0.25 /CA 0.5 >> >> >> /Contents 4 0 R >>",
      "<< /Length " + commands.length + " >>\nstream\n" + commands + "\nendstream",
    ]));
  };
  let file = make("[12 7 3 9] 2 d");
  for (const name of ["stroke.ai", "saved.pdf"]) {
    const { doc, rows } = call({ op: "open", name }, file).response;
    assert.equal(rows[0].type, "vector");
    const paths = call({ op: "paths", doc, layer: rows[0].id }).response.paths;
    assert.equal(paths[0].strokeStyle.cap, "square");
    assert.equal(paths[0].strokeStyle.join, "bevel");
    assert.equal(paths[0].strokeStyle.dash, "dashed");
    const image = call({ op: "render", doc }).payload;
    near(pixel(image, 120, 50, 50), [255, 0, 0, 64]);
    near(pixel(image, 120, 105, 75), [0, 0, 0, 255]);
    const svg = Buffer.from(call({ op: "export", doc, format: "svg", snapshot: true }).payload).toString();
    assert.match(svg, /stroke-dashoffset="2"/);
    file = Buffer.from(call({ op: "export", doc, format: "pdf", snapshot: true }).payload);
    const text = file.toString("latin1");
    assert.match(text, /12\.000000 7\.000000 3\.000000 9\.000000\] 2\.000000 d/);
    assert.match(text, /\/ca 0\.250000 \/CA 0\.500000/);
    assert.doesNotMatch(text, /\/Subtype \/Image/);
    call({ op: "close", doc });
  }
  for (const dash of ["[0 0] 0 d", "[-1 4] 0 d", "[2 3] -1 d", "[NaN 6] 0 d", "[1 2] 3 w"]) {
    assert.equal(engine.call({ op: "open", name: "bad.pdf" }, make(dash)).response.ok, false);
  }
});

await test("Compressed PDF and Illustrator objects retain editable type and reject bad indexes", () => {
  for (const predictor of [true, false]) {
    const name = predictor ? "drawing.ai" : "drawing.pdf";
    const opened = call({ op: "open", name }, compressedPDF({ predictor })).response;
    assert.equal(opened.rows.find(row => row.text).text.string, "Compressed");
    call({ op: "close", doc: opened.doc });
  }
  for (const options of [{ slot: 1 }, { slot: 4 }, { width: 9 }, { first: 65535 }]) {
    assert.equal(engine.call({ op: "open", name: "bad.pdf" }, compressedPDF(options)).response.ok, false);
  }
});

await test("PDF revisions keep the latest editable text and reject stale or cyclic references", () => {
  const original = compressedPDF().toString("latin1");
  const offset = Number(original.match(/startxref\n(\d+)/)[1]);
  const hybrid = original.slice(0, original.lastIndexOf("startxref"));
  const combined = hybrid + "xref\n1 1\n0000000000 00000 f \ntrailer\n<< /Root 1 0 R /Size 8 /XRefStm " +
    offset + " >>\nstartxref\n" + hybrid.length + "\n%%EOF";
  const commands = "BT /T 18 Tf 20 110 Td (Latest) Tj ET";
  const body = "\n4 0 obj\n<< /Length " + commands.length + " >>\nstream\n" + commands + "\nendstream\nendobj\n";
  function revision(source, record, prev) {
    const start = source.length + body.length;
    const entry = record ?? String(source.length + 1).padStart(10, "0") + " 00000 n ";
    return Buffer.from(source + body + "xref\n4 1\n" + entry + "\ntrailer\n<< /Size 8 /Prev " +
      (prev ?? source.match(/startxref\n(\d+)/)[1]) + " >>\nstartxref\n" + start + "\n%%EOF", "latin1");
  }
  for (const source of [original, combined, typePDF(commands.replace("Latest", "First")).toString()]) {
    const opened = call({ op: "open", name: "revised.ai" }, revision(source)).response;
    assert.equal(opened.rows.find(row => row.text).text.string, "Latest");
    call({ op: "close", doc: opened.doc });
  }
  for (const invalid of [revision(original, "0000000000 00001 f "), revision(original, null, original.length + body.length)]) {
    assert.equal(engine.call({ op: "open", name: "bad.pdf" }, invalid).response.ok, false);
  }
});

await test("PDF font maps decode ligatures, supplementary characters, arrays and East Asian collections", () => {
  const cmap = "2 beginbfchar <0001> <D83CDF38> <0002> <00660069> endbfchar " +
    "2 beginbfrange <0003> <0005> <0041> <0006> <0007> [<6771> <4EAC>] endbfrange";
  const input = mappedPDF("[<0001> 50 <000200030004000500060007>] TJ", cmap);
  const { doc, rows } = call({ op: "open", name: "glyphs.ai" }, input).response;
  assert.equal(rows[0].text.string, "🌸fiABC東京");
  assert.equal(rows[0].text.runs[0].length, 2);
  assert.equal(rows[0].text.runs[0].kerning, -0.05);
  call({ op: "update", doc, id: rows[0].id, text: { string: "大阪🌸" } });
  const archive = call({ op: "export", doc, format: "easel" }).payload;
  const copy = call({ op: "open", name: "edited.easel.zip" }, archive).response;
  assert.equal(copy.rows[0].text.string, "大阪🌸");
  call({ op: "close", doc: copy.doc });
  call({ op: "close", doc });
  for (const [collection, codes] of [["Japan1", "0C660BA4"], ["CNS1", "06070295"], ["GB1", "1ECC11CF"], ["Korea1", "10F11B0A"]]) {
    const file = mappedPDF("<" + codes + "> Tj", "", collection);
    const opened = call({ op: "open", name: "cid.pdf" }, file).response;
    assert.equal(opened.rows[0].text.string, "東中");
    call({ op: "close", doc: opened.doc });
  }
  const across = mappedPDF("<55E655E7> Tj", "1 beginbfrange <55E6> <55E7> <73FF> endbfrange");
  const range = call({ op: "open", name: "carry.pdf" }, across).response;
  assert.equal(range.rows[0].text.string, "\u73ff\u7400");
  call({ op: "close", doc: range.doc });
  const simple = mappedPDF("(A) Tj", "1 beginbfchar <41> <03A9> endbfchar", "Identity", true);
  const result = call({ op: "open", name: "custom.pdf" }, simple).response;
  assert.equal(result.rows[0].text.string, "Ω");
  call({ op: "close", doc: result.doc });
  for (const bad of [
    mappedPDF("<00> Tj", cmap), mappedPDF("<FF00> Tj", cmap), mappedPDF("<0001> Tj", "", "Unknown"),
    mappedPDF("<0001> Tj", "1 beginbfchar <0001> <D800> endbfchar"),
    mappedPDF("<0001> Tj", "1 beginbfrange <0001> <0002> [<0041>] endbfrange"),
    mappedPDF("<0001> Tj", "1 beginbfrange <0001> <FFFF> <0041> endbfrange"),
  ]) assert.equal(engine.call({ op: "open", name: "bad.pdf" }, bad).response.ok, false);
});

await test("PDF and AI type stays editable with escaped strings, kerning and baseline placement", () => {
  const input = typePDF("0 0 1 rg 2 2 5 5 re f 1 0 0 rg BT /T 18 Tf 24 TL 20 110 Td (Caf\\351 \\(A\\) \\200) Tj T* [(A) 80 <56>] TJ ET");
  for (const name of ["words.ai", "words.pdf"]) {
    const { doc, rows } = call({ op: "open", name }, input).response;
    assert.deepEqual(rows.map(r => r.type), ["text", "text", "vector"]);
    assert.equal(rows[1].text.string, "Café (A) €");
    assert.ok(rows[1].text.bold && rows[1].text.italic);
    assert.equal(rows[0].text.string, "AV");
    assert.equal(rows[0].text.runs[0].kerning, -0.08);
    call({ op: "update", doc, id: rows[1].id, text: { string: "New (copy) €" } });
    const file = Buffer.from(call({ op: "export", doc, format: "pdf" }).payload);
    assert.ok(file.includes(Buffer.from("/Helvetica-BoldOblique")));
    const copy = call({ op: "open", name: "edited.pdf" }, file).response;
    assert.equal(copy.rows[1].text.string, "New (copy) €");
    assert.equal(copy.rows[0].text.runs[0].kerning, -0.08);
    call({ op: "close", doc: copy.doc });
    call({ op: "close", doc });
  }
  for (const file of [typePDF("BT /T 12 Tf <GG> Tj ET"), typePDF("BT /T 12 Tf (abc) Tj ET", "Identity-H"),
    typePDF("BT /T 12 Tf (abc) Tj"), typePDF("BT /T 12 Tf 1 2 0 1 0 0 Tm (txt) Tj ET")]) {
    assert.equal(engine.call({ op: "open", name: "invalid.pdf" }, file).response.ok, false);
  }
});

await test("PDF and Illustrator pages open as separate clipped artboards", () => {
  const stream = value => `<< /Length ${value.length} >>\nstream\n${value}\nendstream`;
  const objects = [
    "<< /Type /Catalog /Pages 2 0 R >>",
    "<< /Type /Pages /Count 2 /Kids [3 0 R 4 0 R] /MediaBox [0 0 20 16] >>",
    "<< /Type /Page /Parent 2 0 R /Contents 5 0 R >>",
    "<< /Type /Pages /Count 1 /Kids [7 0 R] >>",
    stream("1 0 0 rg 0 0 30 16 re f"),
    stream("0 0 1 rg 10 0 10 16 re f"),
    "<< /Type /Page /Parent 4 0 R /Contents 6 0 R >>",
  ];
  const pdf = pdfObjects(objects);
  for (const name of ["pages.pdf", "pages.ai"]) {
    const { doc, width, height, boards, rows } = call({ op: "open", name }, Buffer.from(pdf)).response;
    assert.deepEqual([width, height], [40, 16]);
    assert.deepEqual(boards.map(b => b.name), ["PDF 1", "PDF 2"]);
    assert.equal(rows.filter(r => r.type === "vector").length, 2);
    const pixels = call({ op: "render", doc }).payload;
    near(pixel(pixels, width, 12, 8), [255, 0, 0, 255]);
    assert.equal(pixel(pixels, width, 25, 8)[3], 0);
    near(pixel(pixels, width, 35, 8), [0, 0, 255, 255]);
    call({ op: "close", doc });
  }
  const cycle = pdf.replace("[7 0 R]", "[2 0 R]");
  assert.equal(engine.call({ op: "open", name: "cycle.pdf" }, Buffer.from(cycle)).response.ok, false);
});

await test("PSB and SVG exports", () => {
  const psb = call({ op: "export", doc: pictureDoc, format: "psb" }).payload;
  assert.equal(psb[5], 2);
  assert.equal(call({ op: "open", name: "a.psb" }, psb).response.width, 40);
  const svg = call({ op: "export", doc: pictureDoc, format: "svg" }).payload;
  assert.match(new TextDecoder().decode(svg), /<svg[ >]/);
});

await test("Pixelmator Pro package and single file", () => {
  const database = execFileSync("python3", [web + "engine/tests/pxd.py"]);
  const bytes = zip([
    { path: "metadata.info", bytes: database },
    { path: "data/test-OriginalContentSource", bytes: png },
    { path: ".DS_Store", bytes: png },
  ]);
  for (const packaged of [true, false]) {
    const { response } = call({ op: "open", name: "test.pxd", package: packaged }, bytes);
    assert.equal(response.width, 40);
    assert.equal(response.rows[0].name, "Test");
    assert.ok(response.canExportPXD);
    call({ op: "update", doc: response.doc, id: response.rows[0].id, name: "Updated" });
    const patched = call({ op: "export", doc: response.doc, format: "pxd", snapshot: true }).payload;
    assert.equal(call({ op: "open", name: "copy.pxd" }, patched).response.rows[0].name, "Updated");
    near(pixel(call({ op: "render", doc: response.doc }).payload, 40, 10, 4), [0, 0, 255, 255]);
  }
});

await test("Pixelmator single-style text stays editable", () => {
  const database = execFileSync("python3", [web + "engine/tests/pxd.py", "--text"]);
  const bytes = zip([{ path: "metadata.info", bytes: database }]);
  const { doc, rows } = call({ op: "open", name: "title.pxd" }, bytes).response;
  const row = rows.find(item => item.type === "text");
  assert.equal(row.text.string, "Caption");
  call({ op: "update", doc, id: row.id, text: { string: "東京 🌸" } });
  const patched = call({ op: "export", doc, format: "pxd", snapshot: true }).payload;
  const copy = call({ op: "open", name: "title.pxd" }, patched).response;
  assert.equal(copy.rows.find(item => item.type === "text").text.string, "東京 🌸");
});

await test("Pixelmator text retains mixed styles through a second edit and a longer UTF-16 range", () => {
  const database = execFileSync("python3", [web + "engine/tests/pxd.py", "--text", "--styled"]);
  const input = zip([{ path: "metadata.info", bytes: database }]);
  const open = bytes => call({ op: "open", name: "title.pxd" }, bytes).response;
  const title = picture => picture.rows.find(row => row.type === "text");
  const save = doc => call({ op: "export", doc, format: "pxd", snapshot: true }).payload;
  const first = open(input);
  const id = title(first).id;
  assert.equal(title(first).text.fontSize, 18);
  const string = "A".repeat(130) + "🌸Z";
  call({ op: "update", doc: first.doc, id, text: { string, fontSize: 23, bold: true, color: [1, 0.25, 0, 1] } });
  call({ op: "layers", action: "textRun", doc: first.doc, layer: id, start: 130, length: 2,
    size: 1.5, italic: true, color: [0, 1, 0, 0.75] });
  const second = open(save(first.doc));
  const text = title(second).text;
  assert.equal(text.string, string);
  assert.equal(text.bold, true);
  assert.equal(text.fontSize, 23);
  assert.deepEqual(text.color, [1, 0.25, 0, 1]);
  assert.deepEqual(text.runs, [{ start: 130, length: 2, size: 1.5, italic: true, color: [0, 1, 0, 0.75] }]);
  const revised = "東京" + string;
  call({ op: "update", doc: second.doc, id: title(second).id, text: { string: revised } });
  const third = open(save(second.doc));
  assert.equal(title(third).text.string, revised);
  assert.deepEqual(title(third).text.runs, [{ ...text.runs[0], start: 132 }]);
  for (const { doc } of [first, second, third]) call({ op: "close", doc });
});

await test("Pixelmator compound curves and extended gradient endpoints survive edits", () => {
  const database = execFileSync("python3", [web + "engine/tests/pxd.py", "--shape", "--compound"]);
  let bytes = zip([{ path: "metadata.info", bytes: database }]);
  for (let pass = 0; pass < 3; pass++) {
    const { doc, rows } = call({ op: "open", name: "ring.pxd" }, bytes).response;
    const layer = rows.find(row => row.type === "vector").id;
    const paths = call({ op: "paths", doc, layer }).response.paths;
    assert.deepEqual(paths[0].gradient.stops.map(s => s.location), [0, 1]);
    const rendered = call({ op: "render", doc }).payload;
    near(pixel(rendered, 40, 20, 15), [0, 0, 0, 0]);
    near(pixel(rendered, 40, 12, 15), pass ? [0, 175, 80, 255] : [175, 0, 80, 255], 4);
    near(pixel(rendered, 40, 27, 15), pass ? [0, 80, 175, 255] : [80, 0, 175, 255], 4);
    if (pass === 0) {
      call({ op: "vector", doc, layer, action: "style", stops: [0, 0, 1, 0, 1, 1, 0, 0, 1, 1] });
    } else if (pass === 1) {
      paths[0].nodes[0].x += 2;
      call({ op: "vector", doc, layer, action: "set", paths });
    } else {
      near([paths[0].nodes[0].x], [12], 0.001);
    }
    bytes = call({ op: "export", doc, format: "pxd", snapshot: true }).payload.slice();
    call({ op: "close", doc });
  }
});

await test("Pixelmator paths stay editable after recolouring and moving a node", () => {
  const database = execFileSync("python3", [web + "engine/tests/pxd.py", "--shape"]);
  const bytes = zip([{ path: "metadata.info", bytes: database }]);
  const { doc, rows } = call({ op: "open", name: "triangle.pxd" }, bytes).response;
  const layer = rows.find(row => row.type === "vector").id;
  const paths = call({ op: "paths", doc, layer }).response.paths;
  near([paths[0].nodes[0].x, paths[0].nodes[0].y], [10, 20], 0.001);
  near(pixel(call({ op: "render", doc }).payload, 40, 12, 16), [255, 0, 0, 255]);
  paths[0].nodes[2].x = 20;
  paths[0].fill = [0, 1, 0, 1];
  call({ op: "vector", doc, layer, action: "set", paths });
  const patched = call({ op: "export", doc, format: "pxd", snapshot: true }).payload;
  const copy = call({ op: "open", name: "copy.pxd" }, patched).response;
  const saved = call({ op: "paths", doc: copy.doc, layer: copy.rows.find(row => row.type === "vector").id }).response.paths;
  near([saved[0].nodes[2].x, saved[0].nodes[2].y], [20, 10], 0.001);
  near(pixel(call({ op: "render", doc: copy.doc }).payload, 40, 20, 16), [0, 255, 0, 255]);
});

await test("editing adjustment settings, filter colours and shadow size", () => {
  const { doc, rows } = call({ op: "new", width: 32, height: 32 }).response;
  const layer = rows[0].id;
  const style = (data) => call({ op: "layers", action: "style", doc, layer, ...data });
  const read = (item, key) => item.fields.find((f) => f.key === key);
  style({ kind: "dropShadow", effect: true });
  style({ effectIndex: 0, field: "size", value: 17 });
  style({ kind: "gradientMap" });
  style({ filterIndex: 0, field: "shadowColor", value: [1, 0, 0, 1] });
  style({ filterIndex: 0, enabled: false });
  const bytes = call({ op: "export", format: "package", doc }).payload;
  const saved = call({ op: "open", name: "Styles.easel", package: true }, bytes).response;
  const { effects, filters } = call({ op: "styles", doc: saved.doc, layer: saved.rows[0].id }).response;
  assert.equal(read(effects[0], "size").value, 17);
  assert.deepEqual(read(filters[0], "shadowColor").color, [1, 0, 0, 1]);
  assert.equal(filters[0].enabled, false);
  assert.equal(style({ effectIndex: 0, remove: true }).response.rows[0].effects, 0);
  assert.equal(style({ filterIndex: 0, remove: true }).response.rows[0].filters, 0);
  for (const [kind, field] of [["levels", "gamma"], ["curves", "curve-2"], ["hsl", "shift-11"],
    ["colorBalance", "balance-1"], ["replaceColor", "shift-2"], ["lensCorrection", "fringing"]]) {
    const { added } = call({ op: "layers", action: "addAdjustment", doc, layer, kind }).response;
    const result = call({ op: "update", doc, id: added, field, value: 0.75 }).response;
    assert.equal(read(result.rows.find((row) => row.id === added).adjustment, field).value, 0.75, kind);
  }
});

await test("layer styles, snapshots, history, comps and artboards", () => {
  const { doc, rows } = call({ op: "new", width: 50, height: 40 }).response;
  const layer = rows[0].id;
  const change = (action, data = {}) => call({ op: "layers", doc, layer, action, ...data }).response;
  const styles = call({ op: "styles", doc, layer }).response;
  assert.equal(change("style", { look: true, kind: styles.looks[0].id }).rows[0].filters, 1);
  assert.equal(change("style", { effect: true, kind: "dropShadow" }).rows[0].effects, 1);
  const packageBytes = call({ op: "export", format: "package", doc }).payload;
  const reopened = call({ op: "open", name: "Saved.easel", package: true }, packageBytes);
  assert.equal(reopened.response.rows[0].effects, 1);
  const comp = change("capture").comps[0];
  call({ op: "update", doc, id: layer, visible: false });
  assert.equal(change("applyComp", { id: comp.id }).rows[0].visible, true);
  call({ op: "select", doc, shape: "rectangle", rect: [2, 3, 10, 11] });
  const board = change("board").boards[0];
  const bytes = call({ op: "board", doc, id: board.id }).payload;
  assert.equal(call({ op: "open", name: "board.png" }, bytes).response.width, 10);
  assert.equal(change("guide", { axis: "vertical", position: 4 }).guides[0].position, 4);
  assert.equal(change("swatch", { color: [1, 0, 0, 1] }).swatches.at(-1), "#FF0000");
  assert.equal(call({ op: "history", doc, index: 0 }).response.edited, false);
});

await test("layer counts include collapsed groups and group deletion keeps the last layer", () => {
  const { doc, rows } = call({ op: "new", width: 24, height: 24 }).response;
  const layer = rows[0].id;
  const change = (action, data = {}) => call({ op: "layers", doc, layer, action, ...data }).response;
  const group = change("group").added;
  assert.equal(change("deleteGroup", { group }).layerCount, 1);
  const other = change("add").added;
  const moved = change("moveToGroup", { layer: other, group: null });
  assert.equal(moved.rows[0].id, other);
  assert.equal(change("moveRow", { from: 0, to: 2 }).rows[1].groupID, group);
  change("moveToGroup", { layer: other, group: null });
  const collapsed = call({ op: "update", doc, id: group, expanded: false }).response;
  assert.equal(collapsed.rows.filter(r => r.kind === "layer").length, 1);
  assert.equal(collapsed.layerCount, 2);
  assert.equal(collapsed.groups[0].layerCount, 1);
  assert.equal(change("deleteGroup", { group }).rows[0].id, other);
});

await test("mask painting, lock enforcement and adjustment mask protection", () => {
  const { doc, rows } = call({ op: "new", width: 24, height: 24 }).response;
  const layer = rows[0].id;
  const change = (action, data = {}) => call({ op: "layers", doc, layer, action, ...data }).response;
  change("addMask");
  call({ op: "stroke", doc, layer, mask: true, points: [12, 12, 1], size: 12 });
  call({ op: "select", doc, shape: "rectangle", rect: [0, 0, 6, 6] });
  change("maskSelection", { reveal: false });
  near(pixel(call({ op: "render", doc }).payload, 24, 3, 3), [0, 0, 0, 0]);
  change("maskSelection", { reveal: true });
  near(pixel(call({ op: "render", doc }).payload, 24, 3, 3), [255, 255, 255, 255]);
  const preview = call({ op: "thumbnail", doc, layer, mask: true, size: 24 });
  near(pixel(preview.payload, 24, 12, 12), [0, 0, 0, 255]);
  change("enableMask", { enabled: false });
  near(pixel(call({ op: "render", doc }).payload, 24, 12, 12), [255, 255, 255, 255]);
  call({ op: "update", doc, id: layer, locked: true });
  for (const action of ["applyMask", "deleteMask", "enableMask", "invertMask"]) {
    assert.equal(engine.call({ op: "layers", doc, layer, action }).response.ok, false);
  }
  const adjustment = change("addAdjustment", { kind: "levels" }).added;
  for (const action of ["applyMask", "deleteMask"]) {
    const row = change(action, { layer: adjustment }).rows.find(r => r.id === adjustment);
    assert.equal(row.masked, true);
    assert.equal(row.type, "adjustment");
  }
});

await test("smart object contents stay separate until applied, survive saving and undo as one edit", () => {
  const { doc, rows } = call({ op: "new", width: 24, height: 24 }).response;
  const layer = call({ op: "layers", doc, layer: rows[0].id, action: "convertSmartObject" }).response.added;
  const open = (parent) => call({ op: "openSmartObject", doc: parent, layer }).response;
  const child = open(doc);
  call({ op: "layers", doc: child.doc, layer: child.rows[0].id, action: "add" });
  assert.equal(open(doc).layerCount, 1);
  const recovery = call({ op: "export", doc: child.doc, format: "easel", snapshot: true, parents: [{ doc, layer }] }).payload;
  const restored = call({ op: "open", name: "Recovered.easel" }, recovery).response;
  assert.equal(open(restored.doc).layerCount, 2);
  assert.equal(open(doc).layerCount, 1);
  call({ op: "updateSmartObject", doc, layer, child: child.doc });
  assert.equal(open(doc).layerCount, 2);
  const saved = call({ op: "export", format: "package", doc }).payload;
  const reopened = call({ op: "open", name: "Smart.easel", package: true }, saved).response;
  assert.equal(open(reopened.doc).layerCount, 2);
  call({ op: "undo", doc });
  assert.equal(open(doc).layerCount, 1);
});

await test("filters can be reordered and baked into a layer", () => {
  const { doc, rows } = call({ op: "new", width: 24, height: 24 }).response;
  const layer = rows[0].id;
  const change = (action, data = {}) => call({ op: "layers", doc, layer, action, ...data }).response;
  for (const kind of ["gradientMap", "levels"]) change("style", { kind });
  change("moveFilter", { from: 1, to: 0 });
  assert.deepEqual(call({ op: "styles", doc, layer }).response.filters.map(f => f.kind), ["levels", "gradientMap"]);
  assert.equal(change("rasterize").rows[0].filters, 0);
  assert.equal(call({ op: "undo", doc }).response.rows[0].filters, 2);
});

await test("cropped clipboard, export sizing and edits during save", () => {
  const { doc, rows } = call({ op: "new", width: 32, height: 24 }).response;
  const layer = rows[0].id;
  call({ op: "select", doc, shape: "rectangle", rect: [2, 4, 7, 9] });
  const copied = call({ op: "copy", doc, layer }).payload;
  const clip = call({ op: "open", name: "clip.png" }, copied).response;
  assert.deepEqual([clip.width, clip.height], [7, 9]);
  call({ op: "export", doc, format: "easel" });
  call({ op: "layers", doc, layer, action: "add" });
  const scaled = call({ op: "export", doc, format: "png", scale: 0.5, background: "white", snapshot: true }).payload;
  assert.equal(call({ op: "open", name: "small.png" }, scaled).response.width, 16);
  assert.equal(call({ op: "saved", doc }).response.edited, true);
  assert.equal(call({ op: "undo", doc }).response.edited, false);
});

await test("checkpoints, history branches, layer comps and artboards", () => {
  const { doc, rows } = call({ op: "new", width: 32, height: 24 }).response;
  const layer = rows[0].id;
  const change = (action, data = {}) => call({ op: "layers", doc, layer, action, ...data }).response;
  call({ op: "checkpoint", doc, name: "Start" });
  const comp = change("capture").comps[0].id;
  const board = change("board").boards[0].id;
  assert.equal(change("manage", { id: board, name: "A" }).boards[0].name, "A");
  assert.ok(call({ op: "board", doc, id: board }).payload.length);
  assert.equal(change("manage", { id: comp }).comps.length, 0);
  const restored = call({ op: "checkpoint", doc, action: "restore", name: "Start" }).response;
  assert.equal(restored.edited, false);
  assert.equal(restored.boards.length, 0);
  call({ op: "history", doc, index: 1 });
  const branch = change("board");
  assert.equal(branch.historyLabels.length, 3);
  assert.equal(branch.canRedo, false);
});

await test("filter masks stay separate and previews leave no edits", () => {
  const { doc, rows } = call({ op: "new", width: 32, height: 24 }).response;
  const layer = rows[0].id;
  const change = (action, data = {}) => call({ op: "layers", doc, layer, action, ...data }).response;
  change("addMask");
  change("addFilterMask");
  change("enableMask", { filterMask: true, enabled: false });
  const preview = call({ op: "previewEdit", doc, layer, operation: "shape", shape: "star", line: [1, 1, 20, 20] });
  assert.ok(preview.payload.length);
  const info = call({ op: "describe", doc }).response;
  assert.equal(info.historyIndex, 3);
  assert.equal(info.layerCount, 1);
  assert.equal(info.rows[0].filterMaskEnabled, false);
  assert.equal(info.rows[0].maskEnabled, true);
  assert.equal(change("deleteMask", { filterMask: true }).rows[0].masked, true);
});

await test("Wide canvases keep their full span and reject oversized areas without editing", () => {
  for (const [width, height] of [[30001, 1], [1, 30001], [8193, 8192], [30000, 30000]]) {
    assert.equal(engine.call({ op: "new", width, height }).response.ok, false);
  }
  const { doc } = call({ op: "new", width: 30000, height: 3, fill: [1, 0, 0, 1] }).response;
  assert.equal(engine.call({ op: "resize", doc, width: 30000, height: 3000, canvas: true, extend: true }).response.ok, false);
  near(pixel(call({ op: "render", doc }).payload, 30000, 29999, 2), [255, 0, 0, 255]);
  for (const format of ["png", "easel", "psd", "psb"]) {
    const file = call({ op: "export", doc, format, snapshot: true }).payload;
    const copy = call({ op: "open", name: "wide." + format }, file).response;
    assert.deepEqual([copy.width, copy.height], [30000, 3]);
    near(pixel(call({ op: "render", doc: copy.doc }).payload, copy.width, 29999, 2), [255, 0, 0, 255]);
    call({ op: "close", doc: copy.doc });
  }
  const tall = call({ op: "resize", doc, width: 2, height: 30000 }).response;
  assert.deepEqual([tall.width, tall.height], [2, 30000]);
  call({ op: "close", doc });
});

await test("mixed family, spacing and scripts survive archive and Photoshop exchange", () => {
  const { doc, rows } = call({ op: "new", width: 300, height: 120 }).response;
  const type = call({ op: "text", doc, layer: rows[0].id, x: 150, y: 60, string: "H2O🎨", color: [1, 0, 0, 1] }).response;
  const layer = type.rows.find(row => row.text).id;
  const edit = { op: "layers", doc, layer, action: "textRun", start: 1, length: 1, fontName: "Georgia", script: "sub", kerning: 0.035 };
  call(edit);
  const styled = call({ ...edit, start: 4, script: "super" }).response.rows.find(row => row.text).text;
  assert.equal(styled.runs[1].start, 3);
  assert.equal(styled.runs[1].length, 2);
  for (const format of ["psd", "psb", "easel"]) {
    const bytes = call({ op: "export", doc, format }).payload;
    const copy = call({ op: "open", name: "Styled." + format }, bytes).response;
    const text = copy.rows.find(row => row.text).text;
    assert.equal(text.runs[0].fontName, "Georgia");
    assert.equal(text.runs[0].size, 0.65);
    assert.equal(text.runs[0].kerning, 0.035);
    assert.ok(Math.abs(text.runs[0].baseline + 0.2) < 0.00001);
    assert.ok(Math.abs(text.runs[1].baseline - 0.36) < 0.00001);
    call({ op: "close", doc: copy.doc });
  }
  call({ op: "close", doc });
});

await test("Photoshop type layers stay editable across PSD and PSB saves", () => {
  const { doc, rows } = call({ op: "new", width: 300, height: 120 }).response;
  const string = "Easel (絵)\\🎨";
  call({ op: "text", doc, layer: rows[0].id, x: 150, y: 60, string, color: [1, 0, 0, 1] });
  for (const format of ["psd", "psb"]) {
    const name = "Type." + format;
    const file = call({ op: "export", doc, format }).payload;
    const copy = call({ op: "open", name }, file).response;
    const layer = copy.rows.find(row => row.type === "text").id;
    assert.equal(call({ op: "hit", doc: copy.doc, x: 150, y: 60, text: true }).response.string, string);
    call({ op: "text", doc: copy.doc, layer, edit: true, string: "Updated" });
    const saved = call({ op: "export", doc: copy.doc, format }).payload;
    const reopened = call({ op: "open", name }, saved).response;
    assert.equal(call({ op: "hit", doc: reopened.doc, x: 150, y: 60, text: true }).response.string, "Updated");
    for (const id of [copy.doc, reopened.doc]) call({ op: "close", doc: id });
  }
  call({ op: "close", doc });
});

await test("refinement previews preserve selection and produce an undoable layer mask", () => {
  const { doc, rows } = call({ op: "new", width: 32, height: 24, fill: [1, 0, 0, 1] }).response;
  const layer = rows[0].id;
  call({ op: "select", doc, shape: "rectangle", rect: [3, 4, 10, 10] });
  const pictures = ["Overlay", "Matte", "Black", "White"].map(view =>
    Buffer.from(call({ op: "refinePreview", doc, view, radius: 2 }).payload).toString("base64"));
  assert.equal(new Set(pictures).size, 4);
  const clean = call({ op: "layers", action: "refineMask", doc, layer, radius: 2, cleanColors: true }).response;
  assert.equal(clean.layerCount, 2);
  assert.ok(clean.rows.some(r => r.masked && r.visible && r.id !== layer));
  assert.ok(clean.rows.some(r => !r.masked && !r.visible && r.id === layer));
  assert.equal(call({ op: "undo", doc }).response.layerCount, 1);
  assert.ok(call({ op: "layers", action: "refineMask", doc, layer, radius: 2 }).response.rows[0].masked);
  assert.ok(!call({ op: "undo", doc }).response.rows[0].masked);
});

await test("DNG tiles, packed rows, compression and orientation match reference pixels", () => {
  function develop(data) {
    const { doc, rows, width, height } = call({ op: "open", name: "photo.dng" }, data).response;
    assert.ok(rows[0].raw);
    const render = () => Buffer.from(call({ op: "render", doc }).payload);
    const original = render();
    for (const action of ["rawBrighter", "rawReset"]) call({ op: "layers", doc, layer: rows[0].id, action });
    assert.deepEqual(render(), original);
    call({ op: "close", doc });
    return { original, width, height };
  }
  const reference = develop(sensor({ white: 1023 }));
  for (const options of [
    { depth: 10 }, { depth: 12, preview: true, tiled: true }, { depth: 14, big: true },
    { big: true, tiled: true, compression: 8, predictor: 2 }, { compression: 32946, predictor: 2 },
    { compression: 8, preview: true, tiled: true, depth: 12 },
  ]) assert.deepEqual(develop(sensor({ ...options, white: 1023 })), reference);
  for (let orientation = 1; orientation <= 8; orientation++) {
    const result = develop(sensor({ white: 1023, orientation, crop: [2, 3, 13, 8], preview: true }));
    assert.deepEqual([result.width, result.height], orientation >= 5 ? [8, 13] : [13, 8]);
    for (let y = 0; y < 8; y++) for (let x = 0; x < 13; x++) {
      const [u, v] = [[x,y],[12-x,y],[12-x,7-y],[x,7-y],[y,x],[7-y,x],[7-y,12-x],[y,12-x]][orientation-1];
      assert.deepEqual(pixel(result.original, result.width, u, v), pixel(reference.original, 19, x + 2, y + 3));
    }
  }
  const samples = [0, 1, 2, 3, 4095, 4094, 3000, 127, 511, 255, 88, 16, 1000, 2120, 333, 1500];
  for (const [depth, hex] of [
    [12, "ffd8ffc4001800010003010000000000000000000000000a0b0c0109ffc3000b0c0004000401001100ffda0008010000060000afff00bbb7ff00e7fe77115051ff0080000fca83de99954a84aa40ffd9"],
    [16, "ffd8ffc4001900010100030100000000000000000000000b010a0c0910ffc3000b100004000401001100ffda0008010000060000f5b77ffdff00b3b82a0d1ff000c07d507bd2cab8a82a90ffd9"],
  ]) {
    const settings = { width: 4, height: 4, depth, white: 4095 };
    const compressed = sensor({ ...settings, compression: 7, jpeg: Buffer.from(hex, "hex") });
    assert.deepEqual(develop(compressed), develop(sensor({ ...settings, samples })));
    compressed[compressed.length - 1] = 0;
    assert.equal(engine.call({ op: "open", name: "broken.dng" }, compressed).response.ok, false);
  }
  for (const data of [sensor({ crop: [3, 4, 19, 17] }), sensor({ active: [1, 0, 100, 18] }),
    sensor({ compression: 8, tiled: true }).subarray(0, -1), sensor({ compression: 7, jpeg: Buffer.from("ffd8ffc30000", "hex") })]) {
    assert.equal(engine.call({ op: "open", name: "broken.dng" }, data).response.ok, false);
  }
});

await test("floating and planar DNGs preserve sample order and recover over-range highlights", () => {
  const open = data => call({ op: "open", name: "sensor.dng" }, data).response;
  const render = doc => Buffer.from(call({ op: "render", doc }).payload);
  const fixture = key => Buffer.from(floatFixtures[key], "base64");
  const reference = open(sensor({ width: 4, height: 4, linear: true, white: 1024,
    samples: Array.from({ length: 48 }, (_, i) => i * 16) }));
  const expected = render(reference.doc);
  call({ op: "close", doc: reference.doc });
  for (const key of ["half", "single", "triple", "separate", "shuffle", "fx2", "fx4", "uint"]) {
    const { doc } = open(fixture(key));
    assert.deepEqual(render(doc), expected, key);
    call({ op: "close", doc });
  }
  const { doc } = open(fixture("bright"));
  assert.deepEqual([...render(doc).subarray(0, 8)], Array(8).fill(255));
  const saved = call({ op: "export", doc, format: "easel" }).payload;
  const copy = call({ op: "open", name: "HDR.easel" }, saved).response;
  for (let i = 0; i < 2; i++) call({ op: "layers", doc: copy.doc, layer: copy.rows[0].id, action: "rawDarker" });
  const dark = render(copy.doc);
  assert.ok(Math.abs(dark[0] - 207) <= 1 && Math.abs(dark[4] - 225) <= 1);
  for (const id of [doc, copy.doc]) call({ op: "close", doc: id });
  const bad = fixture("single");
  bad.writeFloatBE(NaN, 320);
  assert.equal(engine.call({ op: "open", name: "invalid.dng" }, bad).response.ok, false);
});

await test("linear DNG samples and calibrated sensor levels survive RAW development", () => {
  const open = data => call({ op: "open", name: "linear.dng" }, data).response;
  const pixels = doc => Buffer.from(call({ op: "render", doc }).payload);
  const options = { linear: true, width: 4, height: 4, white: 1023 };
  const samples = Array.from({ length: 48 }, (_, i) => 32 + 14 * i);
  const reference = open(sensor({ ...options, samples }));
  assert.equal(reference.rows[0].raw, true);
  const expected = pixels(reference.doc);
  assert.notDeepEqual(expected.subarray(0, 4), expected.subarray(4, 8));
  const black = [40, 60, 80];
  const dx = [-2, 0, 2, 4], dy = [1, 3, 5, -1];
  const calibrated = samples.map((value, i) => value + black[i % 3] + dx[Math.floor(i / 3) % 4] + dy[Math.floor(i / 12)]);
  const calibration = [[50714, 3, black], [50715, 10, dx.map(v => v * 100)], [50716, 10, dy.map(v => v * 100)]];
  for (const extra of [{ depth: 12, compression: 8, tiled: true, preview: true, predictor: 2 }, { big: true }]) {
    const photo = open(sensor({ ...options, ...extra, samples: calibrated, calibration, white: black.map(v => v + 9 + 1023) }));
    assert.deepEqual(pixels(photo.doc), expected);
    const edit = (image, action) => call({ op: "layers", doc: image.doc, layer: image.rows[0].id, action });
    edit(photo, "rawDarker");
    const dark = pixels(photo.doc);
    assert.notDeepEqual(dark, expected);
    const saved = call({ op: "export", doc: photo.doc, format: "easel" }).payload;
    const reopened = call({ op: "open", name: "linear.easel" }, saved).response;
    assert.deepEqual(pixels(reopened.doc), dark);
    edit(reopened, "rawReset");
    assert.deepEqual(pixels(reopened.doc), expected);
    for (const doc of [photo.doc, reopened.doc]) call({ op: "close", doc });
  }
  call({ op: "close", doc: reference.doc });
  const codes = Array.from({ length: 16 }, (_, i) => i);
  const lut = [0, 40, 100, 200, 400, 700];
  const raw = { width: 4, height: 4, white: 1023 };
  const mapped = open(sensor({ ...raw, samples: codes, calibration: [[50712, 3, lut]] }));
  const direct = open(sensor({ ...raw, samples: codes.map(code => lut[Math.min(code, 5)]) }));
  assert.deepEqual(pixels(mapped.doc), pixels(direct.doc));
  const mosaic = [6, 12, 4, 8];
  const levels = Array.from({ length: 36 }, (_, i) => {
    const x = i % 6 - 1, y = Math.floor(i / 6) - 1;
    const code = (x + y * 4) & 15;
    return lut[Math.min(code, 5)] + mosaic[(y & 1) * 2 + (x & 1)] + (x & 1) * 3;
  });
  const repeated = open(sensor({ width: 6, height: 6, samples: levels, active: [1, 1, 5, 5], white: 1038,
    calibration: [[50713, 3, [2, 2]], [50714, 3, mosaic], [50715, 10, [0, 300, 0, 300]]] }));
  assert.deepEqual(pixels(repeated.doc), pixels(direct.doc));
  for (const doc of [mapped.doc, direct.doc, repeated.doc]) call({ op: "close", doc });
  for (const invalid of [{ white: [10] }, { calibration: [[50715, 10, [1]]] }, { calibration: [[50714, 3, [0, 1023, 0]]] }]) {
    assert.equal(engine.call({ op: "open", name: "bad.dng" }, sensor({ ...options, ...invalid })).response.ok, false);
  }
});

await test("adding a DNG to an existing document retains the sensor after saving and undo", () => {
  const { doc, rows } = call({ op: "new", width: 12, height: 9 }).response;
  const image = sensor({ compression: 8, tiled: true, preview: true });
  const added = call({ op: "layers", doc, layer: rows[0].id, action: "addImage", name: "Layer.DNG" }, image).response;
  assert.ok(added.rows.find(row => row.id === added.added).raw);
  assert.equal(added.rows.length, 2);
  const original = Array.from(call({ op: "render", doc }).payload);
  call({ op: "layers", doc, layer: added.added, action: "rawDarker" });
  assert.notDeepEqual(Array.from(call({ op: "render", doc }).payload), original);
  call({ op: "undo", doc });
  assert.deepEqual(Array.from(call({ op: "render", doc }).payload), original);
  const copy = call({ op: "open", name: "raw.easel.zip" }, call({ op: "export", doc, format: "easel" }).payload).response;
  assert.ok(copy.rows.some(row => row.raw));
  call({ op: "close", doc: copy.doc });
  call({ op: "close", doc });
});

await test("16-bit Bayer development keeps source samples through ZIP and reset", () => {
  const tags = [[256, 4, 1, 12], [257, 4, 1, 8], [258, 3, 1, 16], [259, 3, 1, 1], [262, 3, 1, 32803],
    [273, 4, 1, 512], [278, 4, 1, 8], [279, 4, 1, 192], [33421, 3, 2, 0x20002], [33422, 1, 4, 0x02010100],
    [50706, 1, 4, 0x0401], [50721, 10, 9, 256]];
  const data = Buffer.alloc(704);
  data.write("II");
  data.writeUInt16LE(42, 2);
  data.writeUInt32LE(8, 4);
  data.writeUInt16LE(tags.length, 8);
  tags.forEach(([key, kind, count, value], i) => {
    const p = 10 + i * 12;
    data.writeUInt16LE(key, p);
    data.writeUInt16LE(kind, p + 2);
    data.writeUInt32LE(count, p + 4);
    data.writeUInt32LE(value, p + 8);
  });
  [324, -154, -50, -97, 188, 4, 6, -20, 106].forEach((v, i) => {
    data.writeInt32LE(v, 256 + i * 8);
    data.writeUInt32LE(100, 260 + i * 8);
  });
  for (let i = 0; i < 96; i++) data.writeUInt16LE(12000 + 10 * i, 512 + i * 2);
  const { doc, rows } = call({ op: "open", name: "sensor.dng" }, data).response;
  assert.ok(rows[0].raw);
  const render = doc => Array.from(call({ op: "render", doc }).payload);
  const original = render(doc);
  call({ op: "layers", doc, layer: rows[0].id, action: "rawBrighter" });
  const brighter = render(doc);
  assert.ok(brighter[0] > original[0]);
  call({ op: "layers", doc, layer: rows[0].id, action: "rawWarmer" });
  assert.ok(render(doc)[0] > brighter[0]);
  const bytes = call({ op: "export", doc, format: "easel" }).payload;
  const copy = call({ op: "open", name: "copy.easel.zip" }, bytes).response;
  assert.equal(copy.rows[0].rawExposure, 0.5);
  assert.equal(copy.rows[0].rawTemperature, 6000);
  call({ op: "layers", doc: copy.doc, layer: copy.rows[0].id, action: "rawReset" });
  assert.deepEqual(render(copy.doc), original);
  assert.equal(engine.call({ op: "open", name: "broken.dng" }, data.subarray(0, 550)).response.ok, false);
});

await test("edge brush recovers hair and partial coverage in both selection and mask output", () => {
  const samples = Buffer.alloc(40 * 40, 255);
  for (let y = 0; y < 40; y++) samples.fill(0, y * 40, y * 40 + 20);
  samples.fill(0, 18 * 40, 18 * 40 + 26);
  samples.fill(128, 19 * 40 + 20, 19 * 40 + 26);
  const file = Buffer.concat([Buffer.from("8BPS"), Buffer.from([0, 1, 0, 0, 0, 0, 0, 0, 0, 3, 0, 0, 0, 40, 0, 0, 0, 40,
    0, 8, 0, 3]), Buffer.alloc(14), samples, samples, samples]);
  const settings = { radius: 2, brushes: [[[0.5, 0.47, 0.1], [0.66, 0.47, 0.1]]] };
  for (const direct of [true, false]) {
    const { doc, rows } = call({ op: "open", name: "strands.psd" }, file).response;
    const layer = rows[0].id;
    call({ op: "select", doc, shape: "rectangle", rect: [0, 0, 20, 40] });
    const preview = { op: "refinePreview", doc, view: "Matte", radius: 2 };
    assert.notDeepEqual(call(preview).payload, call({ ...preview, ...settings }).payload);
    if (direct) call({ op: "layers", doc, layer, action: "refineMask", ...settings });
    else {
      call({ op: "select", doc, shape: "refine", ...settings });
      call({ op: "layers", doc, layer, action: "addMask" });
    }
    const { payload } = call({ op: "render", doc });
    assert.ok(pixel(payload, 40, 24, 18)[3] > 250);
    assert.ok(Math.abs(pixel(payload, 40, 24, 19)[3] - 127) < 6);
    assert.ok(pixel(payload, 40, 24, 20)[3] < 5);
    call({ op: "close", doc });
  }
});

await test("flattened files keep named alpha planes distinct from transparency", () => {
  for (const [mode, colors] of [[3, 3], [4, 4], [1, 1]]) {
    for (const depth of [8, 16]) {
      const header = Buffer.from("8BPS", "ascii");
      const samples = Buffer.alloc((colors + 1) * 2 * depth / 8, 255);
      samples.fill(0, colors * 2 * depth / 8, (colors * 2 + 1) * depth / 8);
      if (depth === 16) samples.set([64, 1, 64, 2], samples.length - 4);
      const file = Buffer.concat([header, Buffer.from([0, 1, 0, 0, 0, 0, 0, 0, 0, colors + 1, 0, 0, 0, 1, 0, 0, 0, 2,
        0, depth, 0, mode, 0, 0, 0, 0, 0, 0, 0, 16]), Buffer.from("8BIM"), Buffer.from([3, 238, 0, 0, 0, 0, 0, 4, 3]),
        Buffer.from("Sky"), Buffer.alloc(6), samples]);
      const { doc, channels } = call({ op: "open", name: "alpha.psd" }, file).response;
      assert.equal(channels.length, 1);
      assert.equal(channels[0].name, "Sky");
      const views = call({ op: "channelPreviews", doc }).response.previews;
      assert.notEqual(views[channels[0].id], views.alpha);
      if (depth === 16) {
        const exported = Buffer.from(call({ op: "export", doc, format: "psb", snapshot: true }).payload);
        assert.deepEqual(exported.subarray(-4), samples.subarray(-4));
        call({ op: "turnCanvas", doc, horizontal: true });
        call({ op: "turnCanvas", doc, clockwise: true });
        const save = () => Buffer.from(call({ op: "export", doc, format: "psd", snapshot: true }).payload);
        assert.deepEqual([...save().subarray(-4)], [64, 2, 64, 1]);
        call({ op: "resize", doc, width: 3, height: 2, canvas: true, extend: true });
        const extended = save();
        assert.equal(extended[23], depth);
        assert.equal(extended[25], mode);
        assert.deepEqual([...extended.subarray(-12)], [0, 0, 64, 2, 0, 0, 0, 0, 64, 1, 0, 0]);
        call({ op: "crop", doc, quad: [1, 0, 3, 0, 3, 2, 1, 2] });
        assert.deepEqual([...save().subarray(-8)], [64, 2, 0, 0, 64, 1, 0, 0]);
        call({ op: "crop", doc, rect: [0, 1, 1, 1] });
        assert.deepEqual([...save().subarray(-2)], [64, 1]);
      }
      call({ op: "close", doc });
    }
  }
});

await test("projective crops interpolate layer and alpha samples before 16-bit rounding", () => {
  const samples = Buffer.alloc(32);
  for (let i = 0; i < 16; i++) samples.writeUInt16BE(10000 + (i % 4) * 1000 + (i % 8 >= 4 ? 100 : 0), 2 * i);
  const file = Buffer.concat([Buffer.from("8BPS"), Buffer.from([0, 1, 0, 0, 0, 0, 0, 0, 0, 2, 0, 0, 0, 2, 0, 0, 0, 4,
    0, 16, 0, 1, 0, 0, 0, 0, 0, 0, 0, 16]), Buffer.from("8BIM"), Buffer.from([3, 238, 0, 0, 0, 0, 0, 4, 3]),
    Buffer.from("Sky"), Buffer.alloc(6), samples]);
  const { doc } = call({ op: "open", name: "projective.psd" }, file).response;
  call({ op: "crop", doc, quad: [0, 0, 4, 0, 3, 2, 1, 2] });
  const out = Buffer.from(call({ op: "export", doc, format: "psd", snapshot: true }).payload);
  assert.equal(out[23], 16);
  assert.equal(out.readUInt16BE(out.length - 46), 11130);
  assert.equal(out.readUInt16BE(out.length - 14), 11130);
  call({ op: "close", doc });
});

await test("spot ink and coverage survive Easel, PSD and PSB exchange", () => {
  const { doc } = call({ op: "new", width: 32, height: 24 }).response;
  call({ op: "select", doc, shape: "rectangle", rect: [3, 4, 10, 10] });
  const [spot] = call({ op: "layers", doc, action: "saveChannel", name: "Copper", spot: [1, 0.5, 0, 1] }).response.channels;
  const original = call({ op: "channelPreviews", doc }).response.previews[spot.id];
  assert.equal(spot.spot, true);
  for (const format of ["psd", "psb", "easel"]) {
    const file = call({ op: "export", doc, format }).payload;
    const reopened = call({ op: "open", name: "ink." + (format === "easel" ? "easel.zip" : format) }, file).response;
    assert.equal(reopened.channels[0].spot, true);
    assert.equal(call({ op: "channelPreviews", doc: reopened.doc }).response.previews[reopened.channels[0].id], original);
    call({ op: "close", doc: reopened.doc });
  }
});

await test("saved channels survive archive, resize, delete and undo", () => {
  const { doc } = call({ op: "new", width: 32, height: 24 }).response;
  call({ op: "select", doc, shape: "rectangle", rect: [3, 4, 10, 10] });
  assert.ok(call({ op: "select", doc, shape: "refine", radius: 2, feather: 1, contrast: 0.5, shift: 1 }).response.selection);
  const [channel] = call({ op: "layers", doc, action: "saveChannel", name: "Foreground" }).response.channels;
  const bytes = call({ op: "export", doc, format: "easel" }).payload;
  const copy = call({ op: "open", name: "selection.easel.zip" }, bytes).response;
  assert.deepEqual(copy.channels, [channel]);
  const { previews } = call({ op: "channelPreviews", doc }).response;
  assert.equal(Object.keys(previews).length, 5);
  for (const id of ["red", "green", "blue", "alpha", channel.id]) assert.ok(previews[id].startsWith("iVBOR"));
  assert.equal(call({ op: "layers", doc, action: "renameChannel", id: channel.id, name: "  Sky " }).response.channels[0].name, "Sky");
  assert.deepEqual(call({ op: "undo", doc }).response.channels, [channel]);
  for (const format of ["psd", "psb"]) {
    const file = call({ op: "export", doc, format }).payload;
    const reopened = call({ op: "open", name: "channels." + format }, file).response;
    assert.equal(reopened.channels[0].name, channel.name);
    assert.ok(call({ op: "select", doc: reopened.doc, shape: "channel", id: reopened.channels[0].id }).response.selection);
    call({ op: "close", doc: reopened.doc });
  }
  call({ op: "resize", doc: copy.doc, width: 64, height: 48 });
  assert.ok(call({ op: "select", doc: copy.doc, shape: "channel", id: channel.id }).response.selection);
  assert.deepEqual(call({ op: "layers", doc, action: "deleteChannel", id: channel.id }).response.channels, []);
  assert.deepEqual(call({ op: "undo", doc }).response.channels, [channel]);
  for (const id of [doc, copy.doc]) call({ op: "close", doc: id });
});

await test("foreground selection, layer mask and editable image trace", () => {
  const { doc, rows } = call({ op: "new", width: 64, height: 64 }).response;
  const layer = rows[0].id;
  call({ op: "stroke", doc, layer, kind: "paint", color: [0, 0, 0, 1], points: [24, 32, 1, 40, 32, 1], size: 22 });
  assert.ok(call({ op: "select", doc, shape: "subject" }).response.selection);
  assert.ok(call({ op: "select", doc, shape: "object", x: 32, y: 32 }).response.selection);
  assert.equal(call({ op: "layers", doc, layer, action: "removeBackground" }).response.rows[0].masked, true);
  const masked = call({ op: "render", doc }).payload;
  assert.equal(pixel(masked, 64, 0, 0)[3], 0);
  assert.equal(pixel(masked, 64, 32, 32)[3], 255);
  const result = call({ op: "layers", doc, layer, action: "trace", colors: 2 }).response;
  assert.ok(call({ op: "paths", doc, layer: result.added }).response.paths.length);
  call({ op: "close", doc });
});

await test("round brushes blend into native planes and preserve untouched pixels after undo", () => {
  for (const [mode, depth] of [[1, 16], [3, 16], [3, 32], [4, 16]]) {
    const stride = depth / 8, count = 40 * 30, index = 15 * 40 + 24;
    const input = Buffer.alloc(40 + mode * count * stride);
    input.set([56, 66, 80, 83, 0, 1, 0, 0, 0, 0, 0, 0, 0, mode, 0, 0, 0, 30, 0, 0, 0, 40, 0, depth, 0, mode]);
    for (let i = 0; i < mode * count; i++) {
      if (depth === 32) input.writeFloatBE(3.25, 40 + i * stride);
      else input.writeUInt16BE(0x4001, 40 + i * stride);
    }
    const { doc, rows } = call({ op: "open", name: "brush.psd" }, input).response;
    const stroke = { op: "stroke", doc, layer: rows[0].id, points: [20, 15, 1, 32, 15, 1],
      opacity: 0.5, kind: "paint", color: [1, 1, 1, 1], size: 6 };
    const read = () => {
      const out = Buffer.from(call({ op: "export", doc, format: "psb", snapshot: true }).payload);
      assert.equal(out[23], depth);
      assert.equal(out[25], mode);
      const data = out.subarray(-(mode + 1) * count * stride);
      return i => depth === 32 ? data.readFloatBE(i * stride) : data.readUInt16BE(i * stride);
    };
    call(stroke);
    const painted = read();
    assert.equal(painted(0), depth === 32 ? 3.25 : 0x4001);
    assert.equal(painted(index), depth === 32 ? 2.125 : 0xa000);
    call({ ...stroke, kind: "erase" });
    const erased = read();
    assert.equal(erased(index), painted(index));
    assert.equal(erased(mode * count + index), depth === 32 ? 0.5 : 32768);
    call({ op: "undo", doc });
    assert.equal(read()(mode * count + index), depth === 32 ? 1 : 65535);
    const upper = call({ op: "layers", doc, action: "add", layer: rows[0].id }).response.rows.find(r => r.id !== rows[0].id);
    assert.equal(upper.precision, rows[0].precision);
    call({ ...stroke, layer: upper.id });
    assert.equal(read()(index), depth === 32 ? 1.5625 : 0xd000);
    call({ op: "close", doc });
  }
});

await test("CMYK profile preserves ink samples and separates inserted RGB pixels", () => {
  function table(inputs) {
    const outputs = 7 - inputs;
    const bytes = Buffer.alloc(48 + 7 * 256 + outputs * (1 << inputs));
    bytes.write("mft1");
    bytes.set([inputs, outputs, 2], 8);
    for (const i of [12, 28, 44]) bytes.writeUInt32BE(65536, i);
    const curve = Buffer.from(Array.from({ length: 256 }, (_, i) => i));
    let offset = 48;
    for (let i = 0; i < inputs; i++) offset += curve.copy(bytes, offset);
    for (let i = 0; i < (1 << inputs); i++) {
      bytes.set(inputs === 4 ? [i & 1 ? 0 : 255, 128, 128] : [0, 0, 0, i & 4 ? 0 : 255], offset);
      offset += outputs;
    }
    for (let i = 0; i < outputs; i++) offset += curve.copy(bytes, offset);
    return bytes;
  }
  const forward = table(4), reverse = table(3);
  const profile = Buffer.concat([Buffer.alloc(156), forward, reverse]);
  profile.writeUInt32BE(profile.length);
  profile.write("CMYKLab ", 16);
  profile.write("acsp", 36);
  profile.writeUInt32BE(2, 128);
  profile.write("A2B0", 132);
  profile.writeUInt32BE(156, 136);
  profile.writeUInt32BE(forward.length, 140);
  profile.write("B2A0", 144);
  profile.writeUInt32BE(156 + forward.length, 148);
  profile.writeUInt32BE(reverse.length, 152);
  const header = Buffer.alloc(46);
  header.write("8BPS");
  for (const [offset, value] of [[4, 1], [12, 4], [16, 1], [20, 1], [22, 16], [24, 4], [38, 1039]]) header.writeUInt16BE(value, offset);
  header.writeUInt32BE(12 + profile.length, 30);
  header.write("8BIM", 34);
  header.writeUInt32BE(profile.length, 42);
  const planes = Buffer.from([32, 3, 140, 1, 80, 2, 128, 1]);
  const input = Buffer.concat([header, profile, Buffer.alloc(6), planes]);
  const { doc, rows } = call({ op: "open", name: "press.psd" }, input).response;
  near(pixel(call({ op: "render", doc }).payload, 1, 0, 0), [119, 119, 119, 255]);
  const png = call({ op: "export", doc, format: "png", snapshot: true }).payload;
  call({ op: "layers", doc, action: "addImage", layer: rows[0].id, name: "proof.png" }, png);
  const saved = Buffer.from(call({ op: "export", doc, format: "psb", snapshot: true }).payload);
  assert.ok(saved.includes(profile));
  assert.equal(saved[25], 4);
  assert.deepEqual([...saved.subarray(-10, -4)], [255, 255, 255, 255, 255, 255]);
  assert.ok(Math.abs(saved.at(-4) - 128) <= 2);
  const reopened = call({ op: "open", name: "press.psb" }, saved).response;
  assert.equal(reopened.rows.length, 2);
  const proof = reopened.rows.find(row => row.name === "proof");
  call({ op: "update", doc: reopened.doc, id: proof.id, visible: false });
  const original = Buffer.from(call({ op: "export", doc: reopened.doc, format: "psd", snapshot: true }).payload);
  assert.deepEqual(original.subarray(-10, -2), planes);
  for (const id of [doc, reopened.doc]) call({ op: "close", doc: id });
});

await test("RGB matrix profiles convert preview and inserted pixels in opposite directions", () => {
  const profile = Buffer.alloc(276);
  profile.writeUInt32BE(profile.length);
  profile.write("RGB XYZ ", 16);
  profile.write("acsp", 36);
  profile.writeUInt32BE(6, 128);
  const columns = [[0.43607, 0.2225, 0.01393], [0.38506, 0.71688, 0.0971], [0.14308, 0.06062, 0.71417]];
  profile.write("curv", 264);
  for (const [i, channel] of [..."rgb"].entries()) {
    const tag = 132 + i * 24, xyz = 204 + i * 20;
    profile.write(channel + "XYZ", tag);
    profile.writeUInt32BE(xyz, tag + 4);
    profile.writeUInt32BE(20, tag + 8);
    profile.write(channel + "TRC", tag + 12);
    profile.writeUInt32BE(264, tag + 16);
    profile.writeUInt32BE(12, tag + 20);
    profile.write("XYZ ", xyz);
    columns[i].forEach((v, j) => profile.writeInt32BE(Math.round(v * 65536), xyz + 8 + 4 * j));
  }
  const header = Buffer.alloc(46);
  header.write("8BPS");
  for (const [offset, value] of [[4, 1], [12, 3], [16, 1], [20, 1], [22, 16], [24, 3], [38, 1039]]) header.writeUInt16BE(value, offset);
  header.writeUInt32BE(12 + profile.length, 30);
  header.write("8BIM", 34);
  header.writeUInt32BE(profile.length, 42);
  const planes = Buffer.from([160, 3, 100, 1, 80, 2]);
  const input = Buffer.concat([header, profile, Buffer.alloc(6), planes]);
  const { doc, rows } = call({ op: "open", name: "linear.psd" }, input).response;
  near(pixel(call({ op: "render", doc }).payload, 1, 0, 0), [207, 168, 152, 255]);
  const original = Buffer.from(call({ op: "export", doc, format: "psb", snapshot: true }).payload);
  assert.deepEqual(original.subarray(-8, -2), planes);
  const plain = Buffer.concat([header.subarray(0, 30), Buffer.alloc(10), Buffer.from([160, 100, 80])]);
  plain[23] = 8;
  const photo = call({ op: "open", name: "plain.psd" }, plain).response.doc;
  const png = call({ op: "export", doc: photo, format: "png", snapshot: true }).payload;
  call({ op: "layers", doc, action: "addImage", layer: rows[0].id, name: "insert.png" }, png);
  const file = Buffer.from(call({ op: "export", doc, format: "psd", snapshot: true }).payload);
  assert.ok(file.includes(profile));
  near([file.at(-8), file.at(-6), file.at(-4), file.at(-2)], [90, 32, 20, 255]);
  const reopened = call({ op: "open", name: "saved.psd" }, file).response.doc;
  near(pixel(call({ op: "render", doc: reopened }).payload, 1, 0, 0), [160, 100, 80, 255]);
  for (const id of [doc, photo, reopened]) call({ op: "close", doc: id });
});

await test("grayscale ICC curves affect the preview without rewriting samples or alpha", () => {
  const parametric = (type, ...values) => {
    const bytes = Buffer.alloc(4 + 4 * values.length);
    bytes.writeUInt16BE(type);
    values.forEach((value, i) => bytes.writeInt32BE(value * 65536, 4 + 4 * i));
    return bytes;
  };
  for (const [kind, parameters, expected] of [
    ["curv", [0, 0, 0, 0], 137],
    ["curv", [0, 0, 0, 1, 2, 0], 71],
    ["curv", [0, 0, 0, 3, 0, 0, 128, 0, 255, 255], 137],
    ["para", parametric(0, 2), 71],
    ["para", parametric(1, 1, 2, -1), 0],
    ["para", parametric(2, 1, 1, -0.5, 0.25), 137],
    ["para", parametric(3, 2, 1, 0, 0.5, 0.5), 99],
    ["para", parametric(4, 2, 0.75, 0.125, 0.5, 0.5, 0.0625, 0.0625), 120],
    ["para", parametric(4, 1), 64],
  ]) {
    const profile = Buffer.alloc(152 + parameters.length);
    profile.writeUInt32BE(profile.length);
    profile.write("GRAY", 16);
    profile.write("acsp", 36);
    profile.writeUInt32BE(1, 128);
    profile.write("kTRC", 132);
    profile.writeUInt32BE(144, 136);
    profile.writeUInt32BE(8 + parameters.length, 140);
    profile.write(kind, 144);
    profile.set(parameters, 152);
    const header = Buffer.alloc(46);
    header.write("8BPS");
    for (const [offset, value] of [[4, 1], [12, 1], [16, 1], [20, 1], [22, 16], [24, 1], [38, 1039]]) header.writeUInt16BE(value, offset);
    header.writeUInt32BE(12 + profile.length, 30);
    header.write("8BIM", 34);
    header.writeUInt32BE(profile.length, 42);
    const input = Buffer.concat([header, profile, Buffer.alloc(6), Buffer.from([64, 3])]);
    const { doc, rows } = call({ op: "open", name: "tone.psd" }, input).response;
    near(pixel(call({ op: "render", doc }).payload, 1, 0, 0), [expected, expected, expected, 255]);
    call({ op: "update", doc, id: rows[0].id, opacity: 0.5 });
    const file = Buffer.from(call({ op: "export", doc, format: "psb", snapshot: true }).payload);
    assert.ok(file.includes(profile));
    assert.deepEqual([...file.subarray(-4)], [64, 3, 128, 0]);
    call({ op: "close", doc });
  }
});

await test("merge and flatten preserve high-depth gray with a colored PNG", () => {
  const gray = Buffer.alloc(42);
  gray.write("8BPS");
  for (const [offset, value] of [[4, 1], [12, 1], [16, 1], [20, 1], [22, 16], [24, 1], [40, 16385]]) gray.writeUInt16BE(value, offset);
  const { doc, rows } = call({ op: "open", name: "gray.psd" }, gray).response;
  const rgb = Buffer.concat([gray.subarray(0, 40), Buffer.from([255, 0, 0])]);
  rgb[13] = rgb[25] = 3;
  rgb[23] = 8;
  const red = call({ op: "open", name: "red.psd" }, rgb).response.doc;
  const png = call({ op: "export", doc: red, format: "png", snapshot: true }).payload;
  call({ op: "close", doc: red });
  const layer = call({ op: "layers", doc, layer: rows[0].id, action: "addImage", name: "red.png" }, png).response.added;
  call({ op: "update", doc, id: layer, opacity: 0.5 });
  const read = format => {
    const bytes = Buffer.from(call({ op: "export", doc, format, snapshot: true }).payload);
    assert.equal(bytes[23], 16);
    assert.equal(bytes[25], 3);
    assert.equal(bytes.readUInt16BE(bytes.length - 8), 40960);
    assert.equal(bytes.readUInt16BE(bytes.length - 6), 8193);
  };
  read("psd");
  for (const action of ["mergeDown", "flatten"]) {
    const merged = call({ op: "layers", doc, layer, action }).response;
    assert.equal(merged.rows.length, 1);
    assert.equal(merged.rows[0].precision, "RGB · 16 bit");
    read("psb");
    call({ op: "undo", doc });
  }
  const group = call({ op: "layers", doc, layer: rows[0].id, action: "group" }).response.added;
  const collapsed = call({ op: "layers", doc, group, action: "mergeGroup" }).response;
  assert.equal(collapsed.groups.length, 0);
  assert.equal(collapsed.rows.length, 2);
  read("psd");
  call({ op: "close", doc });
});

await test("pass-through groups retain native blend results and respect folder visibility", () => {
  const input = Buffer.alloc(42);
  input.write("8BPS");
  for (const [offset, value] of [[4, 1], [12, 1], [16, 1], [20, 1], [22, 16], [24, 1], [40, 16385]]) input.writeUInt16BE(value, offset);
  const { doc, rows } = call({ op: "open", name: "blend.psd" }, input).response;
  const layer = call({ op: "layers", action: "duplicate", doc, layer: rows[0].id }).response.added;
  call({ op: "layers", doc, action: "precisionAdjust", layer, channel: 0, delta: 1 });
  call({ op: "layers", doc, action: "clip", layer, clipped: true });
  call({ op: "update", doc, id: rows[0].id, opacity: 0.5 });
  const clipped = Buffer.from(call({ op: "export", doc, format: "psd", snapshot: true }).payload);
  assert.equal(clipped[23], 16);
  assert.equal(clipped.readUInt16BE(clipped.length - 4), 32770);
  assert.equal(clipped.readUInt16BE(clipped.length - 2), 32768);
  const reopened = call({ op: "open", name: "clip.psd" }, clipped).response;
  assert.ok(reopened.rows.some(row => row.clipped && row.precision));
  call({ op: "close", doc: reopened.doc });
  call({ op: "layers", doc, action: "clip", layer, clipped: false });
  call({ op: "update", doc, id: rows[0].id, opacity: 1 });
  const group = call({ op: "layers", action: "group", doc, layer }).response.added;
  const read = () => {
    const file = Buffer.from(call({ op: "export", doc, format: "psb", snapshot: true }).payload);
    assert.equal(file[23], 16);
    return file.readUInt16BE(file.length - 4);
  };
  const a = 16385 / 65535, b = 2 * a;
  for (const [blendMode, result] of Object.entries({
    multiply: a * b, screen: a + b - a * b, darken: a, lighten: b, difference: b - a,
    colorBurn: 0, colorDodge: a / (1 - b), plusLighter: a + b, plusDarker: 0,
    vividLight: a / (2 - 2 * b), linearLight: a + 2 * b - 1, hardMix: 0, pinLight: a,
    softLight: a + (2 * b - 1) * (Math.sqrt(a) - a), subtract: 0, divide: a / b,
    exclusion: a + b - 2 * a * b, overlay: 2 * a * b, hardLight: 1 - 2 * (1 - a) * (1 - b),
  })) {
    call({ op: "update", doc, id: layer, blendMode });
    assert.equal(read(), Math.round(result * 65535), blendMode);
  }
  call({ op: "update", doc, id: layer, blendMode: "multiply" });
  call({ op: "update", doc, id: group, opacity: 0.5 });
  assert.equal(read(), Math.round((a + a * b) * 0.5 * 65535));
  call({ op: "update", doc, id: group, blendMode: "normal" });
  assert.equal(read(), Math.round((a + b) * 0.5 * 65535));
  call({ op: "update", doc, id: group, visible: false });
  assert.equal(read(), 16385);
  call({ op: "close", doc });
});

await test("quarter turns preserve native samples in PSB layers and merged pixels", () => {
  for (const depth of [16, 32]) {
    const stride = depth / 8;
    const input = Buffer.alloc(40 + 4 * stride);
    input.write("8BPS");
    for (const [offset, value] of [[4, 1], [12, 1], [16, 2], [20, 2], [22, depth], [24, 1]]) input.writeUInt16BE(value, offset);
    const samples = depth === 16 ? [16385, 16386, 16387, 16388] : [3.125, -0.25, 1.5, 0.125];
    samples.forEach((v, i) => depth === 16 ? input.writeUInt16BE(v, 40 + i * stride) : input.writeFloatBE(v, 40 + i * stride));
    const { doc, rows } = call({ op: "open", name: "rotate.psd" }, input).response;
    call({ op: "place", doc, action: "rotate", layer: rows[0].id });
    let id = doc;
    for (const format of ["psb", "psd"]) {
      const file = Buffer.from(call({ op: "export", doc: id, format, snapshot: true }).payload);
      assert.equal(file[23], depth);
      assert.equal(file[25], 1);
      const pixels = file.subarray(-8 * stride);
      assert.deepEqual([0, 1, 2, 3].map(i => depth === 16 ? pixels.readUInt16BE(i * stride) : pixels.readFloatBE(i * stride)),
        [2, 0, 3, 1].map(i => samples[i]));
      call({ op: "close", doc: id });
      if (format === "psb") id = call({ op: "open", name: "rotated.psb" }, file).response.doc;
    }
  }
});

await test("exposure and per-channel edits retain native depth, grayscale and CMYK in merged and layer data", () => {
  for (const [mode, depth] of [[1, 16], [1, 32], [3, 16], [3, 32], [4, 8], [4, 16]]) {
    const stride = depth / 8;
    const input = Buffer.alloc(40 + 2 * mode * stride);
    input.write("8BPS");
    input.writeUInt16BE(1, 4);
    input.writeUInt16BE(mode, 12);
    input.writeUInt32BE(1, 14);
    input.writeUInt32BE(2, 18);
    input.writeUInt16BE(depth, 22);
    input.writeUInt16BE(mode, 24);
    for (let i = 0; i < mode * 2; i++) {
      if (depth === 32) input.writeFloatBE(i % 2 ? -0.25 : 3.125, 40 + i * 4);
      else if (depth === 16) input.writeUInt16BE((mode === 4 ? 0xe123 : 0x4123) + i, 40 + i * 2);
      else input[40 + i] = 220 + i;
    }
    const { doc, rows } = call({ op: "open", name: "samples.psd" }, input).response;
    const layer = rows[0].id;
    assert.equal(rows[0].components.length, mode);
    const change = { op: "layers", doc, action: "precisionAdjust", layer };
    assert.equal(call({ ...change, delta: -1 }).response.rows[0].exposure, -1);
    assert.equal(call({ op: "undo", doc }).response.rows[0].exposure, 0);
    call({ ...change, delta: 1, channel: 0 });
    const archive = call({ op: "export", doc, format: "easel" }).payload;
    const copy = call({ op: "open", name: "samples.easel.zip" }, archive).response;
    assert.equal(copy.rows[0].gains[0], 1);
    const check = (bytes, edited) => {
      const file = Buffer.from(bytes);
      assert.equal(file.readUInt16BE(22), depth);
      assert.equal(file.readUInt16BE(24), mode);
      const end = file.length - (mode + 1) * 2 * stride;
      assert.equal(file.readUInt16BE(end - 2), 0);
      for (let i = 0; i < mode * 2; i++) {
        const read = (buffer, at) => depth === 32 ? buffer.readFloatBE(at) : buffer.readUIntBE(at, stride);
        const value = read(input, 40 + i * stride);
        const max = 2 ** depth - 1;
        const scaled = mode === 4 ? max - 2 * (max - value) : 2 * value;
        assert.equal(read(file, end + i * stride), edited && i < 2 ? scaled : value);
      }
    };
    for (const format of ["psd", "psb"]) {
      const bytes = call({ op: "export", doc: copy.doc, format }).payload;
      check(bytes, true);
      const reopened = call({ op: "open", name: "again." + format }, bytes).response;
      check(call({ op: "export", doc: reopened.doc, format }).payload, true);
      call({ op: "close", doc: reopened.doc });
    }
    call({ op: "layers", doc: copy.doc, layer: copy.rows[0].id, action: "precisionReset" });
    check(call({ op: "export", doc: copy.doc, format: "psd" }).payload, false);
    const duplicate = call({ op: "layers", doc, layer, action: "duplicate" }).response.rows.find(row => row.id !== layer);
    call({ ...change, layer: duplicate.id, action: "precisionReset" });
    call({ op: "update", doc, id: duplicate.id, opacity: 0.5 });
    const stack = call({ op: "export", doc, format: "psd" }).payload;
    const roundTrip = call({ op: "open", name: "stack.psd" }, stack).response;
    assert.equal(roundTrip.rows.length, 2);
    assert.ok(roundTrip.rows.every(r => r.precision === rows[0].precision));
    const merged = Buffer.from(stack);
    const offset = stack.length - (mode + 1) * 2 * stride;
    const sample = (buf, index) => depth === 32 ? buf.readFloatBE(index) : buf.readUIntBE(index, stride);
    const base = sample(input, 40);
    const adjusted = mode === 4 ? 2 * base - (2 ** depth - 1) : 2 * base;
    assert.ok(Math.abs(sample(merged, offset) - (base + adjusted) / 2) <= 0.51);
    const preview = call({ op: "export", doc, format: "png", snapshot: true }).payload;
    const mixed = call({ op: "layers", doc, layer, action: "addImage", name: "Preview.png" }, preview).response;
    const added = mixed.rows.find(row => !row.precision);
    call({ op: "update", doc, id: added.id, visible: false });
    for (const format of ["psd", "psb"]) {
      const output = Buffer.from(call({ op: "export", doc, format, snapshot: true }).payload);
      assert.deepEqual(output.subarray(22, 26), input.subarray(22, 26));
      assert.deepEqual(output.subarray(offset - stack.length), merged.subarray(offset));
      const reopened = call({ op: "open", name: "mixed." + format }, output).response;
      assert.equal(reopened.rows.length, 3);
      assert.ok(reopened.rows.every(row => row.precision === rows[0].precision));
      call({ op: "close", doc: reopened.doc });
    }
    call({ op: "close", doc: roundTrip.doc });
    for (const id of [doc, copy.doc]) call({ op: "close", doc: id });
  }
});

await test("a native copy retains the original 16-bit grayscale Photoshop bytes", () => {
  const input = Buffer.alloc(44);
  input.write("8BPS");
  input.writeUInt16BE(1, 4);
  input.writeUInt16BE(1, 12);
  input.writeUInt32BE(1, 14);
  input.writeUInt32BE(1, 18);
  input.writeUInt16BE(16, 22);
  input.writeUInt16BE(1, 24);
  input.writeUInt16BE(0x8123, 40);
  const { doc, losses } = call({ op: "open", name: "gray.psd" }, input).response;
  assert.ok(losses.length >= 2);
  const zip = call({ op: "export", doc, format: "easel" }).payload;
  const original = execFileSync("python3", ["-c", "import sys,io,zipfile;sys.stdout.buffer.write(zipfile.ZipFile(io.BytesIO(sys.stdin.buffer.read())).read('Layers/Original.psd'))"], { input: zip });
  assert.deepEqual(original, input);
  call({ op: "close", doc });
});

await test("export slices can be recalled, resized, removed and restored independently", () => {
  const { doc } = call({ op: "new", width: 80, height: 60 }).response;
  call({ op: "select", doc, shape: "rectangle", rect: [4, 8, 32, 20] });
  const [slice] = call({ op: "layers", doc, action: "saveSlice", name: "Icon" }).response.slices;
  const file = call({ op: "export", doc, format: "easel" }).payload;
  const copy = call({ op: "open", name: "artwork.easel" }, file).response;
  assert.deepEqual(copy.slices, [slice]);
  assert.deepEqual(copy.boards, []);
  assert.ok(call({ op: "select", doc: copy.doc, shape: "slice", id: slice.id }).response.selection);
  call({ op: "resize", doc: copy.doc, width: 160, height: 120 });
  const input = call({ op: "export", doc: copy.doc, format: "assets", snapshot: true }).payload;
  const sizes = execFileSync("python3", ["-c", "import sys,io,zipfile,struct,json;z=zipfile.ZipFile(io.BytesIO(sys.stdin.buffer.read()));print(json.dumps([struct.unpack('>II',z.read(n)[16:24]) for n in z.namelist() if 'Icon' in n]))"], { input });
  assert.deepEqual(JSON.parse(sizes), [[64,40],[32,20],[16,10]]);
  assert.deepEqual(call({ op: "layers", doc: copy.doc, action: "deleteSlice", id: slice.id }).response.slices, []);
  assert.deepEqual(call({ op: "undo", doc: copy.doc }).response.slices, [slice]);
  for (const id of [doc, copy.doc]) call({ op: "close", doc: id });
});

await test("artboards export at three sizes with safe distinct filenames", () => {
  const { doc } = call({ op: "new", width: 32, height: 24 }).response;
  call({ op: "select", doc, shape: "rectangle", rect: [2, 2, 16, 12] });
  for (let i = 0; i < 2; ++i) {
    const board = call({ op: "layers", doc, action: "board" }).response.boards.at(-1);
    call({ op: "layers", doc, action: "manage", id: board.id, name: "../a:b" });
  }
  const input = call({ op: "export", doc, format: "assets", snapshot: true }).payload;
  const sizes = execFileSync("python3", ["-c", "import sys,io,zipfile,struct,json;z=zipfile.ZipFile(io.BytesIO(sys.stdin.buffer.read()));assert len(set(z.namelist()))==6 and all('/' not in n for n in z.namelist());print(json.dumps([struct.unpack('>II',z.read(n)[16:24]) for n in z.namelist()]))"], { input });
  assert.deepEqual(JSON.parse(sizes), [[16,12],[8,6],[4,3],[16,12],[8,6],[4,3]]);
  call({ op: "close", doc });
});

await test("rotating selected layers preserves spacing around a common center", () => {
  const { doc } = call({ op: "new", width: 64, height: 64, fill: [0, 0, 0, 0] }).response;
  const square = x => call({ op: "vector", doc, action: "add", paths: [{
    closed: true, fill: [1, 0, 0, 1], stroke: null, strokeWidth: 0,
    nodes: [[x, 28], [x + 8, 28], [x + 8, 36], [x, 36]].map(([x,y]) => ({ x, y, in: null, out: null, smooth: false })),
  }] }).response.added;
  const a = square(12), b = square(44);
  call({ op: "place", doc, action: "rotate", layer: a, peers: [b] });
  const pixels = call({ op: "render", doc }).payload;
  for (const y of [16, 48]) near(pixel(pixels, 64, 32, y), [255, 0, 0, 255]);
  assert.equal(pixel(pixels, 64, 16, 32)[3], 0);
  call({ op: "undo", doc });
  near(pixel(call({ op: "render", doc }).payload, 64, 16, 32), [255, 0, 0, 255]);
  call({ op: "close", doc });
});

await test("multi-layer placement is one undo step and respects locks", () => {
  const { doc, rows } = call({ op: "new", width: 32, height: 24 }).response;
  const layer = rows[0].id;
  const add = () => call({ op: "layers", doc, layer, action: "add" }).response.added;
  const peer = add(), locked = add();
  call({ op: "update", doc, id: locked, locked: true });
  const place = () => call({ op: "place", doc, layer, action: "scale", peers: [peer, locked, peer], value: 2 }).response.rows;
  const result = place();
  for (const row of result) assert.equal(row.scale, row.id === locked ? 1 : 2);
  assert.ok(call({ op: "undo", doc }).response.rows.every(row => row.scale === 1));
  call({ op: "close", doc });
});

await test("Photoshop vector masks remain independent of painted masks after moving nodes", () => {
  const start = call({ op: "new", width: 96, height: 64, fill: [0, 0, 0, 0] }).response;
  let doc = start.doc;
  const path = { closed: true, fill: [1, 0, 0, 1], stroke: null, strokeWidth: 0,
    nodes: [[24,12],[72,12],[72,52],[24,52]].map(([x,y]) => ({ x, y, in: null, out: null, smooth: false })) };
  let layer = call({ op: "vector", doc, action: "add", paths: [path] }).response.added;
  call({ op: "select", doc, shape: "rectangle", rect: [0, 0, 48, 64] });
  call({ op: "layers", doc, layer, action: "addMask" });
  for (const format of ["psd", "psb"]) {
    const file = Buffer.from(call({ op: "export", doc, format, snapshot: true }).payload);
    assert.ok(file.includes("8BIMvmsk"));
    call({ op: "close", doc });
    const copy = call({ op: "open", name: "mask." + format }, file).response;
    doc = copy.doc;
    const row = copy.rows.find(r => r.type === "vector");
    assert.ok(row.masked && row.maskEnabled);
    layer = row.id;
    const image = call({ op: "render", doc }).payload;
    near(pixel(image, 96, 46, 32), [255, 0, 0, 255]);
    near(pixel(image, 96, 50, 32), [0, 0, 0, 0]);
    call({ op: "layers", doc, layer, action: "enableMask", enabled: false });
    near(pixel(call({ op: "render", doc }).payload, 96, 50, 32), [255, 0, 0, 255]);
    call({ op: "layers", doc, layer, action: "enableMask", enabled: true });
    const paths = call({ op: "paths", doc, layer }).response.paths;
    near([paths[0].nodes[0].x], [format === "psd" ? 24 : 8], 0.001);
    paths[0].nodes[0].x = paths[0].nodes[3].x = 8;
    call({ op: "vector", doc, layer, action: "set", paths });
  }
  call({ op: "close", doc });
});

await test("Photoshop strokes preserve open lines and outlined gradients as editable shapes", () => {
  for (const closed of [true, false]) {
    const { doc } = call({ op: "new", width: 48, height: 48, fill: [0, 0, 0, 0] }).response;
    const nodes = [[8,8],[40,8],[40,40],[8,40]].slice(0, closed ? 4 : 2).map(([x,y]) => ({ x, y, smooth: false }));
    const stroke = [0, 0, 1, 0.5];
    const paths = [{ closed, fill: closed ? [1, 0, 0, 1] : null, stroke, strokeWidth: 3, nodes }];
    const layer = call({ op: "vector", doc, action: "add", paths }).response.added;
    const strokeStyle = { cap: "square", join: "bevel", dash: "dashed", alignment: closed ? "outside" : "center" };
    call({ op: "vector", doc, layer, action: "style", strokeStyle, ...(closed ? { gradient: "linear" } : {}) });
    for (const format of ["psd", "psb"]) {
      const file = call({ op: "export", doc, format, snapshot: true }).payload;
      const bytes = Buffer.from(file);
      for (const key of ["vstk", "vsms", "vscg"]) assert.ok(bytes.includes(Buffer.from(key)), key);
      const blend = bytes.lastIndexOf(Buffer.from("8BIMnorm"), bytes.indexOf(Buffer.from("8BIMvstk")));
      assert.ok(blend >= 0);
      assert.equal(bytes[blend + 10] & 0x18, 0x18);
      const copy = call({ op: "open", name: "stroke." + format }, file).response;
      const shape = copy.rows.find(r => r.type === "vector");
      const result = call({ op: "paths", doc: copy.doc, layer: shape.id }).response.paths[0];
      assert.equal(result.closed, closed);
      assert.equal(result.nodes.length, nodes.length);
      assert.deepEqual(result.stroke, stroke);
      assert.equal(result.strokeWidth, 3);
      for (const [key, value] of Object.entries(strokeStyle)) assert.equal(result.strokeStyle[key], value);
      if (closed) assert.equal(result.gradient.kind, "linear");
      else assert.equal(result.fill, null);
      call({ op: "close", doc: copy.doc });
    }
    call({ op: "close", doc });
  }
});

await test("Unmasked Photoshop color and gradient fills stay editable across saves", () => {
  const { doc } = call({ op: "new", width: 40, height: 40 }).response;
  const path = { closed: true, fill: [1, 0, 0, 1], stroke: null, strokeWidth: 0,
    nodes: [[5,5],[35,5],[35,35],[5,35]].map(([x,y]) => ({ x, y, in: null, out: null, smooth: false })) };
  const layer = call({ op: "vector", doc, action: "add", paths: [path] }).response.added;
  for (const format of ["psd", "psb"]) {
    if (format === "psb") call({ op: "vector", doc, action: "style", layer, gradient: "linear", angle: 0,
      stops: [0, 1, 0, 0, 1, 1, 0, 0, 1, 1] });
    const source = Buffer.from(call({ op: "export", doc, format, snapshot: true }).payload);
    const mask = source.indexOf("8BIMvmsk");
    assert.ok(mask > 0);
    source.write("test", mask + 4);
    const copy = call({ op: "open", name: "fill." + format }, source).response;
    const shape = copy.rows.find(r => r.type === "vector");
    assert.ok(shape);
    const image = call({ op: "render", doc: copy.doc }).payload;
    near(pixel(image, 40, 0, 0), [255, 0, 0, 255], 5);
    near(pixel(image, 40, 39, 39), format === "psd" ? [255, 0, 0, 255] : [0, 0, 255, 255], 5);
    const saved = Buffer.from(call({ op: "export", doc: copy.doc, format, snapshot: true }).payload);
    assert.ok(saved.includes(format === "psd" ? "8BIMSoCo" : "8BIMGdFl"));
    assert.ok(!saved.includes("8BIMvmsk"));
    call({ op: "close", doc: copy.doc });
  }
  call({ op: "close", doc });
});

await test("Photoshop gradient layers keep editable paths and transparency after a second save", () => {
  const { doc } = call({ op: "new", width: 48, height: 48, fill: [0, 0, 0, 0] }).response;
  const path = { closed: true, fill: [1, 0, 0, 1], stroke: null, strokeWidth: 0,
    nodes: [[5,5],[43,5],[43,43],[5,43]].map(([x,y]) => ({ x, y, in: null, out: null, smooth: false })) };
  const layer = call({ op: "vector", doc, action: "add", paths: [path] }).response.added;
  function roundTrip(id, format, gradient, angle) {
    const file = call({ op: "export", doc: id, format, snapshot: true }).payload;
    assert.ok(Buffer.from(file).includes(Buffer.from("GdFl")));
    const copy = call({ op: "open", name: "shape." + format }, file).response;
    const shape = copy.rows.find(r => r.type === "vector");
    const restored = call({ op: "paths", doc: copy.doc, layer: shape.id }).response.paths[0];
    assert.equal(restored.nodes.length, 4);
    assert.equal(restored.gradient.kind, gradient);
    assert.equal(restored.gradient.angle, angle);
    assert.deepEqual(restored.gradient.stops[1], { location: 0.25, color: [0, 1, 0, 0.5] });
    return { doc: copy.doc, layer: shape.id };
  }
  for (const gradient of ["linear", "angular", "reflected", "radial", "diamond"]) {
    const stops = [0, 1, 0, 0, 1, 0.25, 0, 1, 0, 0.5, 1, 0, 0, 1, 1];
    call({ op: "vector", doc, action: "style", layer, gradient, angle: -30, stops });
    const first = roundTrip(doc, "psd", gradient, -30);
    call({ op: "vector", ...first, action: "style", angle: 15 });
    const second = roundTrip(first.doc, "psb", gradient, 15);
    for (const id of [first.doc, second.doc]) call({ op: "close", doc: id });
  }
  call({ op: "close", doc });
});

await test("Photoshop exports solid shape nodes and converts supported filters to smart filters", () => {
  const { doc, rows } = call({ op: "new", width: 40, height: 40 }).response;
  const path = { closed: true, fill: [1, 0, 0, 1], stroke: null, strokeWidth: 0,
    nodes: [[5,5],[32,5],[32,32],[5,32]].map(([x,y]) => ({ x, y, in: null, out: null, smooth: false })) };
  call({ op: "vector", doc, action: "add", paths: [path] });
  call({ op: "layers", doc, layer: rows[0].id, action: "style", kind: "blur" });
  const file = call({ op: "export", doc, format: "psd" }).payload;
  for (const key of ["SoCo", "vmsk", "SoLd"]) assert.ok(Buffer.from(file).includes(Buffer.from(key)), key);
  const copy = call({ op: "open", name: "shape.psd" }, file).response;
  const shape = copy.rows.find(r => r.type === "vector");
  assert.equal(call({ op: "paths", doc: copy.doc, layer: shape.id }).response.paths[0].nodes.length, 4);
  assert.ok(copy.rows.some(r => r.type === "smart"));
  near(pixel(call({ op: "render", doc: copy.doc }).payload, 40, 20, 20), [255,0,0,255]);
  for (const id of [doc, copy.doc]) call({ op: "close", doc: id });
});

await test("extending the canvas keeps original layers and fills the border", () => {
  const { doc, rows } = call({ op: "new", width: 10, height: 10, fill: [1, 0, 0, 1] }).response;
  const result = call({ op: "resize", doc, canvas: true, extend: true, width: 16, height: 14 }).response;
  assert.equal(result.rows.length, 2);
  near(pixel(call({ op: "render", doc }).payload, 16, 0, 0), [255, 0, 0, 255]);
  call({ op: "update", doc, id: rows[0].id, visible: false });
  assert.equal(pixel(call({ op: "render", doc }).payload, 16, 8, 7)[3], 0);
  call({ op: "close", doc });
});

await test("2x super resolution preserves opacity and stays undoable", () => {
  const { doc, canEnlarge } = call({ op: "new", width: 32, height: 16, fill: [1, 0, 0, 0.5] }).response;
  assert.ok(canEnlarge);
  const result = call({ op: "enlarge", doc }).response;
  assert.equal(result.width, 64);
  assert.equal(result.height, 32);
  near(pixel(call({ op: "render", doc }).payload, 64, 0, 0), [255, 0, 0, 128]);
  assert.equal(call({ op: "undo", doc }).response.width, 32);
  call({ op: "close", doc });
  const large = call({ op: "new", width: 15001, height: 1 }).response;
  assert.equal(large.canEnlarge, false);
  assert.equal(engine.call({ op: "enlarge", doc: large.doc }).response.ok, false);
  call({ op: "close", doc: large.doc });
});

await test("generative fill and expand clip model results, reject stale replies and undo atomically", () => {
  const { doc, rows } = call({ op: "new", width: 96, height: 64, fill: [1, 0, 0, 1] }).response;
  const plan = (extra = {}) => {
    const { response, payload } = call({ op: "generationRequest", doc, prompt: " sky ", ...extra });
    const request = JSON.parse(new TextDecoder().decode(payload));
    assert.equal(request.prompt, "sky");
    assert.equal(request.save_images, false);
    assert.ok(request.mask.startsWith("iVBOR"));
    assert.ok(request.init_images[0].startsWith("iVBOR"));
    const image = call({ op: "new", width: request.width, height: request.height, fill: [0, 0, 1, 1] }).response.doc;
    const png = call({ op: "export", doc: image, format: "png" }).payload;
    const reply = new TextEncoder().encode(JSON.stringify({ images: [Buffer.from(png).toString("base64")] }));
    call({ op: "close", doc: image });
    return { action: { op: "generationApply", doc, token: response.token }, reply };
  };
  assert.equal(engine.call({ op: "generationRequest", doc, prompt: "sky" }).response.ok, false);
  const select = x => call({ op: "select", doc, shape: "rectangle", rect: [x, 6, 20, 18] });
  select(4);
  const stale = plan();
  select(5);
  assert.equal(engine.call(stale.action, stale.reply).response.ok, false);
  const bad = plan();
  assert.equal(engine.call(bad.action, new TextEncoder().encode('{"images":[]}')).response.ok, false);
  const cancelled = plan();
  call({ ...cancelled.action, op: "generationCancel" });
  assert.equal(engine.call(cancelled.action, cancelled.reply).response.ok, false);
  assert.equal(call({ op: "describe", doc }).response.canUndo, false);
  const fill = plan();
  const updated = call(fill.action, fill.reply).response;
  assert.equal(updated.rows.length, 2);
  assert.equal(updated.rows[0].masked, true);
  assert.equal(updated.rows[1].id, rows[0].id);
  const render = () => call({ op: "render", doc }).payload;
  near(pixel(render(), 96, 12, 12), [0, 0, 255, 255]);
  near(pixel(render(), 96, 12, 54), [255, 0, 0, 255]);
  assert.equal(call({ op: "undo", doc }).response.rows.length, 1);
  const grow = plan({ width: 119, height: 90 });
  const expanded = call(grow.action, grow.reply).response;
  assert.equal(expanded.width, 119);
  assert.equal(expanded.rows[1].masked, true);
  near(pixel(render(), 119, 2, 2), [0, 0, 255, 255]);
  near(pixel(render(), 119, 12, 13), [255, 0, 0, 255]);
  const before = call({ op: "undo", doc }).response;
  assert.equal(before.width, 96);
  assert.equal(before.rows.length, 1);
  call({ op: "close", doc });
});

await test("type actions replay changed fields on whole characters and keep the destination text", () => {
  const { doc, rows } = call({ op: "new", width: 320, height: 120 }).response;
  const type = string => call({ op: "text", doc, layer: rows[0].id, x: 100, y: 50, string, color: [0, 0, 0, 1] }).response.rows.find(r => r.text?.string === string).id;
  const source = type("H2O"), target = type("A🎨B");
  const step = (action, layer, extra = {}) => call({ op: "layers", doc, layer, action, ...extra }).response;
  step("textRun", target, { start: 1, length: 2, italic: true });
  step("recordAction", source);
  step("textRun", source, { start: 1, length: 1, script: "sub", fontName: "Georgia" });
  call({ op: "update", doc, id: source, text: { tracking: 0.05 } });
  assert.equal(step("stopAction", source).actionSteps, 2);
  const archive = call({ op: "export", doc, format: "easel" }).payload;
  const copy = call({ op: "open", name: "type.easel.zip" }, archive).response;
  const result = call({ op: "layers", doc: copy.doc, layer: target, action: "playAction" }).response.rows.find(r => r.id === target).text;
  assert.equal(result.string, "A🎨B");
  assert.equal(result.tracking, 0.05);
  assert.deepEqual(result.runs, [{ start: 1, length: 2, fontName: "Georgia", italic: true, size: 0.65, baseline: -0.2 }]);
  assert.equal(call({ op: "undo", doc: copy.doc }).response.rows.find(r => r.id === target).text.runs[0].fontName, undefined);
  step("addMask", source);
  step("addMask", target);
  step("recordAction", source);
  step("enableMask", source, { enabled: false });
  assert.equal(step("stopAction", source).actionSteps, 1);
  assert.equal(step("batchAction", source).rows.find(r => r.id === target).maskEnabled, false);
  call({ op: "close", doc: copy.doc });
  call({ op: "close", doc });
});

await test("a custom tip embedded by another editor stays in the action", () => {
  const { doc, rows } = call({ op: "new", width: 64, height: 64, fill: [0, 0, 0, 0] }).response;
  const layer = rows[0].id;
  const input = call({ op: "export", doc, format: "png", snapshot: true }).payload;
  call({ op: "layers", doc, layer, action: "recordAction" });
  call({ op: "stroke", doc, layer, points: [32, 32, 1], size: 32 });
  call({ op: "layers", doc, layer, action: "stopAction" });
  const archive = call({ op: "export", doc, format: "easel" }).payload;
  const raw = rawPixels(128, 128, (_, y) => [255, 255, 255, y < 32 ? 255 : 0]);
  const stamp = call({ op: "open", name: "tip.heic" }, raw).response.doc;
  const tip = call({ op: "export", doc: stamp, format: "png", snapshot: true }).payload;
  const custom = execFileSync("python3", ["-c", `
import io,sys,zipfile,json
src = zipfile.ZipFile(io.BytesIO(sys.stdin.buffer.read()))
data = io.BytesIO()
with zipfile.ZipFile(data, "w") as out:
    for name in src.namelist():
        item = src.read(name)
        if name == "Manifest.json":
            manifest = json.loads(item)
            stroke = manifest["recordedAction"]["steps"][0]["brush"]["_0"]
            stroke["settings"]["tip"] = "custom"
            stroke["tipData"] = sys.argv[1]
            item = json.dumps(manifest).encode()
        out.writestr(name, item)
sys.stdout.buffer.write(data.getvalue())
`, Buffer.from(tip).toString("base64")], { input: archive });
  const copy = call({ op: "open", name: "custom.easel" }, custom).response;
  const png = call({ op: "actionImage", doc: copy.doc }, input).payload;
  const result = call({ op: "open", name: "replay.png" }, png).response;
  const pixels = call({ op: "render", doc: result.doc }).payload;
  assert.equal(pixel(pixels, 64, 32, 32)[3], 0);
  assert.ok(pixel(pixels, 64, 32, 19)[3] > 0);
  for (const id of [doc, stamp, copy.doc, result.doc]) call({ op: "close", doc: id });
});

await test("recorded flood fill follows the new image boundary and skips locked layers", () => {
  const { doc, rows } = call({ op: "new", width: 32, height: 24 }).response;
  const layer = rows[0].id;
  const run = action => call({ op: "layers", doc, layer, action }).response;
  const other = run("duplicate").added;
  call({ op: "stroke", doc, layer: other, points: [16, 0, 1, 16, 24, 1], size: 4, color: [0, 0, 0, 1] });
  const locked = run("duplicate").added;
  call({ op: "update", doc, id: locked, locked: true });
  run("recordAction");
  call({ op: "fill", doc, layer, x: 3, y: 4, color: [1, 0, 0, 1] });
  run("stopAction");
  run("batchAction");
  const at = id => call({ op: "thumbnail", doc, layer: id, size: 32 }).payload;
  near(pixel(at(locked), 32, 4, 8), [255, 255, 255, 255]);
  const target = at(other);
  near(pixel(target, 32, 4, 8), [255, 0, 0, 255]);
  near(pixel(target, 32, 26, 8), [255, 255, 255, 255]);
  call({ op: "close", doc });
});

await test("actions replay both drag and command reordering relative to the target", () => {
  for (const drag of [true, false]) {
    const { doc, rows } = call({ op: "new", width: 16, height: 16 }).response;
    const layer = rows[0].id;
    const run = (action, extra = {}) => call({ op: "layers", doc, layer, action, ...extra }).response;
    run("duplicate");
    const initial = run("duplicate").rows.map(row => row.id);
    run("recordAction");
    if (drag) run("moveRow", { from: 2, to: 0 });
    else run("moveBy", { offset: 1 });
    const stopped = run("stopAction");
    assert.equal(stopped.actionSteps, 1);
    assert.equal(stopped.rows[drag ? 0 : 1].id, layer);
    const target = initial[1];
    const played = run("playAction", { layer: target });
    assert.equal(played.rows[drag ? 0 : 1].id, target);
    assert.deepEqual(call({ op: "undo", doc }).response.rows.map(row => row.id), stopped.rows.map(row => row.id));
    call({ op: "close", doc });
  }
});

await test("recorded selection masks scale, invert once across a batch and leave the document clean", () => {
  const { doc, rows } = call({ op: "new", width: 24, height: 20 }).response;
  const layer = rows[0].id;
  const run = action => call({ op: "layers", doc, action, layer }).response;
  run("duplicate");
  run("duplicate");
  call({ op: "select", doc, shape: "rectangle", rect: [2, 2, 6, 6] });
  run("recordAction");
  call({ op: "select", doc, shape: "rectangle", rect: [12, 4, 6, 8], mode: "add" });
  call({ op: "select", doc, shape: "invert" });
  run("stopAction");
  const saved = call({ op: "export", doc, format: "easel", snapshot: true }).payload;
  const copy = call({ op: "open", name: "mask.easel" }, saved).response.doc;
  call({ op: "resize", doc: copy, width: 48, height: 40 });
  call({ op: "export", doc: copy, format: "easel" });
  assert.equal(call({ op: "saved", doc: copy }).response.edited, false);
  const played = call({ op: "layers", doc: copy, action: "batchAction", layer }).response;
  assert.ok(played.selection);
  assert.equal(played.edited, false);
  call({ op: "clear", doc: copy, layer });
  for (const row of played.rows.filter(r => r.id !== layer)) call({ op: "update", doc: copy, id: row.id, visible: false });
  const pixels = call({ op: "render", doc: copy }).payload;
  assert.equal(pixel(pixels, 48, 8, 8)[3], 255);
  assert.equal(pixel(pixels, 48, 30, 16)[3], 255);
  assert.equal(pixel(pixels, 48, 20, 16)[3], 0);
  for (const id of [doc, copy]) call({ op: "close", doc: id });
});

await test("selection actions scale after reopening and travel through history with layer edits", () => {
  const { doc, rows } = call({ op: "new", width: 32, height: 32 }).response;
  const layer = rows[0].id;
  const run = (action, key = doc) => call({ op: "layers", doc: key, layer, action }).response;
  const select = (shape, rect, key = doc) => call({ op: "select", doc: key, shape, rect }).response.selection;
  run("recordAction");
  select("rectangle", [2, 3, 10, 7]);
  select("invert");
  const stopped = run("stopAction");
  assert.equal(stopped.actionSteps, 2);
  assert.equal(stopped.actionEditsLayers, false);
  const saved = call({ op: "export", doc, format: "easel", snapshot: true }).payload;
  const copy = call({ op: "open", name: "selection.easel" }, saved).response.doc;
  call({ op: "resize", doc: copy, width: 64, height: 96 });
  select("rectangle", [4, 9, 20, 21], copy);
  const expected = select("invert", null, copy);
  const prior = select("all", null, copy);
  const played = run("playAction", copy);
  assert.equal(played.selection, expected);
  assert.equal(call({ op: "undo", doc: copy }).response.selection, prior);
  assert.equal(call({ op: "redo", doc: copy }).response.selection, expected);
  assert.equal(call({ op: "history", doc: copy, index: played.historyIndex - 1 }).response.selection, prior);
  run("recordAction", copy);
  select("none", null, copy);
  call({ op: "update", doc: copy, id: layer, opacity: 0.25 });
  assert.equal(run("stopAction", copy).actionEditsLayers, true);
  call({ op: "update", doc: copy, id: layer, opacity: 1 });
  select("all", null, copy);
  assert.equal(run("playAction", copy).selection, null);
  const undone = call({ op: "undo", doc: copy }).response;
  assert.equal(undone.selection, prior);
  assert.equal(undone.rows[0].opacity, 1);
  const redone = call({ op: "redo", doc: copy }).response;
  assert.equal(redone.selection, null);
  assert.equal(redone.rows[0].opacity, 0.25);
  for (const id of [doc, copy]) call({ op: "close", doc: id });
});

await test("recorded fills and selection edits match the source after reopening", () => {
  const { doc, rows } = call({ op: "new", width: 40, height: 32 }).response;
  const layer = rows[0].id;
  const input = call({ op: "export", doc, format: "png", snapshot: true }).payload;
  call({ op: "layers", doc, layer, action: "recordAction" });
  call({ op: "fill", doc, layer, x: 2, y: 1, color: [0, 0, 1, 1] });
  call({ op: "select", doc, shape: "rectangle", rect: [4, 4, 24, 24] });
  call({ op: "gradient", doc, layer, line: [4, 4, 28, 4], stops: [0, 1, 0, 0, 1, 1, 0, 1, 0, 1] });
  call({ op: "withSelection", doc, layer, action: "stroke", color: [0, 0, 0, 1], width: 2 });
  call({ op: "select", doc, shape: "rectangle", rect: [8, 8, 12, 12] });
  call({ op: "withSelection", doc, layer, action: "fill", color: [1, 1, 0, 1] });
  call({ op: "select", doc, shape: "rectangle", rect: [10, 10, 4, 4] });
  call({ op: "clear", doc, layer });
  assert.equal(call({ op: "layers", doc, layer, action: "stopAction" }).response.actionSteps, 8);
  const source = call({ op: "render", doc }).payload;
  near(pixel(source, 40, 1, 1), [0, 0, 255, 255]);
  near(pixel(source, 40, 16, 16), [255, 255, 0, 255]);
  assert.equal(pixel(source, 40, 12, 12)[3], 0);
  const copy = call({ op: "open", name: "fills.easel" }, call({ op: "export", doc, format: "easel" }).payload).response;
  const png = call({ op: "actionImage", doc: copy.doc }, input).payload;
  const result = call({ op: "open", name: "batch.png" }, png).response;
  assert.deepEqual(call({ op: "render", doc: result.doc }).payload, source);
  for (const id of [doc, copy.doc, result.doc]) call({ op: "close", doc: id });
});

await test("recorded brush symmetry, selection and erasing survive archive and batch resizing", () => {
  const { doc, rows } = call({ op: "new", width: 32, height: 32 }).response;
  const layer = rows[0].id;
  const run = (action, id = layer) => call({ op: "layers", doc, action, layer: id }).response;
  const target = run("duplicate").added;
  run("recordAction");
  call({ op: "select", doc, shape: "rectangle", rect: [0, 0, 32, 16] });
  const brush = { op: "stroke", doc, layer, kind: "paint", symmetry: "vertical",
    color: [1, 0, 0, 1], size: 6, points: [8, 1, 1, 8, 30, 1] };
  assert.equal(call(brush).response.actionSteps, 2);
  call({ op: "select", doc, shape: "none" });
  call({ ...brush, kind: "erase", symmetry: "off", points: [16, 1, 1, 16, 30, 1] });
  assert.equal(run("stopAction").actionSteps, 4);
  call({ op: "update", doc, id: layer, visible: false });
  run("playAction", target);
  const check = (id, scale) => {
    const pixels = call({ op: "render", doc: id }).payload;
    const at = (x, y) => pixel(pixels, 32 * scale, x * scale, y * scale);
    for (const x of [8, 24]) {
      near(at(x, 8), [255, 0, 0, 255]);
      near(at(x, 24), [255, 255, 255, 255]);
    }
    assert.equal(at(16, 20)[3], 0);
  };
  check(doc, 1);
  call({ op: "undo", doc });
  near(pixel(call({ op: "render", doc }).payload, 32, 8, 8), [255, 255, 255, 255]);
  const archive = call({ op: "export", doc, format: "easel" }).payload;
  const copy = call({ op: "open", name: "strokes.easel" }, archive).response;
  const larger = call({ op: "new", width: 64, height: 64 }).response;
  const png = call({ op: "export", doc: larger.doc, format: "png", snapshot: true }).payload;
  const batch = call({ op: "actionImage", doc: copy.doc }, png).payload;
  const saved = call({ op: "open", name: "painted.png" }, batch).response;
  check(saved.doc, 2);
  for (const id of [doc, copy.doc, larger.doc, saved.doc]) call({ op: "close", doc: id });
});

await test("Actions replay existing layer pairs atomically and avoid overlapping batch targets", () => {
  let { doc, rows } = call({ op: "new", width: 12, height: 10 }).response;
  const step = (action, layer) => call({ op: "layers", doc, action, layer }).response;
  const update = (id, data) => call({ op: "update", doc, id, ...data }).response;
  const root = rows[0].id;
  const peer = step("duplicate", root).added;
  const a = step("duplicate", peer).added;
  const b = step("duplicate", a).added;
  const c = step("duplicate", b).added;
  const d = step("duplicate", c).added;
  const end = step("duplicate", d).added;
  step("recordAction", root);
  update(root, { opacity: 0.6 });
  update(peer, { opacity: 0.25 });
  call({ op: "fill", doc, layer: peer, x: 1, y: 1, color: [1, 0, 0, 1] });
  const stopped = step("stopAction", peer);
  assert.equal(stopped.actionSteps, 3);
  assert.equal(stopped.actionEditsLayers, false);
  const input = call({ op: "export", doc, format: "png", snapshot: true }).payload;
  assert.equal(engine.call({ op: "actionImage", doc }, input).response.ok, false);
  const archive = call({ op: "export", doc, format: "easel", snapshot: true }).payload;
  call({ op: "close", doc });
  doc = call({ op: "open", name: "pairs.easel" }, archive).response.doc;
  const values = state => [a, b, c, d, end].map(id => state.rows.find(row => row.id === id).opacity);
  update(b, { locked: true });
  assert.deepEqual(values(step("playAction", a)), [1, 1, 1, 1, 1]);
  update(b, { locked: false });
  assert.deepEqual(values(step("playAction", end)), [1, 1, 1, 1, 1]);
  assert.deepEqual(values(step("playAction", a)), [0.6, 0.25, 1, 1, 1]);
  assert.deepEqual(values(call({ op: "undo", doc }).response), [1, 1, 1, 1, 1]);
  assert.deepEqual(values(step("batchAction", peer)), [0.6, 0.25, 0.6, 0.25, 1]);
  assert.deepEqual(values(call({ op: "undo", doc }).response), [1, 1, 1, 1, 1]);
  update(b, { visible: false });
  assert.deepEqual(values(step("batchAction", root)), [1, 1, 0.6, 0.25, 1]);
  call({ op: "undo", doc });
  update(b, { visible: true });
  step("recordAction", root);
  const duplicate = step("duplicate", peer).added;
  update(duplicate, { opacity: 0.45 });
  update(peer, { opacity: 0.35 });
  step("stopAction", duplicate);
  const created = step("batchAction", duplicate);
  assert.equal(created.rows.filter(row => row.opacity === 0.45).length, 3);
  assert.deepEqual(values(created), [1, 0.35, 1, 0.35, 1]);
  call({ op: "close", doc });
});

await test("actions rebuild folders, duplicates and painted layers on each destination", () => {
  const { doc, rows } = call({ op: "new", width: 12, height: 10 }).response;
  const root = rows[0].id;
  const step = (action, layer, extra = {}) => call({ op: "layers", doc, action, layer, ...extra }).response;
  const input = call({ op: "export", doc, format: "png", snapshot: true }).payload;
  const target = step("duplicate", root).added;
  const locked = step("duplicate", target).added;
  call({ op: "update", doc, id: locked, locked: true });
  step("recordAction", root);
  const folder = step("group", root).added;
  call({ op: "update", doc, id: folder, opacity: 0.75 });
  const copy = step("duplicate", root).added;
  call({ op: "update", doc, id: copy, opacity: 0.4 });
  step("clip", copy, { clipped: true });
  const paint = step("add", copy).added;
  call({ op: "fill", doc, layer: paint, x: 1, y: 1, color: [1, 0, 0, 1] });
  call({ op: "update", doc, id: root, opacity: 0.6 });
  const stopped = step("stopAction", paint);
  assert.equal(stopped.actionSteps, 8);
  const result = step("batchAction", paint);
  assert.equal(result.rows.length, stopped.rows.length + 3);
  assert.equal(result.rows.find(r => r.id === locked).opacity, 1);
  const original = result.rows.find(r => r.id === target);
  assert.equal(original.opacity, 0.6);
  assert.notEqual(original.groupID, folder);
  assert.equal(result.rows.find(r => r.id === original.groupID).opacity, 0.75);
  const children = result.rows.filter(r => r.groupID === original.groupID);
  assert.equal(children.length, 3);
  assert.equal(children.find(r => r.clipped).opacity, 0.4);
  assert.equal(call({ op: "undo", doc }).response.rows.length, stopped.rows.length);
  const archive = call({ op: "export", doc, format: "easel", snapshot: true }).payload;
  const saved = call({ op: "open", name: "recording.easel" }, archive).response;
  const output = call({ op: "actionImage", doc: saved.doc }, input).payload;
  const image = call({ op: "open", name: "output.png" }, output).response;
  const rgba = pixel(call({ op: "render", doc: image.doc }).payload, 12, 5, 5);
  assert.ok(rgba[0] > 180 && rgba[1] < 3 && Math.abs(rgba[3] - 191) <= 1);
  for (const id of [doc, saved.doc, image.doc]) call({ op: "close", doc: id });
});

await test("recorded moves and opacity replay after reopening and on a separate image", () => {
  const { doc, rows } = call({ op: "new", width: 16, height: 16 }).response;
  const layer = rows[0].id;
  const input = call({ op: "export", doc, format: "png", snapshot: true }).payload;
  const run = (action, id = layer) => call({ op: "layers", doc, layer: id, action }).response;
  const target = run("duplicate").added;
  assert.ok(run("recordAction").recordingAction);
  call({ op: "move", doc, layer, dx: 2, dy: 0 });
  call({ op: "move", doc, layer, dx: 2, dy: 0 });
  call({ op: "update", doc, id: layer, opacity: 0.5 });
  const stopped = run("stopAction");
  assert.equal(stopped.recordingAction, false);
  assert.equal(stopped.actionSteps, 2);
  assert.equal(run("playAction", target).rows.find(row => row.id === target).opacity, 0.5);
  assert.equal(call({ op: "undo", doc }).response.rows.find(row => row.id === target).opacity, 1);
  call({ op: "update", doc, id: target, locked: true });
  assert.equal(run("batchAction").rows.find(row => row.id === target).opacity, 1);
  run("recordAction");
  assert.equal(run("cancelAction").actionSteps, 2);
  const archive = call({ op: "export", doc, format: "easel" }).payload;
  const copy = call({ op: "open", name: "action.easel" }, archive).response;
  assert.equal(copy.actionSteps, 2);
  const output = call({ op: "actionImage", doc: copy.doc }, input).payload;
  const image = call({ op: "open", name: "export.png" }, output).response;
  const pixels = call({ op: "render", doc: image.doc }).payload;
  assert.equal(pixel(pixels, 16, 1, 5)[3], 0);
  assert.ok(Math.abs(pixel(pixels, 16, 8, 5)[3] - 128) <= 1);
  for (const id of [doc, copy.doc, image.doc]) call({ op: "close", doc: id });
});

await test("saved filters replay across layers and skip locked batch targets", () => {
  const { doc, rows } = call({ op: "new", width: 32, height: 24 }).response;
  const run = (action, layer = rows[0].id) => call({ op: "layers", doc, layer, action }).response;
  const to = run("add").added, locked = run("add").added;
  call({ op: "update", doc, id: locked, locked: true });
  run("autoNoise");
  assert.equal(run("saveFilters").hasSavedFilters, true);
  run("replayFilters", to);
  const result = run("batchFilters");
  assert.equal(result.rows.find(r => r.id === to).filters, 2);
  assert.equal(result.rows.find(r => r.id === locked).filters, 0);
  const input = call({ op: "export", doc, format: "easel" }).payload;
  assert.ok(call({ op: "open", name: "filters.easel.zip" }, input).response.hasSavedFilters);
  call({ op: "close", doc });
});

for (const path of process.argv.slice(2)) {
  await test(`opens ${basename(path)}`, async () => {
    const bytes = new Uint8Array(await readFile(path));
    const { response } = call({ op: "open", name: basename(path) }, bytes);
    const { response: size } = call({ op: "render", doc: response.doc, maxSize: 512 });
    console.log(`     ${response.width}×${response.height}, ${response.rows.length} rows, rendered ${size.width}×${size.height}`);
  });
}

console.log(failures ? `${failures} failed` : "All passed");
process.exit(failures ? 1 : 0);
