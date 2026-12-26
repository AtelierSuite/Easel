import { sensor } from "./dng.mjs";
import { mappedPDF, typePDF } from "./pdf.mjs";
import assert from "node:assert/strict";
import { execFileSync, spawn } from "node:child_process";
import { once } from "node:events";
import { chromium, firefox, webkit } from "playwright";

const port = 18000 + process.pid % 10000;
const server = spawn(process.execPath, ["design/serve.mjs", port], { cwd: new URL("../../", import.meta.url) });
try {
  await once(server.stdout, "data");
  for (const type of [chromium, webkit, firefox]) {
    console.log(type.name());
    const browser = await type.launch({ timeout: 120000 });
    try {
      const context = await browser.newContext({ viewport: { width: 390, height: 800 }, reducedMotion: "reduce" });
      const page = await context.newPage();
      const errors = [];
      page.on("pageerror", (error) => { console.error(error); errors.push(error.message); });
      page.setDefaultTimeout(90000);
      await page.goto(`http://127.0.0.1:${port}/?offline&lang=en`);
      await page.waitForFunction(() => window.easel);
      await page.evaluate(async () => {
        const storage = await import("/app/storage.js");
        await storage.saveRecord({ id: "test", name: "A.png", openedAt: Date.now() });
        if (!await storage.writeCopy("test", Uint8Array.of(4))) throw Error("writeCopy");
        if ((await storage.readCopy("test"))[0] !== 4) throw Error("readCopy");
        await easel.refreshRecents();
      });
      await page.locator("[data-remove]").press("Enter");
      await page.locator("[data-remove]").waitFor({ state: "detached" });
      assert.equal(await page.locator(".ds-sheet").count(), 0);
      await page.evaluate(() => easel.showUpdate(() => new Promise(() => {})));
      await page.keyboard.press("Tab");
      assert.equal(await page.locator('[aria-modal="true"] :focus').count(), 1);
      await page.keyboard.press("Escape");
      await page.locator(".ds-sheet").waitFor({ state: "detached" });
      await page.evaluate(async () => {
        const { response: { doc } } = await easel.engine.call("new", { width: 128, height: 80, fill: [0, 0, 0, 0] });
        const paths = [[[5, 3], [62, 3], [62, 65], [5, 65]], [[66, 42], [126, 42]]].map((points, i) => ({
          nodes: points.map(([x, y]) => ({ x, y, smooth: false })), closed: !i, fill: [1, 0, 0, 1], stroke: null, strokeWidth: 1,
        }));
        const { response: { added: layer } } = await easel.engine.call("vector", { doc, action: "add", paths });
        const style = (path, options) => easel.engine.call("vector", { doc, action: "style", layer, path, ...options });
        await style(1, { text: { string: "Test", fontSize: 16, color: [0, 0, 1, 1] } });
        const canvas = document.createElement("canvas");
        canvas.width = 128;
        canvas.height = 80;
        const context = canvas.getContext("2d", { willReadFrequently: true });
        const translucent = [0, 1, 0, 0, 0.5, 1, 0, 0, 1, 0.5];
        for (const options of [{ pattern: "checker" }, { gradient: "angular" }, { gradient: "diamond" },
          { gradient: "angular", angle: 31, stops: translucent }, { gradient: "diamond", angle: 31, stops: translucent }]) {
          await style(0, options);
          const { payload } = await easel.engine.call("export", { doc, format: "svg", snapshot: true });
          const xml = new TextDecoder().decode(payload);
          if (!xml.includes("<textPath ") || !xml.includes("<pattern ")) throw Error("SVG shapes flattened");
          if (/<pattern [^>]*>[^]*?<image [^]*?<\/pattern>/.test(xml)) throw Error("Raster SVG fill");
          const image = new Image();
          image.src = "data:image/svg+xml;charset=utf-8," + encodeURIComponent(xml);
          await image.decode();
          context.clearRect(0, 0, 128, 80);
          context.drawImage(image, 0, 0);
          const rendered = context.getImageData(0, 0, 128, 80).data;
          const { payload: expected } = await easel.engine.call("render", { doc });
          for (const x of [8, 18, 30, 41, 52]) {
            for (const y of [7, 16, 28, 40, 54]) {
              const index = (y * 128 + x) * 4 + 3;
              if (Math.abs(rendered[index] - expected[index]) > 4) {
                throw Error("SVG " + JSON.stringify(options) + " at " + [x, y, rendered[index], expected[index]]);
              }
            }
          }
          if (options.stops) {
            for (let y = 6; y < 62; y++) for (let x = 8; x < 59; x++) {
              const index = (y * 128 + x) * 4 + 3;
              if (Math.abs(rendered[index] - 128) > 3) throw Error("SVG seam " + [options.gradient, x, y, rendered[index]]);
            }
          }
          if (!context.getImageData(66, 20, 60, 30).data.some((v, i) => i % 4 === 3 && v > 128)) throw Error("Missing path text");
        }
        await easel.engine.call("close", { doc });
      });
      const textBounds = await page.evaluate(async bytes => {
        const { response: { doc } } = await easel.engine.call("open", { name: "words.ai" }, Uint8Array.from(bytes));
        const { payload } = await easel.engine.call("render", { doc });
        await easel.engine.call("close", { doc });
        const xs = [], ys = [];
        for (let i = 0; i < payload.length; i += 4) {
          if (payload[i] > 128 && payload[i + 3] > 128) {
            xs.push(i / 4 % 300);
            ys.push(Math.floor(i / 1200));
          }
        }
        return [Math.min(...xs), Math.min(...ys), Math.max(...xs), Math.max(...ys)];
      }, [...typePDF("1 0 0 rg BT /T 18 Tf 20 110 Td (Easel) Tj ET")]);
      const [left, top, right, bottom] = textBounds;
      assert.ok(left >= 17 && left <= 26 && top >= 29 && top <= 42 && right >= 48 && bottom >= 46 && bottom <= 55, textBounds.join(","));
      const japanese = await page.evaluate(async bytes => {
        const { response: { doc, rows } } = await easel.engine.call("open", { name: "japanese.pdf" }, Uint8Array.from(bytes));
        const before = await easel.engine.call("render", { doc });
        await easel.engine.call("update", { doc, id: rows[0].id, text: { string: "東京" } });
        const after = await easel.engine.call("render", { doc });
        await easel.engine.call("close", { doc });
        const ink = pixels => pixels.reduce((total, value, i) => total + (i % 4 === 3 ? value : 0), 0);
        return [rows[0].text.string, ink(before.payload), ink(after.payload)];
      }, [...mappedPDF("<0c66069803710b470855> Tj", "", "Japan1")]);
      assert.equal(japanese[0], "東京と大阪");
      assert.ok(japanese[1] > japanese[2] && japanese[2] > 0);
      const raw = await page.evaluate(async bytes => {
        await easel.load(() => easel.engine.call("new", { width: 24, height: 20 }), "Photo.easel.zip");
        await easel.panel.addPicture(new Blob([Uint8Array.from(bytes)], { type: "image/x-adobe-dng" }), "Photo.DNG");
        const layer = easel.info.rows.find(row => row.raw);
        if (!layer) return null;
        await easel.edit("layers", { action: "rawBrighter", layer: layer.id });
        const exposure = easel.info.rows.find(row => row.raw).rawExposure;
        await easel.perform("undo");
        await easel.perform("undo");
        return [exposure, easel.info.rows.length];
      }, [...sensor({ compression: 8, preview: true, tiled: true })]);
      assert.deepEqual(raw, [0.5, 1]);
      await page.evaluate(async () => {
        const bytes = new Uint8Array(52);
        bytes.set([56, 66, 80, 83, 0, 1, 0, 0, 0, 0, 0, 0, 0, 3, 0, 0, 0, 1, 0, 0, 0, 2, 0, 16, 0, 3]);
        bytes.set([64, 1, 64, 2, 64, 1, 64, 2, 64, 1, 64, 2], 40);
        await easel.load(() => easel.engine.call("open", { name: "deep.psd" }, bytes), "deep.psd");
        easel.panel.showRowMenu(easel.selected, { x: 100, y: 150 });
      });
      await page.getByRole("menuitem", { name: /RGB · 16 bit/ }).hover();
      await page.getByRole("menuitem", { name: "R 0", exact: true }).hover();
      await page.getByRole("menuitem", { name: "+0.5", exact: true }).click();
      await page.waitForFunction(() => easel.info.rows[0].gains[0] === 0.5);
      await page.evaluate(() => easel.perform("undo"));
      await page.waitForFunction(() => easel.info.rows[0].gains[0] === 0);
      await page.evaluate(() => easel.load(() => easel.engine.call("new", { width: 160, height: 96 }), "Demo.easel.zip"));
      assert.equal(await page.evaluate(() => easel.name), "Demo");
      await page.evaluate(() => easel.newImage("canvas"));
      await page.locator("#new-width").fill("30000");
      await page.locator("#new-height").fill("2237");
      assert.equal(await page.locator("#new-height").evaluate(input => input.checkValidity()), false);
      await page.locator("#new-height").fill("3");
      await page.locator(".ds-sheet [type=submit]").click();
      await page.waitForFunction(() => easel.info.width === 30000 && easel.info.height === 3);
      await page.locator("#extend").waitFor({ state: "detached" });
      await page.evaluate(() => easel.perform("undo"));
      await page.waitForFunction(() => easel.info.width === 160 && easel.info.height === 96);
      await page.evaluate(() => easel.newImage("canvas"));
      await page.locator("#extend").check();
      await page.locator("#new-width").fill("200");
      await page.locator(".ds-sheet [type=submit]").click();
      await page.waitForFunction(() => easel.info.width === 200 && easel.info.rows.length === 2);
      await page.evaluate(() => {
        window.showSaveFilePicker = async () => ({
          createWritable: async () => ({
            write: async blob => { window.batchBytes = new Uint8Array(await blob.arrayBuffer()); },
            close: async () => {},
          }),
        });
      });
      await page.evaluate(() => easel.export("png"));
      assert.equal(await page.evaluate(() => easel.edited), true);
      await page.evaluate(() => {
        delete window.batchBytes;
        easel.exportPresets();
      });
      await page.locator("[data-new-preset]").click();
      await page.locator("#preset-name").fill("A/<icon>");
      await page.locator("#preset-format").selectOption("PNG");
      await page.locator("#preset-width").fill("50");
      await page.locator("form[aria-labelledby=preset-title] [type=submit]").click();
      await page.locator("form[aria-labelledby=batch-title] [data-cancel]").click();
      await page.waitForSelector("#batch-title", { state: "detached" });
      await page.evaluate(() => easel.exportPresets());
      await page.locator("[data-presets] [name^=custom-]").check();
      await page.locator(".ds-sheet [name=FullPNG]").check();
      await page.locator(".ds-sheet [type=submit]").click();
      await page.waitForFunction(() => window.batchBytes && !easel.saving);
      assert.deepEqual(await page.evaluate(() => {
        const text = new TextDecoder().decode(window.batchBytes);
        return ["Web.jpg", "Thumbnail.jpg", "FullPNG.png"].map(name => text.includes(name));
      }), [true, true, true]);
      const small = execFileSync("python3", ["-c",
        "import io,sys,zipfile;sys.stdout.buffer.write(zipfile.ZipFile(io.BytesIO(sys.stdin.buffer.read())).read('4 - A--icon-.png'))"],
        { input: Buffer.from(await page.evaluate(() => [...window.batchBytes])) });
      assert.deepEqual([small.readUInt32BE(16), small.readUInt32BE(20)], [50, 24]);
      await page.waitForSelector("#batch-title", { state: "detached" });
      await page.evaluate(() => easel.exportPresets());
      assert.equal(await page.locator("[data-presets] [name^=custom-]").isChecked(), true);
      await page.locator("[data-presets] button").click();
      assert.equal(await page.evaluate(() => localStorage.getItem("easel.customExports")), "[]");
      await page.locator("form[aria-labelledby=batch-title] [data-cancel]").click();
      await page.waitForSelector("#batch-title", { state: "detached" });
      assert.equal(await page.evaluate(() => easel.edited), true);
      await page.evaluate(() => easel.perform("undo"));
      await page.waitForFunction(() => easel.info.width === 160 && easel.info.rows.length === 1);
      const image = await page.evaluate(async () => {
        const { payload } = await easel.engine.call("export", { doc: easel.doc, format: "png", snapshot: true });
        await easel.edit("layers", { action: "recordAction" });
        await easel.edit("stroke", { kind: "paint", points: [20, 10, 1, 20, 60, 1], symmetry: "vertical",
          size: 12, color: [1, 0, 0, 1] });
        await easel.edit("update", { id: easel.selected, opacity: 0.5 });
        await easel.edit("layers", { action: "stopAction" });
        delete window.batchBytes;
        return [...new Uint8Array(payload)];
      });
      assert.equal(await page.evaluate(() => easel.info.actionSteps), 2);
      const chooser = page.waitForEvent("filechooser", { timeout: 10000 });
      await page.evaluate(() => easel.actionFiles());
      await (await chooser).setFiles(["One.png", "Two.png"].map(name => ({ name, mimeType: "image/png", buffer: Buffer.from(image) })));
      await page.waitForFunction(() => window.batchBytes && !easel.saving);
      assert.deepEqual(await page.evaluate(() => {
        const text = new TextDecoder().decode(window.batchBytes);
        delete window.showSaveFilePicker;
        return ["1-One.png", "2-Two.png"].map(name => text.includes(name));
      }), [true, true]);
      const batch = Buffer.from(await page.evaluate(() => [...window.batchBytes]));
      for (const name of ["1-One.png", "2-Two.png"]) {
        const png = execFileSync("python3", ["-c",
          "import io,sys,zipfile;sys.stdout.buffer.write(zipfile.ZipFile(io.BytesIO(sys.stdin.buffer.read())).read(sys.argv[1]))",
          name], { input: batch });
        const pixels = await page.evaluate(async bytes => {
          const bitmap = await createImageBitmap(new Blob([new Uint8Array(bytes)], { type: "image/png" }));
          const canvas = document.createElement("canvas");
          canvas.width = bitmap.width;
          canvas.height = bitmap.height;
          const ctx = canvas.getContext("2d");
          ctx.drawImage(bitmap, 0, 0);
          bitmap.close();
          return [20, 80, 140].map(x => [...ctx.getImageData(x, 30, 1, 1).data]);
        }, [...png]);
        assert.deepEqual(pixels.map(p => p.slice(0, 3)), [[255, 0, 0], [255, 255, 255], [255, 0, 0]]);
        assert.ok(pixels.every(p => Math.abs(p[3] - 128) <= 1));
      }
      await page.evaluate(async () => {
        await easel.perform("undo");
        await easel.perform("undo");
        await easel.perform("undo");
      });
      await page.waitForFunction(() => easel.info.rows[0].opacity === 1 && !easel.info.actionSteps);
      await page.evaluate(async () => {
        await easel.selectArea({ shape: "rectangle", rect: [2, 3, 10, 8] });
        await easel.channelPanel();
      });
      await page.locator("[data-spot]").check();
      await page.locator(".ds-sheet [data-save]").click();
      const title = page.locator("form.ds-sheet input");
      await title.fill("Mask");
      await title.press("Enter");
      await page.waitForFunction(() => easel.info.channels[0]?.name === "Mask");
      assert.equal(await page.evaluate(() => easel.info.channels[0].spot), true);
      await page.evaluate(() => easel.channelPanel());
      await page.locator(".app__channels [data-rename]").click();
      await title.fill("Roof");
      await title.press("Enter");
      await page.waitForFunction(() => easel.info.channels[0]?.name === "Roof");
      await page.evaluate(async () => {
        await easel.selectArea({ shape: "none" });
        await easel.channelPanel();
      });
      await page.waitForFunction(() => [...document.querySelectorAll(".app__channels img")].filter(i => i.naturalWidth).length === 5);
      await page.locator(".app__channels [data-load]").last().click();
      await page.waitForFunction(() => !!easel.info.selection);
      await page.evaluate(() => easel.refinePanel());
      const preview = page.locator(".app__refine img");
      await page.waitForFunction(() => document.querySelector(".app__refine img")?.naturalWidth === 160);
      const brush = page.locator(".app__edgeSurface canvas");
      await brush.scrollIntoViewIfNeeded();
      const area = await brush.boundingBox();
      const undoBrush = page.locator(".app__refine [data-unbrush]");
      assert.ok(await undoBrush.isDisabled());
      await page.mouse.move(area.x + area.width / 2, area.y + area.height / 2);
      await page.mouse.down();
      await page.mouse.move(area.x + area.width * 0.6, area.y + area.height / 2, { steps: 4 });
      await page.mouse.up();
      assert.ok(await undoBrush.isEnabled());
      await undoBrush.click();
      assert.ok(await undoBrush.isDisabled());
      const overlay = await preview.getAttribute("src");
      await page.locator(".app__refine select").selectOption("Matte");
      await page.waitForFunction(src => document.querySelector(".app__refine img").src !== src, overlay);
      await page.locator(".app__refine [data-mask]").click();
      await page.waitForFunction(() => easel.selectedRow().masked);
      await page.evaluate(() => easel.perform("undo"));
      await page.waitForFunction(() => !easel.selectedRow().masked);
      await page.evaluate(() => easel.refinePanel());
      await page.locator(".app__refine [data-clean]").click();
      await page.waitForFunction(() => easel.info.layerCount === 2 && easel.selectedRow()?.masked);
      await page.evaluate(() => easel.perform("undo"));
      await page.waitForFunction(() => easel.info.layerCount === 1 && !easel.selectedRow()?.masked);
      await page.evaluate(async () => {
        await easel.selectArea({ shape: "none" });
        await easel.perform("undo");
        await easel.perform("undo");
      });
      await page.waitForFunction(() => !easel.info.channels.length);
      if (type === chromium) await page.evaluate(async () => {
        const { savePackage, choosePackage, writePackage } = await import("/app/files.js");
        const root = await navigator.storage.getDirectory();
        const doc = easel.doc;
        const bytes = (await easel.engine.call("export", { doc, format: "easel", snapshot: true })).payload;
        await savePackage(root, "Trial", bytes);
        const folder = await root.getDirectoryHandle("Trial.easel");
        const picker = window.showDirectoryPicker;
        window.showDirectoryPicker = async () => folder;
        const opened = await choosePackage();
        window.showDirectoryPicker = picker;
        if (!opened.manifest) throw Error("Package manifest missing");
        const updated = (await easel.engine.call("export", { doc, format: "package", snapshot: true })).payload;
        const saved = await writePackage(folder, updated, opened.manifest);
        const file = await folder.getFileHandle("Manifest.json");
        if (saved === opened.manifest || saved !== await (await file.getFile()).text()) throw Error("Package save failed");
        try {
          await writePackage(folder, bytes, opened.manifest);
          throw Error("Overwrote a changed package");
        } catch (error) {
          if (error.name !== "InvalidStateError") throw error;
        }
        if (saved !== await (await file.getFile()).text()) throw Error("Conflict changed the manifest");
      });
      await page.locator(".app__layers-toggle").click();
      await page.getByRole("tree").waitFor();
      await page.evaluate(() => easel.panel.layers({ action: "group" }));
      const group = page.locator('[role="treeitem"][aria-expanded]');
      await group.press("Home");
      await page.keyboard.press("ArrowLeft");
      await page.locator('[role="treeitem"][aria-expanded="false"]').waitFor();
      await page.keyboard.press("ArrowRight");
      await page.locator('[role="treeitem"][aria-level="2"]').waitFor();
      await page.keyboard.press("End");
      assert.equal(await page.locator('[role="treeitem"]:focus').getAttribute("aria-level"), "2");
      await page.evaluate(async () => {
        if (!await easel.edit("text", { string: "Easel", x: 80, y: 48, color: [0, 0, 0, 1] })) throw Error("text");
        const { payload } = await easel.engine.call("render", { doc: easel.doc });
        if (!payload.some((v, i) => i % 4 === 0 && v < 128)) throw Error("No glyphs");
        const { savePackage, zip } = await import("/app/files.js");
        const bytes = (await easel.engine.call("export", { doc: easel.doc, format: "easel" })).payload;
        const entries = [];
        const folder = (prefix) => ({
          async *keys() {},
          getDirectoryHandle: (name) => folder(prefix + name + "/"),
          getFileHandle: (name) => ({ createWritable: () => ({
            write: (data) => entries.push({ path: (prefix + name).slice("Test.easel/".length), bytes: data }),
            close() {},
          }) }),
        });
        await savePackage(folder(""), "Test", bytes);
        const opened = await easel.openInEngine({ name: "Test.easel", package: true }, zip(entries));
        if (!opened.response.rows.some((r) => r.text?.string === "Easel")) throw Error("Package text lost");
        const gesture = (type, scale) => easel.viewport.dispatchEvent(Object.assign(new Event(type), { scale, rotation: 0, clientX: 120, clientY: 120 }));
        const zoom = easel.zoom;
        gesture("gesturestart", 1);
        gesture("gesturechange", 2);
        gesture("gestureend", 2);
        if (easel.zoom <= zoom) throw Error("Pinch");
      });
      await page.evaluate(() => easel.panel.characterPanel());
      const characters = page.locator(".app__characters");
      await characters.locator("textarea").evaluate(box => {
        box.setSelectionRange(1, 3);
        box.dispatchEvent(new Event("select"));
      });
      await characters.locator('[name="fontName"]').fill("Georgia");
      await characters.locator('[data-script="super"]').click();
      await characters.locator('[name="kerning"]').fill("42");
      assert.equal(await characters.locator("mark").textContent(), "as");
      await page.locator(".ds-sheet [type=submit]").click();
      await page.waitForFunction(() => easel.selectedRow()?.text?.runs?.length === 1);
      assert.deepEqual(await page.evaluate(() => easel.selectedRow().text.runs[0]),
        { start: 1, length: 2, fontName: "Georgia", size: 0.65, baseline: 0.36, kerning: 0.042 });
      await page.evaluate(() => easel.perform("undo"));
      await page.waitForFunction(() => !easel.selectedRow().text.styled);
      await page.evaluate(async () => {
        const id = easel.selected;
        await easel.update({ name: "Ink", locked: true });
        const row = easel.selectedRow();
        if (!row.locked || row.name !== "Ink") throw Error("Layer settings");
        await easel.update({ locked: false }, id);
        easel.exportJPEG();
        const slider = document.querySelector("#jpeg-quality");
        if (slider.type !== "range") throw Error("JPEG quality");
      });
      await page.keyboard.press("Escape");
      await page.locator(".ds-sheet").waitFor({ state: "detached" });
      await page.evaluate(async () => {
        const { layerItems } = await import("/app/panels.js");
        await layerItems(easel)[2].action();
      });
      await page.locator(".app__styles select").selectOption("dropShadow");
      const size = page.locator("#inspector-style-0-field-size");
      await size.fill("17");
      await page.waitForFunction(async () => {
        const { response } = await easel.engine.call("styles", { doc: easel.doc, layer: easel.selected });
        return response.effects[0]?.fields.some((field) => field.key === "size" && field.value === 17);
      });
      await page.keyboard.press("Escape");
      await page.locator(".ds-sheet").waitFor({ state: "detached" });
      await page.evaluate(() => easel.panel.layers({ action: "addAdjustment", kind: "levels" }));
      const gamma = page.locator("#inspector-adjustment-field-gamma");
      await gamma.evaluate((control) => {
        control.value = "1.5";
        control.dispatchEvent(new Event("change", { bubbles: true }));
      });
      await page.waitForFunction(() => easel.selectedRow().adjustment?.fields.some((field) => field.key === "gamma" && field.value === 1.5));
      await page.evaluate(() => easel.update({ locked: true }));
      assert.ok(await gamma.isDisabled());
      const otherPage = await page.context().newPage();
      otherPage.on("pageerror", (error) => { console.error(error); errors.push(error.message); });
      otherPage.setDefaultTimeout(90000);
      try {
        await otherPage.goto(`http://127.0.0.1:${port}/?offline&lang=en`);
        await otherPage.waitForFunction(() => window.easel);
        const otherTabID = await otherPage.evaluate(async () => {
          const storage = await import("/app/storage.js");
          await easel.load(() => easel.engine.call("new", { width: 32, height: 32 }), "OtherTab.easel");
          await easel.edit("update", { id: easel.selected, name: "Other Tab" });
          const id = easel.recoveryID;
          const deadline = Date.now() + 10_000;
          while (Date.now() < deadline) {
            const entry = (await storage.recentDocuments()).find((r) => r.id === id);
            if (entry && (await storage.readCopy(id))?.length > 0) return id;
            await new Promise((resolve) => setTimeout(resolve, 100));
          }
          throw Error("Missing other-tab recovery record");
        });
        const recoveryState = await page.evaluate(async (otherTabID) => {
          const storage = await import("/app/storage.js");
          const waitForCopy = async (id) => {
            const deadline = Date.now() + 10_000;
            while (Date.now() < deadline) {
              const entry = (await storage.recentDocuments()).find((r) => r.id === id);
              const data = entry ? await storage.readCopy(id) : null;
              if (data?.length > 0) return { entry, bytes: data };
              await new Promise((resolve) => setTimeout(resolve, 100));
            }
            throw Error(`Missing recovery record ${id}`);
          };
          const { entry: record, bytes } = await waitForCopy(easel.recoveryID);
          const closed = record.id;
          const confirm = easel.confirm;
          easel.confirm = async () => true;
          try {
            await easel.close();
            if (easel.recents.some((r) => r.id === closed) || document.querySelector(`tr[data-id="${closed}"]`)) {
              throw Error("Closed recovery still visible");
            }
            const restoredID = "restored-recovery";
            const restored = { id: restoredID, name: record.name, openedAt: Date.now(), kept: true, recovery: true };
            await storage.writeCopy(restoredID, bytes);
            await storage.saveRecord(restored);
            await easel.openRecord(restored);
            await easel.close();
            if (!(await storage.recentDocuments()).some((r) => r.id === restoredID)) {
              throw Error("Unmodified recovery dropped on close");
            }
            await easel.openRecord(restored);
            await easel.edit("update", { id: easel.selected, name: "Edited" });
            const hasPicker = Object.prototype.hasOwnProperty.call(window, "showSaveFilePicker");
            const picker = window.showSaveFilePicker;
            const alerts = [];
            const realAlert = easel.alert;
            easel.alert = (message) => alerts.push(message);
            try {
              window.showSaveFilePicker = async () => ({
                createWritable: async () => ({
                  write: async () => { throw new DOMException("Disk full", "QuotaExceededError"); },
                  close: async () => {},
                  abort: async () => {},
                }),
              });
              await easel.export("easel");
              await easel.recovering;
              if (!alerts.length) throw Error("Write failure not reported");
              if (!easel.edited) throw Error("Failed write cleared edited");
              if (!(await storage.recentDocuments()).some((r) => r.id === restoredID)) {
                throw Error("Failed write dropped recovery copy");
              }

              delete window.showSaveFilePicker;
              const now = Date.now();
              const crashID = "crash-recovery";
              await storage.writeCopy(crashID, bytes);
              await storage.saveRecord({ id: crashID, name: "Crashed (Autosave).easel.zip", openedAt: now - 300_000, kept: true, recovery: true });
              const existingIDs = [];
              for (let i = 0; i < 14; i++) {
                const existingID = `existing-unmarked-${i}`;
                existingIDs.push(existingID);
                await storage.writeCopy(existingID, bytes);
                await storage.saveRecord({ id: existingID, name: `Existing ${i}`, openedAt: now - 120_000 - i * 1000, kept: true, recovery: true });
              }
              for (let i = 0; i < 14; i++) {
                const oldID = `old-downloaded-${i}`;
                await storage.writeCopy(oldID, bytes);
                await storage.saveRecord({ id: oldID, name: `Old ${i}`, openedAt: now + 60_000 + i * 1000, kept: true, recovery: true, downloaded: true });
              }

              const { entry: autosaved } = await waitForCopy(easel.recoveryID);
              if (autosaved.downloaded) throw Error("Autosave recovery marked as downloaded");
              const afterAutosave = (await storage.recentDocuments()).filter((r) => r.recovery);
              if (!afterAutosave.some((r) => r.id === crashID) || !afterAutosave.some((r) => r.id === otherTabID) ||
                  existingIDs.some((id) => !afterAutosave.some((r) => r.id === id))) {
                throw Error("Autosave dropped unmarked recovery copies");
              }

              const downloadedID = easel.recoveryID;
              await easel.export("easel");
              await easel.recovering;
              if (easel.edited) throw Error("Download left unsaved-changes warning");
              const afterDownload = (await storage.recentDocuments()).filter((r) => r.recovery);
              const downloadedRecord = afterDownload.find((r) => r.id === downloadedID);
              if (!downloadedRecord?.downloaded) throw Error("Downloaded recovery copy not marked");
              if (!(await storage.readCopy(downloadedID))?.length) throw Error("Downloaded recovery copy missing bytes");
              if (!afterDownload.some((r) => r.id === restoredID)) throw Error("Download dropped reopened recovery copy");
              if (!afterDownload.some((r) => r.id === crashID) || !(await storage.readCopy(crashID))?.length) {
                throw Error("Download dropped crash recovery copy");
              }
              if (!afterDownload.some((r) => r.id === otherTabID) || !(await storage.readCopy(otherTabID))?.length) {
                throw Error("Download dropped another tab's recovery copy");
              }
              if (existingIDs.some((id) => !afterDownload.some((r) => r.id === id))) {
                throw Error("Download dropped existing unmarked recovery copies");
              }
              const markedCount = afterDownload.filter((r) => r.downloaded).length;
              if (markedCount !== 12) throw Error(`Downloaded recovery copies not bounded to 12: ${markedCount}`);

              await easel.edit("update", { id: easel.selected, name: "After Download" });
              const postDownloadEditID = easel.recoveryID;
              const { entry: postDownloadEdit } = await waitForCopy(postDownloadEditID);
              if (postDownloadEdit.downloaded) throw Error("Post-download edit marked as downloaded");

              return { restoredID, postDownloadEditID };
            } finally {
              easel.alert = realAlert;
              if (hasPicker) window.showSaveFilePicker = picker;
              else delete window.showSaveFilePicker;
            }
          } finally {
            easel.confirm = confirm;
          }
        }, otherTabID);

        await otherPage.evaluate(async () => {
          delete window.showSaveFilePicker;
          await easel.export("easel");
          await easel.recovering;
        });

        await page.evaluate(async ({ postDownloadEditID }) => {
          const storage = await import("/app/storage.js");
          const waitForCopy = async (id) => {
            const deadline = Date.now() + 10_000;
            while (Date.now() < deadline) {
              const entry = (await storage.recentDocuments()).find((r) => r.id === id);
              const data = entry ? await storage.readCopy(id) : null;
              if (data?.length > 0) return { entry, bytes: data };
              await new Promise((resolve) => setTimeout(resolve, 100));
            }
            throw Error(`Missing recovery record ${id}`);
          };
          const afterOtherDownload = (await storage.recentDocuments()).filter((r) => r.recovery);
          const keptPostEdit = afterOtherDownload.find((r) => r.id === postDownloadEditID);
          if (!keptPostEdit || keptPostEdit.downloaded || !(await storage.readCopy(postDownloadEditID))?.length) {
            throw Error("Other tab's download dropped post-download edits");
          }

          const hasPicker = Object.prototype.hasOwnProperty.call(window, "showSaveFilePicker");
          const picker = window.showSaveFilePicker;
          const confirm = easel.confirm;
          easel.confirm = async () => true;
          try {
            delete window.showSaveFilePicker;
            const secondDownloadedID = easel.recoveryID;
            await easel.export("easel");
            await easel.recovering;
            if (easel.edited) throw Error("Second download left unsaved-changes warning");
            let asked = false;
            easel.confirm = async () => { asked = true; return true; };
            await easel.close();
            if (asked) throw Error("Closing after download prompted for unsaved changes");
            easel.confirm = async () => true;

            const afterClose = (await storage.recentDocuments()).filter((r) => r.recovery);
            const secondDownloaded = afterClose.find((r) => r.id === secondDownloadedID);
            if (!secondDownloaded?.downloaded) throw Error("Second downloaded recovery copy not marked");
            if (afterClose.filter((r) => r.downloaded).length !== 12) {
              throw Error("Downloaded recovery copies grew past limit");
            }

            await easel.openRecord(secondDownloaded);
            await easel.recovering;
            await easel.close();
            const afterReopenUnmodified = (await storage.recentDocuments()).find((r) => r.id === secondDownloadedID);
            if (!afterReopenUnmodified?.downloaded) throw Error("Reopening marked recovery unmodified cleared its mark");

            await easel.openRecord(afterReopenUnmodified);
            await easel.edit("update", { id: easel.selected, name: "Reopened Marked Edit" });
            const reopenedEditID = easel.recoveryID;
            const { entry: reopenedEdit } = await waitForCopy(reopenedEditID);
            if (reopenedEdit.downloaded) throw Error("Edits to reopened marked recovery marked as downloaded");
            window.__reopenedEditID = reopenedEditID;
          } finally {
            easel.confirm = confirm;
            if (hasPicker) window.showSaveFilePicker = picker;
            else delete window.showSaveFilePicker;
          }
        }, recoveryState);

        await otherPage.evaluate(async () => {
          await easel.edit("update", { id: easel.selected, name: "Other Tab Again" });
          await easel.export("easel");
          await easel.recovering;
        });

        await page.evaluate(async ({ restoredID }) => {
          const storage = await import("/app/storage.js");
          const reopenedEditID = window.__reopenedEditID;
          delete window.__reopenedEditID;
          const keptReopenedEdit = (await storage.recentDocuments()).find((r) => r.id === reopenedEditID);
          if (!keptReopenedEdit || keptReopenedEdit.downloaded || !(await storage.readCopy(reopenedEditID))?.length) {
            throw Error("Other tab's download dropped edits to reopened marked recovery");
          }

          const hasPicker = Object.prototype.hasOwnProperty.call(window, "showSaveFilePicker");
          const picker = window.showSaveFilePicker;
          const confirm = easel.confirm;
          easel.confirm = async () => true;
          try {
            await easel.close();
            for (const entry of (await storage.recentDocuments()).filter((r) => r.recovery)) {
              if (entry.id !== restoredID) await storage.removeRecord(entry.id);
            }
            const restored = (await storage.recentDocuments()).find((r) => r.id === restoredID);
            await easel.openRecord(restored);
            window.showSaveFilePicker = async () => ({ createWritable: async () => ({ write: async () => {}, close: async () => {} }) });
            await easel.export("easel");
            await easel.close();
            if ((await storage.recentDocuments()).some((r) => r.id === restoredID) || await storage.readCopy(restoredID)) {
              throw Error("Saved recovery not retired");
            }
            await easel.load(() => easel.engine.call("new", { width: 8000, height: 16 }), "Wide.easel");
            easel.setZoom(1);
          } finally {
            easel.confirm = confirm;
            if (hasPicker) window.showSaveFilePicker = picker;
            else delete window.showSaveFilePicker;
          }
        }, recoveryState);
      } finally {
        await otherPage.close();
      }
      await page.locator(".app__detail canvas").first().waitFor();
      assert.equal(await page.evaluate(() => {
        const tile = easel.detail.firstChild;
        return tile.width === tile.offsetWidth && tile.width < 8000;
      }), true);
      await page.evaluate(() => {
        const tools = easel.tools;
        const point = (x) => ({ x, y: 120 });
        tools.pointers.set(1, point(100));
        tools.pointers.set(2, point(180));
        tools.beginGesture();
        tools.pointers.set(2, point(260));
        tools.updateGesture();
        const before = easel.viewport.scrollLeft;
        tools.pointers.set(1, point(70));
        tools.pointers.set(2, point(230));
        tools.updateGesture();
        tools.pointers.clear();
        tools.endGesture();
        if (easel.zoom !== 2 || easel.viewport.scrollLeft <= before) throw Error("Two finger pan and zoom");
      });
      await page.evaluate(async () => {
        await navigator.serviceWorker.ready;
        if (!await (await caches.open("easel-meta")).match("current")) throw Error("Missing offline version");
      });
      await page.waitForFunction(() => navigator.serviceWorker.controller);
      if (type === chromium) {
        await page.evaluate(async () => {
          const storage = await import("/app/storage.js");
          await storage.saveRecord({ id: "offline", name: "B.png", openedAt: Date.now() });
        });
        await page.context().setOffline(true);
        await page.reload();
        await page.waitForFunction(() => window.easel);
        await page.locator("[data-remove]").first().waitFor();
      }
      assert.deepEqual(errors, []);
      console.log("passed", type.name());
    } finally {
      await browser.close();
    }
  }
} finally {
  server.kill();
}
