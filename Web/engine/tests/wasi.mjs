import { createServer } from "node:http";
import { createReadStream } from "node:fs";
import { once } from "node:events";
import { chromium } from "playwright";

const browser = await chromium.launch();
const server = createServer(({ url }, response) => {
  if (url === "/") return response.end("<!doctype html>");
  if (url === "/tests.wasm") {
    response.setHeader("Content-Type", "application/wasm");
    return createReadStream(process.argv[2]).pipe(response);
  }
  if (!["/engine.js", "/wasi.js", "/text.js"].includes(url)) return response.writeHead(404).end();
  response.setHeader("Content-Type", "text/javascript");
  createReadStream(new URL(".." + url, import.meta.url)).pipe(response);
});
try {
  server.listen(0, "127.0.0.1");
  await once(server, "listening");
  const page = await browser.newPage();
  page.on("console", (message) => console.log(message.text().slice(0, 1024)));
  await page.goto(`http://127.0.0.1:${server.address().port}/`);
  await page.evaluate(async () => {
    const { Engine } = await import("/engine.js");
    const { WASIExit } = await import("/wasi.js");
    const engine = await Engine.load(fetch("/tests.wasm"));
    try {
      engine.exports._start();
    } catch (error) {
      if (!(error instanceof WASIExit) || error.code !== 0) throw error;
    } finally {
      engine.host.flush();
    }
  });
} finally {
  server.close();
  await browser.close();
}
