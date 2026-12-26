// Getting files in and out: the File System Access API where the browser has
// it, a file input and downloads elsewhere. Pictures in formats the engine
// doesn't read itself (HEIC, WebP, TIFF, AVIF, BMP) are decoded by the
// browser and handed over as pixels. Package folders (.easel, .pxd) are
// zipped on the way in, since the engine takes one run of bytes.

import { decodeHEIC, isHEIF } from "./heic.js";

const DOCUMENT_TYPES = {
  "image/vnd.adobe.photoshop": [".psd", ".psb"],
  "image/x-adobe-dng": [".dng"],
  "application/pdf": [".pdf", ".ai"],
  "application/zip": [".zip"],
  "application/octet-stream": [".pxd", ".easel"],
  "image/png": [".png"],
  "image/jpeg": [".jpg", ".jpeg"],
  "image/gif": [".gif"],
  "image/heic": [".heic", ".heif"],
  "image/webp": [".webp"],
  "image/tiff": [".tif", ".tiff"],
  "image/avif": [".avif"],
  "image/bmp": [".bmp"],
};

/** The longest side the engine keeps a picture at, as `Bitmap.maximumDimension`. */
export const MAX_SIDE = 30000;
export const MAX_PIXELS = 67108864;

function oversized({ width, height }) {
  return Math.max(width, height) > MAX_SIDE || width * height > MAX_PIXELS;
}

const ENGINE_READS = new Set(["dng", "pdf", "ai", "psd", "psb", "pxd", "easel", "zip", "png", "jpg", "jpeg", "gif"]);

const extension = (name) => (name.includes(".") ? name.slice(name.lastIndexOf(".") + 1).toLowerCase() : "");

/** A file input kept in the document: Safari only opens the first pick from one that is. */
let fallbackInput = null;

function pickWithInput({ directory = false } = {}) {
  return new Promise((resolve) => {
    fallbackInput?.remove();
    const input = document.createElement("input");
    input.type = "file";
    input.hidden = true;
    if (directory) input.webkitdirectory = true;
    else input.accept = [...Object.values(DOCUMENT_TYPES).flat(), "image/*"].join(",");
    input.addEventListener("change", () => resolve(directory ? [...input.files] : input.files[0] ?? null), { once: true });
    input.addEventListener("cancel", () => resolve(null), { once: true });
    document.body.append(input);
    fallbackInput = input;
    input.click();
  });
}

/** The file the person picks, with its handle where the browser gives one; or null. */
export async function chooseFile() {
  if ("showOpenFilePicker" in window) {
    try {
      const [handle] = await window.showOpenFilePicker({
        types: [{ description: "Images", accept: DOCUMENT_TYPES }],
        excludeAcceptAllOption: false,
        id: "easel-open",
      });
      return { file: await handle.getFile(), handle };
    } catch (error) {
      if (error.name === "AbortError") return null;
    }
  }
  const file = await pickWithInput();
  return file ? { file } : null;
}

/** The file behind a kept handle, asking for permission again if needed; null if refused. */
export async function readHandle(handle) {
  if (handle.queryPermission && (await handle.queryPermission({ mode: "read" })) !== "granted") {
    if ((await handle.requestPermission({ mode: "read" })) !== "granted") return null;
  }
  return handle.getFile();
}

/** A package folder the person picks, zipped, with its name; or null. */
export async function choosePackage() {
  if ("showDirectoryPicker" in window) {
    try {
      const directory = await window.showDirectoryPicker({ id: "easel-package" });
      const entries = [];
      await readDirectory(directory, "", entries);
      return { name: directory.name, bytes: zip(entries), directory, manifest: packageManifest(entries) };
    } catch (error) {
      if (error.name === "AbortError") return null;
    }
  }
  const files = await pickWithInput({ directory: true });
  if (!files?.length) return null;
  const root = files[0].webkitRelativePath.split("/")[0];
  const entries = await Promise.all(files.map(async (file) => ({
    path: file.webkitRelativePath.slice(root.length + 1),
    bytes: new Uint8Array(await file.arrayBuffer()),
  })));
  return { name: root, bytes: zip(entries) };
}

async function readDirectory(directory, prefix, entries) {
  for await (const [name, handle] of directory.entries()) {
    if (handle.kind === "directory") await readDirectory(handle, `${prefix}${name}/`, entries);
    else entries.push({ path: `${prefix}${name}`, bytes: new Uint8Array(await (await handle.getFile()).arrayBuffer()) });
  }
}

/** Dropped items: a file, or a package folder zipped. */
export async function droppedDocument(dataTransfer) {
  // Everything is taken from the drop before the first wait, after which the browser empties it.
  const item = [...(dataTransfer.items ?? [])].find((i) => i.kind === "file");
  const entry = item?.webkitGetAsEntry?.();
  const file = dataTransfer.files?.[0];
  const handlePromise = item?.getAsFileSystemHandle?.().catch(() => null);
  if (entry?.isDirectory) {
    const entries = [];
    await readChildren(entry, "", entries);
    return { name: entry.name, bytes: zip(entries), isPackage: true, directory: await handlePromise, manifest: packageManifest(entries) };
  }
  const handle = await handlePromise;
  return file ? { file, handle: handle?.kind === "file" ? handle : undefined } : null;
}

async function readEntry(entry, prefix, entries) {
  if (entry.isFile) {
    const file = await new Promise((resolve, reject) => entry.file(resolve, reject));
    entries.push({ path: `${prefix}${entry.name}`, bytes: new Uint8Array(await file.arrayBuffer()) });
    return;
  }
  await readChildren(entry, `${prefix}${entry.name}/`, entries);
}

/** A folder's contents, with paths inside it. */
async function readChildren(directory, prefix, entries) {
  const reader = directory.createReader();
  for (;;) {
    const batch = await new Promise((resolve, reject) => reader.readEntries(resolve, reject));
    if (!batch.length) return;
    for (const child of batch) await readEntry(child, prefix, entries);
  }
}

/** Whether a file is a picture rather than a layered document. */
export function isPicture(file) {
  const kind = extension(file.name);
  return file.type.startsWith("image/") ? !["pdf", "ai", "psd", "psb", "pxd", "easel", "zip"].includes(kind) : ["png", "jpg", "jpeg", "gif"].includes(kind);
}

/**
 * The bytes to hand the engine for a file: as they are where it reads the
 * format itself, or the browser's decoding of a picture.
 */
export async function bytesForEngine(file) {
  const kind = extension(file.name);
  if (ENGINE_READS.has(kind) || (!file.type.startsWith("image/") && !["heic", "heif", "webp", "tif", "tiff", "avif", "bmp"].includes(kind))) {
    const bytes = new Uint8Array(await file.arrayBuffer());
    // A picture larger than the engine keeps is shrunk by the browser, rather than decoded whole in the engine's memory.
    const size = pictureSize(bytes);
    if (size && oversized(size)) return decodePicture(file, size);
    return bytes;
  }
  return decodePicture(file);
}

/** Whether a JPEG's Exif block, at `at`, says it's shown on its side. */
function isSideways(view, at, length) {
  const end = Math.min(at + length, view.byteLength), tiff = at + 6;
  if (tiff + 8 > end || view.getUint32(at) !== 0x45786966) return false;
  const little = view.getUint16(tiff) === 0x4949;
  const directory = tiff + view.getUint32(tiff + 4, little);
  if (directory + 2 > end) return false;
  const count = view.getUint16(directory, little);
  for (let i = 0, entry = directory + 2; i < count && entry + 12 <= end; i++, entry += 12) {
    if (view.getUint16(entry, little) === 0x0112) return view.getUint16(entry + 8, little) >= 5;
  }
  return false;
}

/** A PNG's or JPEG's size as it's shown, from its header, or null. */
export function pictureSize(bytes) {
  const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
  if (bytes.length >= 24 && view.getUint32(0) === 0x89504e47 && view.getUint32(12) === 0x49484452) {
    return { width: view.getUint32(16), height: view.getUint32(20) };
  }
  if (bytes.length < 4 || bytes[0] !== 0xff || bytes[1] !== 0xd8) return null;
  let at = 2, sideways = false;
  while (at + 9 < bytes.length) {
    if (bytes[at] !== 0xff) return null;
    const marker = bytes[at + 1];
    if (marker === 0xff) {
      at += 1;
      continue;
    }
    const length = view.getUint16(at + 2);
    // Start of frame, any kind but the DHT, JPG and DAC markers among them.
    if (marker >= 0xc0 && marker <= 0xcf && marker !== 0xc4 && marker !== 0xc8 && marker !== 0xcc) {
      const across = view.getUint16(at + 7), down = view.getUint16(at + 5);
      return sideways ? { width: down, height: across } : { width: across, height: down };
    }
    if (marker === 0xe1 && !sideways) sideways = isSideways(view, at + 4, length - 2);
    at += 2 + length;
  }
  return null;
}

/** The size a picture is decoded at: no side past what the engine keeps. */
function fitted({ width, height }) {
  let scale = Math.min(1, MAX_SIDE / Math.max(width, height), Math.sqrt(MAX_PIXELS / width / height));
  if (Math.ceil(width * scale) * Math.ceil(height * scale) > MAX_PIXELS) {
    scale = Math.min((Math.ceil(width * scale) - 1) / width, (Math.ceil(height * scale) - 1) / height);
  }
  return { width: Math.max(1, Math.round(width * scale)), height: Math.max(1, Math.round(height * scale)) };
}

/** The key the engine finds a picture by: its length and FNV-1a hash, as DecodedPictures works it out. */
export function pictureKey(bytes) {
  let hash = 0x811c9dc5;
  for (let i = 0; i < bytes.length; i++) hash = Math.imul(hash ^ bytes[i], 0x01000193) >>> 0;
  return `${bytes.length}-${hash.toString(16)}`;
}

/** Whether the engine needs the browser to decode a picture: HEIC, WebP, AVIF, TIFF or BMP. */
function needsBrowser(bytes) {
  const text = (from, to) => String.fromCharCode(...bytes.subarray(from, to));
  if (bytes.length < 12) return false;
  if (text(4, 8) === "ftyp") return true;
  if (text(0, 4) === "RIFF" && text(8, 12) === "WEBP") return true;
  if ((bytes[0] === 0x49 && bytes[1] === 0x49 && bytes[2] === 0x2a) || (bytes[0] === 0x4d && bytes[1] === 0x4d && bytes[3] === 0x2a)) return true;
  return text(0, 2) === "BM";
}

/**
 * The pictures inside a zipped document (a Pixelmator Pro file, or a package
 * zipped up) that only the browser can decode, decoded: { key, bytes } each.
 * Pictures it can't decode either are left out.
 */
export async function picturesInside(bytes) {
  const found = [];
  for await (const { data } of archiveFiles(bytes)) {
    if (!needsBrowser(data)) continue;
    const key = pictureKey(data);
    if (found.some((picture) => picture.key === key)) continue;
    try {
      found.push({ key, bytes: await decodePicture(new Blob([data])) });
    } catch {
      // The browser can't read it either: the engine leaves that layer out, as before.
    }
  }
  return found;
}

/** A picture decoded by the browser, behind the header the engine reads as raw pixels. */
export async function decodePicture(blob, size = null) {
  let picture;
  try {
    const options = { premultiplyAlpha: "none", colorSpaceConversion: "default" };
    let bitmap;
    if (size && oversized(size)) {
      const target = fitted(size);
      bitmap = await createImageBitmap(blob, { ...options, resizeWidth: target.width, resizeHeight: target.height, resizeQuality: "high" });
    } else {
      bitmap = await createImageBitmap(blob, options);
      if (oversized(bitmap)) {
        const target = fitted(bitmap);
        const whole = bitmap;
        bitmap = await createImageBitmap(whole, { ...options, resizeWidth: target.width, resizeHeight: target.height, resizeQuality: "high" });
        whole.close();
      }
    }
    const canvas = new OffscreenCanvas(bitmap.width, bitmap.height);
    const context = canvas.getContext("2d");
    context.drawImage(bitmap, 0, 0);
    picture = { width: bitmap.width, height: bitmap.height, data: context.getImageData(0, 0, bitmap.width, bitmap.height).data };
    bitmap.close();
  } catch (error) {
    // Browsers that don't read HEIC as a picture may still decode its HEVC as video.
    const bytes = new Uint8Array(await blob.arrayBuffer());
    if (!isHEIF(bytes)) throw error;
    picture = await decodeHEIC(bytes);
  }
  const bytes = new Uint8Array(17 + picture.data.length);
  bytes.set(new TextEncoder().encode("EaselRGBA"));
  const view = new DataView(bytes.buffer);
  view.setUint32(9, picture.width, true);
  view.setUint32(13, picture.height, true);
  bytes.set(picture.data, 17);
  return bytes;
}

/** Saves bytes under a name, with the system's save panel where there is one. */
export async function saveFile(bytes, name, type) {
  const blob = new Blob([bytes], { type });
  if ("showSaveFilePicker" in window) {
    let handle;
    try {
      handle = await window.showSaveFilePicker({
        suggestedName: name,
        id: "easel-export",
        types: [{ description: name, accept: { [type]: [`.${extension(name)}`] } }],
      });
    } catch (error) {
      if (error.name === "AbortError") return null;
      if (error.name !== "SecurityError") throw error;
    }
    if (handle) {
      const writable = await handle.createWritable();
      try {
        await writable.write(blob);
        await writable.close();
      } catch (error) {
        await writable.abort?.().catch(() => {});
        throw error;
      }
      return "saved";
    }
  }
  const link = document.createElement("a");
  link.href = URL.createObjectURL(blob);
  link.download = name;
  document.body.append(link);
  link.click();
  link.remove();
  setTimeout(() => URL.revokeObjectURL(link.href), 60_000);
  return "downloaded";
}

// ------------------------------------------------------------------ Zip

const CRC_TABLE = (() => {
  const table = new Uint32Array(256);
  for (let n = 0; n < 256; n++) {
    let c = n;
    for (let k = 0; k < 8; k++) c = c & 1 ? 0xedb88320 ^ (c >>> 1) : c >>> 1;
    table[n] = c >>> 0;
  }
  return table;
})();

function crc32(bytes) {
  let crc = 0xffffffff;
  for (let i = 0; i < bytes.length; i++) crc = CRC_TABLE[(crc ^ bytes[i]) & 0xff] ^ (crc >>> 8);
  return (crc ^ 0xffffffff) >>> 0;
}

/** A zip of the entries, stored without compression: it only travels to the engine. */
export function zip(entries) {
  const encoder = new TextEncoder();
  const parts = [];
  const central = [];
  let offset = 0;
  for (const { path, bytes } of entries) {
    if (path.split("/").some((part) => part === ".DS_Store" || part === "__MACOSX")) continue;
    const name = encoder.encode(path);
    const crc = crc32(bytes);
    const local = new DataView(new ArrayBuffer(30));
    local.setUint32(0, 0x04034b50, true);
    local.setUint16(4, 20, true);
    local.setUint16(6, 0x0800, true);
    local.setUint32(14, crc, true);
    local.setUint32(18, bytes.length, true);
    local.setUint32(22, bytes.length, true);
    local.setUint16(26, name.length, true);
    parts.push(new Uint8Array(local.buffer), name, bytes);
    const record = new DataView(new ArrayBuffer(46));
    record.setUint32(0, 0x02014b50, true);
    record.setUint16(4, 20, true);
    record.setUint16(6, 20, true);
    record.setUint16(8, 0x0800, true);
    record.setUint32(16, crc, true);
    record.setUint32(20, bytes.length, true);
    record.setUint32(24, bytes.length, true);
    record.setUint16(28, name.length, true);
    record.setUint32(42, offset, true);
    central.push(new Uint8Array(record.buffer), name);
    offset += 30 + name.length + bytes.length;
  }
  const centralSize = central.reduce((sum, part) => sum + part.length, 0);
  const end = new DataView(new ArrayBuffer(22));
  end.setUint32(0, 0x06054b50, true);
  end.setUint16(8, central.length / 2, true);
  end.setUint16(10, central.length / 2, true);
  end.setUint32(12, centralSize, true);
  end.setUint32(16, offset, true);
  const all = [...parts, ...central, new Uint8Array(end.buffer)];
  const out = new Uint8Array(all.reduce((sum, part) => sum + part.length, 0));
  let position = 0;
  for (const part of all) {
    out.set(part, position);
    position += part.length;
  }
  return out;
}

async function* archiveFiles(bytes) {
  if (bytes.length < 22 || bytes[0] !== 0x50 || bytes[1] !== 0x4b) return [];
  const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
  let end = -1;
  for (let i = bytes.length - 22; i >= Math.max(0, bytes.length - 65557); i--) {
    if (view.getUint32(i, true) === 0x06054b50) {
      end = i;
      break;
    }
  }
  if (end < 0) return [];
  let entry = view.getUint32(end + 16, true);
  const count = view.getUint16(end + 10, true);

  for (let n = 0; n < count && entry + 46 <= bytes.length && view.getUint32(entry, true) === 0x02014b50; n++) {
    const path = new TextDecoder().decode(bytes.subarray(entry + 46, entry + 46 + view.getUint16(entry + 28, true)));
    const method = view.getUint16(entry + 10, true);
    const size = view.getUint32(entry + 20, true);
    const nameLength = view.getUint16(entry + 28, true), extraLength = view.getUint16(entry + 30, true), commentLength = view.getUint16(entry + 32, true);
    const local = view.getUint32(entry + 42, true);
    entry += 46 + nameLength + extraLength + commentLength;
    if (local + 30 > bytes.length || view.getUint32(local, true) !== 0x04034b50) continue;
    const start = local + 30 + view.getUint16(local + 26, true) + view.getUint16(local + 28, true);
    const stored = bytes.subarray(start, start + size);
    let data;
    if (method === 0) data = stored;
    else if (method === 8) data = new Uint8Array(await new Response(new Blob([stored]).stream().pipeThrough(new DecompressionStream("deflate-raw"))).arrayBuffer());
    else continue;
    yield { path, data };
  }
}

export async function savePackage(parent, name, bytes) {
  const folderName = name + ".easel";
  for await (const entry of parent.keys()) {
    if (entry.toLowerCase() === folderName.toLowerCase()) throw new DOMException(folderName, "InvalidModificationError");
  }
  const folder = await parent.getDirectoryHandle(folderName, { create: true });
  await writePackage(folder, bytes);
}

function packageManifest(entries) {
  const manifest = entries.find((entry) => entry.path === "Manifest.json");
  return manifest && new TextDecoder().decode(manifest.bytes);
}

export async function writePackage(folder, bytes, previous = null) {
  async function checkManifest() {
    if (previous === null) return;
    const handle = await folder.getFileHandle("Manifest.json");
    if (await (await handle.getFile()).text() !== previous) throw new DOMException("Manifest.json", "InvalidStateError");
  }
  await checkManifest();
  let manifest;
  async function write(directory, filename, data) {
    const file = await directory.getFileHandle(filename, { create: true });
    const stream = await file.createWritable();
    await stream.write(data);
    await stream.close();
  }
  for await (const { path, data } of archiveFiles(bytes)) {
    if (path === "Manifest.json") {
      manifest = data;
      continue;
    }
    const parts = path.split("/");
    const file = parts.pop();
    let directory = folder;
    for (const part of parts) directory = await directory.getDirectoryHandle(part, { create: true });
    await write(directory, file, data);
  }
  if (!manifest) throw new Error("Manifest.json");
  await checkManifest();
  await write(folder, "Manifest.json", manifest);
  if (!previous) return;
  // Only retire files written by this editor and referenced by the old manifest.
  try {
    const layers = await folder.getDirectoryHandle("Layers");
    const old = JSON.parse(previous);
    const names = new Set();
    for (const record of [old, ...old.layers, ...(old.groupMasks ?? []), ...(old.patterns ?? [])]) {
      for (const key of ["file", "maskFile", "smartFile", "filterMaskFile", "photoshopFile"]) {
        const name = record[key];
        if (typeof name === "string" && /^web-[A-F0-9-]{36}-[a-zA-Z0-9-]+\.(png|plist)$/.test(name)) names.add(name);
      }
    }
    for (const name of names) await layers.removeEntry(name).catch(() => {});
  } catch {
    // Cleanup must not invalidate an already committed save.
  }
  return new TextDecoder().decode(manifest);
}
