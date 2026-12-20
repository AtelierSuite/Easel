import { readFile } from "node:fs/promises";
import { Engine } from "../engine.js";
import { WASIExit } from "../wasi.js";

const engine = await Engine.load(await readFile(process.argv[2]));
try {
  engine.exports._start();
} catch (error) {
  engine.host.flush();
  if (!(error instanceof WASIExit) || error.code !== 0) throw error;
}
