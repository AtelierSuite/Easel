// Easel's window: the menu bar and toolbar, the canvas, the Layers inspector
// and the status bar, over one document at a time.

import { attachMenuBar, attachToolbarOverflow, openMenu } from "../design/menus.js";
import { dismissSheet } from "../design/sheets.js";
import { t, language } from "./i18n.js";
import { MAX_SIDE, MAX_PIXELS, zip, chooseFile, choosePackage, droppedDocument, bytesForEngine, decodePicture, isPicture, picturesInside, readHandle, saveFile, savePackage, writePackage } from "./files.js";
import * as storage from "./storage.js";
import { Tools } from "./tools.js";
import { GPUCanvas } from "./canvas.js";
import { layerItems, guideItems, drawGuides } from "./panels.js";
import { LayersInspector } from "./inspector.js";

const icon = (path, extra = "") => `<svg class="ds-icon" viewBox="0 0 16 16" aria-hidden="true"${extra}>${path}</svg>`;
const ICONS = {
  eye: icon('<path d="M1.5 8s2.4-4.5 6.5-4.5S14.5 8 14.5 8s-2.4 4.5-6.5 4.5S1.5 8 1.5 8z" fill="none" stroke="currentColor"/><circle cx="8" cy="8" r="2" fill="none" stroke="currentColor"/>'),
  eyeOff: icon('<path d="M1.5 8s2.4-4.5 6.5-4.5S14.5 8 14.5 8s-2.4 4.5-6.5 4.5S1.5 8 1.5 8z" fill="none" stroke="currentColor" opacity=".45"/><path d="M2.5 13.5l11-11" stroke="currentColor"/>'),
  folder: icon('<path d="M1.5 4.5v8h13v-7h-6l-1.5-1.5h-5.5z" fill="none" stroke="currentColor"/>'),
  chevron: icon('<path d="M6 4l4 4-4 4" fill="none" stroke="currentColor" stroke-width="1.5"/>'),
  zoomIn: icon('<circle cx="7" cy="7" r="4.5" fill="none" stroke="currentColor"/><path d="M10.5 10.5l3.5 3.5M5 7h4M7 5v4" stroke="currentColor"/>'),
  zoomOut: icon('<circle cx="7" cy="7" r="4.5" fill="none" stroke="currentColor"/><path d="M10.5 10.5l3.5 3.5M5 7h4" stroke="currentColor"/>'),
  fit: icon('<path d="M2 6V2h4M10 2h4v4M14 10v4h-4M6 14H2v-4" fill="none" stroke="currentColor"/>'),
  open: icon('<path d="M1.5 4.5v8h13v-7h-6l-1.5-1.5h-5.5z" fill="none" stroke="currentColor"/>'),
  share: icon('<path d="M8 10V2M5 5l3-3 3 3M3.5 7.5v6h9v-6" fill="none" stroke="currentColor"/>'),
  text: icon('<path d="M3 3.5h10M8 3.5v10" stroke="currentColor" stroke-width="1.5"/>'),
  vector: icon('<path d="M3 13C5 5 11 11 13 3" fill="none" stroke="currentColor"/><rect x="1.5" y="11.5" width="3" height="3" fill="none" stroke="currentColor"/><rect x="11.5" y="1.5" width="3" height="3" fill="none" stroke="currentColor"/>'),
  adjustment: icon('<circle cx="8" cy="8" r="6" fill="none" stroke="currentColor"/><path d="M8 2a6 6 0 0 1 0 12z" fill="currentColor"/>'),
  picture: icon('<rect x="1.5" y="2.5" width="13" height="11" fill="none" stroke="currentColor"/><path d="M1.5 11l4-4 3 3 2-2 4 4" fill="none" stroke="currentColor"/><circle cx="11" cy="5.5" r="1" fill="currentColor"/>'),
  close: icon('<path d="M4 4l8 8M12 4l-8 8" stroke="currentColor" stroke-width="1.5"/>'),
  undo: icon('<path d="M5.5 3L2.5 6l3 3M2.5 6h7a4 4 0 0 1 0 8h-3" fill="none" stroke="currentColor"/>'),
  redo: icon('<path d="M10.5 3l3 3-3 3M13.5 6h-7a4 4 0 0 0 0 8h3" fill="none" stroke="currentColor"/>'),
  layers: icon('<path d="M8 2l6.5 3.5L8 9 1.5 5.5z" fill="none" stroke="currentColor"/><path d="M1.5 8.5L8 12l6.5-3.5M1.5 11.5L8 15l6.5-3.5" fill="none" stroke="currentColor"/>'),
  rotate: icon('<path d="M13 8a5 5 0 1 1-1.5-3.6M13 2v3h-3" fill="none" stroke="currentColor"/>'),
  plus: icon('<path d="M8 3v10M3 8h10" stroke="currentColor" stroke-width="1.5"/>'),
  duplicate: icon('<rect x="5.5" y="5.5" width="8" height="8" fill="none" stroke="currentColor"/><path d="M3.5 10.5h-1v-8h8v1" fill="none" stroke="currentColor"/>'),
  mergeDown: icon('<path d="M8 1.5v6M5.5 5L8 7.5 10.5 5" fill="none" stroke="currentColor"/><path d="M8 9l6.5 2.5L8 14l-6.5-2.5z" fill="currentColor"/>'),
  trash: icon('<path d="M2.5 4h11M6 4V2.5h4V4M4 4l.7 9.5h6.6L12 4" fill="none" stroke="currentColor"/>'),
  more: icon('<circle cx="3.5" cy="8" r="1.2" fill="currentColor"/><circle cx="8" cy="8" r="1.2" fill="currentColor"/><circle cx="12.5" cy="8" r="1.2" fill="currentColor"/>'),
  lock: icon('<rect x="3.5" y="7" width="9" height="7" rx="1" fill="currentColor"/><path d="M5.5 7V5a2.5 2.5 0 0 1 5 0v2" fill="none" stroke="currentColor"/>'),
  clipped: icon('<path d="M4 2.5v6.5h7M8.5 6.5L11 9l-2.5 2.5" fill="none" stroke="currentColor"/>'),
  smart: icon('<rect x="2.5" y="2.5" width="11" height="11" fill="none" stroke="currentColor"/><path d="M5 11l2.5-3 2 2 1.5-2" fill="none" stroke="currentColor"/>'),
};

const ZOOMS = [0.05, 0.0833, 0.125, 0.1667, 0.25, 0.3333, 0.5, 0.6667, 1, 1.5, 2, 3, 4, 6, 8, 12, 16, 24, 32];
const DISPLAY_LIMIT = 4096;
const RECENT_LIMIT = 12;
const SOURCE_CODE_URL = "https://github.com/AtelierSuite/Easel";

const escapeHTML = (text) => String(text).replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" })[c]);
const isMac = /Mac|iPhone|iPad/.test(navigator.platform);
const shortcut = (key) => (isMac ? `⌘${key}` : `Ctrl+${key}`);

export class EaselWindow {
  constructor(root, engine) {
    this.root = root;
    this.engine = engine;
    this.doc = null;
    this.info = null;
    this.name = "";
    this.selected = null;
    this.zoom = 1;
    this.rotation = 0;
    this.renderToken = 0;
    this.thumbnails = new Map();
    this.build();
    engine.addEventListener("fatal", () => this.crashed());
  }

  // ------------------------------------------------------------ Building

  build() {
    const viewButtons = `
        <button class="ds-button ds-button--ghost ds-button--icon" data-action="zoomOut" title="${escapeHTML(t("Menu.ZoomOut"))}" aria-label="${escapeHTML(t("Menu.ZoomOut"))}" disabled>${ICONS.zoomOut}</button>
        <button class="ds-button ds-button--ghost app__zoom ds-numeric" data-action="actual" title="${escapeHTML(t("Canvas.ActualSize"))}" disabled>100%</button>
        <button class="ds-button ds-button--ghost ds-button--icon" data-action="zoomIn" title="${escapeHTML(t("Menu.ZoomIn"))}" aria-label="${escapeHTML(t("Menu.ZoomIn"))}" disabled>${ICONS.zoomIn}</button>
        <button class="ds-button ds-button--ghost app__rotation ds-numeric" data-action="resetRotation" title="${escapeHTML(t("Canvas.ResetRotation"))}" aria-label="${escapeHTML(t("Canvas.ResetRotation"))}" hidden>${ICONS.rotate}<span class="app__rotation-value"></span></button>
        <button class="ds-button ds-button--ghost ds-button--icon" data-action="fit" title="${escapeHTML(t("Canvas.FitToScreen"))}" aria-label="${escapeHTML(t("Canvas.FitToScreen"))}" disabled>${ICONS.fit}</button>
        <div class="ds-toolbar__separator"></div>
        <button class="ds-button ds-button--ghost ds-button--icon" data-action="export" title="${escapeHTML(t("Menu.Export"))}" aria-label="${escapeHTML(t("Menu.Export"))}" disabled>${ICONS.share}</button>`;
    this.root.innerHTML = `
      <div class="ds-menu-bar"></div>
      <div class="ds-toolbar app__toolbar">
        <div class="ds-toolbar__title" data-overflow="never"><span class="app__title">Easel</span><span class="ds-toolbar__subtitle app__subtitle"></span></div>
        <div class="ds-toolbar__spacer"></div>
        <button class="ds-button ds-button--ghost ds-button--icon" data-action="undo" title="${escapeHTML(t("Toolbar.Undo"))}" aria-label="${escapeHTML(t("Toolbar.Undo"))}" disabled>${ICONS.undo}</button>
        <button class="ds-button ds-button--ghost ds-button--icon" data-action="redo" title="${escapeHTML(t("Toolbar.Redo"))}" aria-label="${escapeHTML(t("Toolbar.Redo"))}" disabled>${ICONS.redo}</button>
        <div class="ds-toolbar__separator"></div>${viewButtons}
        <button class="ds-button ds-button--primary ds-button--xs app__update" data-overflow="never">${escapeHTML(t("Web.Update.Button"))}</button>
      </div>
      <nav class="app__tools" aria-label="${escapeHTML(t("Web.Tools.Title"))}" hidden></nav>
      <div class="ds-window__accessory app__options" hidden>
        <div class="app__options-tools"></div>
        <button class="ds-button ds-button--ghost ds-button--icon app__layers-toggle" data-action="layers" title="${escapeHTML(t("Web.Layers.Title"))}" aria-label="${escapeHTML(t("Web.Layers.Title"))}" aria-pressed="false">${ICONS.layers}</button>
      </div>
      <div class="ds-window__content app__content">
        <div class="app__start"></div>
        <div class="app__viewport" hidden><div class="app__stage"><canvas class="app__canvas" role="img" aria-label="${escapeHTML(t("Web.Canvas"))}"></canvas><svg class="app__overlay" aria-hidden="true"><g class="app__guides"></g><g class="app__draft"></g><g class="app__ants"></g></svg></div></div>
        <div class="app__busy" role="status" aria-live="polite" hidden><div class="ds-spinner"></div><span class="ds-caption"></span></div>
      </div>
      <aside class="ds-inspector app__inspector" aria-label="${escapeHTML(t("Web.Layers.Title"))}" hidden></aside>
      <div class="ds-status-bar app__status" hidden>
        <span class="app__status-size ds-numeric"></span><span class="app__status-layers ds-numeric"></span>
        <span class="ds-status-bar__spacer"></span>
        <button class="ds-button ds-button--ghost ds-button--xs app__status-losses" type="button" hidden>${escapeHTML(t("Toolbar.UnsupportedFeatures"))}</button>
      </div>`;
    const $ = (selector) => this.root.querySelector(selector);
    this.toolbar = $(".app__toolbar");
    this.title = $(".app__title");
    this.subtitle = $(".app__subtitle");
    this.start = $(".app__start");
    this.viewport = $(".app__viewport");
    this.stage = $(".app__stage");
    this.canvas = $(".app__canvas");
    this.overlay = $(".app__overlay");
    this.detail = document.createElement("div");
    this.detail.className = "app__detail";
    this.detail.setAttribute("aria-hidden", "true");
    this.overlay.before(this.detail);
    this.viewport.addEventListener("scroll", () => this.scheduleDetail());
    for (const type of ["pointerdown", "pointerup", "pointercancel"]) {
      this.viewport.addEventListener(type, () => this.scheduleDetail(), true);
    }
    this.draftLayer = $(".app__draft");
    this.ants = $(".app__ants");
    this.busy = $(".app__busy");
    this.inspector = $(".app__inspector");
    this.status = $(".app__status");
    this.zoomLabels = [...this.root.querySelectorAll(".app__zoom")];
    this.rotationButton = $(".app__rotation");
    this.rotationLabel = $(".app__rotation-value");
    this.toolPicker = $(".app__tools");
    this.optionsBar = $(".app__options");
    this.layersToggle = $(".app__layers-toggle");
    this.updateButton = $(".app__update");

    this.menuBar = attachMenuBar($(".ds-menu-bar"), this.menus(), { label: "Easel" });
    attachToolbarOverflow(this.toolbar);
    this.pendingEdits = 0;
    this.rulers = false;
    this.snap = false;
    try {
      this.canvasView = new GPUCanvas(this.canvas);
      this.canvasView.onRestore = () => this.render();
      this.gpu = true;
    } catch {
      // Without WebGL 2 the engine draws the whole picture, and strokes show once painted.
      this.canvasView = { beginStroke() {}, updateStroke() {}, endStroke() {}, cancelStroke() {} };
      this.gpu = false;
    }
    this.tools = new Tools(this);

    this.root.addEventListener("click", (event) => {
      const button = event.target.closest("[data-action]");
      if (button && !button.disabled) this.perform(button.dataset.action);
    });
    $(".app__status-losses").addEventListener("click", () => this.showLosses());
    this.panel = new LayersInspector(this, this.inspector);
    document.addEventListener("paste", (event) => this.pasted(event));
    this.viewport.addEventListener("wheel", (event) => this.wheel(event), { passive: false });
    for (const type of ["gesturestart", "gesturechange", "gestureend"]) {
      this.viewport.addEventListener(type, (event) => this.trackpadGesture(event), { passive: false });
    }
    window.addEventListener("keydown", (event) => this.keyDown(event));
    window.addEventListener("resize", () => this.doc && this.layout());
    this.watchDrops();
    this.watchLaunches();
    window.addEventListener("beforeunload", (event) => {
      if (!this.edited || this.leaving || this.hasCrashed) return;
      event.preventDefault();
      event.returnValue = "";
    });
  }

  menus() {
    const has = () => this.doc !== null;
    const self = this;
    return [
      {
        label: t("Menu.File"),
        get items() {
          return [
            { label: t("Web.Menu.NewImage"), shortcut: shortcut("N"), action: () => self.perform("new") },
            { label: t("Menu.Open"), shortcut: shortcut("O"), action: () => self.perform("open") },
            { label: t("Web.Menu.OpenPackage"), action: () => self.perform("openPackage") },
            { label: t("Web.Menu.OpenSample"), action: () => self.perform("sample") },
            { separator: true },
            { label: t("Menu.Save"), shortcut: shortcut("S"), disabled: !has(), action: () => self.save() },
            { label: t("Menu.Export"), disabled: !has(), submenu: self.exportItems() },
            { separator: true },
            { label: t("Menu.Close"), shortcut: shortcut("W"), disabled: !has(), action: () => self.perform("close") },
          ];
        },
      },
      {
        label: t("Menu.Edit"),
        get items() {
          return [
            { label: t("Edit.Cut"), shortcut: shortcut("X"), disabled: !self.info?.selection, action: () => self.panel.copy(true) },
            { label: t("Edit.Copy"), shortcut: shortcut("C"), disabled: !has(), action: () => self.panel.copy() },
            { label: t("Edit.Paste"), shortcut: shortcut("V"), disabled: !has(), action: () => self.panel.paste() },
            { label: t("Menu.ImportImage"), disabled: !has(), action: () => self.panel.importFile() },
            { separator: true },
            { label: t("Generate.Expand"), disabled: !has(), action: () => self.generationPanel(true) },
            { label: t("Canvas.SuperResolution"), disabled: !self.info?.canEnlarge, action: () => self.edit("enlarge", {}, { all: true }) },
            { label: t("Canvas.Resample"), disabled: !has(), action: () => self.newImage("resize") },
            { label: t("Panel.ImageSize.Title"), disabled: !has(), action: () => self.newImage("canvas") },
            { label: t("Panel.History.Title"), disabled: !has(), submenu: Array.from({ length: self.info?.historyCount ?? 0 }, (_, index) => ({
              label: index ? "#" + index : t("History.Opened"), checked: index === self.info.historyIndex,
              action: () => self.edit("history", { index }, { all: true }),
            })) },
            { label: t("Toolbar.Undo"), shortcut: shortcut("Z"), disabled: !self.info?.canUndo, action: () => self.perform("undo") },
            { label: t("Toolbar.Redo"), shortcut: isMac ? "⇧⌘Z" : "Ctrl+Y", disabled: !self.info?.canRedo, action: () => self.perform("redo") },
          ];
        },
      },
      {
        label: t("Menu.Layer"),
        get items() { return layerItems(self); },
      },
      {
        label: t("Menu.Select"),
        get items() {
          const selected = Boolean(self.info?.selection);
          return [
            { label: t("Select.All"), shortcut: shortcut("A"), disabled: !has(), action: () => self.selectArea({ shape: "all" }) },
            { label: t("Select.Deselect"), shortcut: shortcut("D"), disabled: !selected, action: () => self.selectArea({ shape: "none" }) },
            { label: t("Select.Invert"), shortcut: isMac ? "⇧⌘I" : "Ctrl+Shift+I", disabled: !selected, action: () => self.selectArea({ shape: "invert" }) },
            { separator: true },
            { label: t("Generate.Fill"), disabled: !selected, action: () => self.generationPanel() },
            { label: t("Select.Clear"), shortcut: isMac ? "⌫" : "Del", disabled: !selected, action: () => self.edit("clear", {}) },
          ];
        },
      },
      {
        label: t("Menu.View"),
        get items() {
          return [
            ...(has() ? guideItems(self) : []),
            { label: t("Menu.ZoomIn"), shortcut: shortcut("+"), disabled: !has(), action: () => self.perform("zoomIn") },
            { label: t("Menu.ZoomOut"), shortcut: shortcut("−"), disabled: !has(), action: () => self.perform("zoomOut") },
            { label: t("Canvas.ActualSize"), shortcut: shortcut("1"), disabled: !has(), action: () => self.perform("actual") },
            { label: t("Canvas.FitToScreen"), shortcut: shortcut("0"), disabled: !has(), action: () => self.perform("fit") },
            { label: t("Canvas.ResetRotation"), disabled: !has() || !self.rotation, action: () => self.perform("resetRotation") },
          ];
        },
      },
      {
        label: t("Menu.Help"),
        get items() {
          return [{ label: t("Shortcuts.Title"), action: () => {
            const items = self.menus().slice(0, -1).flatMap((menu) => menu.items)
              .filter((item) => item.shortcut).map((item) => item.label + "   " + item.shortcut);
            self.confirm({ message: t("Shortcuts.Title"), items });
          } }, { label: t("Menu.About %@", "Easel"), action: () => self.about() }];
        },
      },
    ];
  }

  exportItems() {
    return [
      { label: t("ExportPreset.Menu"), action: () => this.exportPresets() },
      { label: t("Export.Assets"), action: () => this.export("assets") },
      { label: t("Export.PNG"), action: () => this.export("png") },
      { label: t("Export.JPEG"), action: () => this.exportJPEG() },
      { label: t("Export.PSD"), action: () => this.export("psd") },
      { label: t("Web.Export.PSB"), action: () => this.export("psb") },
      ...(this.info?.canExportPXD ? [{ label: "Pixelmator Pro", action: () => this.export("pxd") }] : []),
      { label: t("Export.PDF"), action: () => this.export("pdf") },
      { label: t("Export.SVG"), action: () => this.export("svg") },
      ...("showDirectoryPicker" in window ? [{ label: t("Web.Export.Folder"), action: () => this.export("easel", { folder: true }) }] : []),
      { label: t("Export.Easel") + " (.zip)", action: () => this.export("easel") },
    ];
  }

  perform(action) {
    switch (action) {
      case "open": return this.openChosen();
      case "openPackage": return this.openPackage();
      case "new": return this.newImage();
      case "sample": return this.load(() => this.engine.call("sample"), "Easel");
      case "close": return this.close();
      case "zoomIn": return this.setZoom(ZOOMS.find((z) => z > this.zoom + 1e-6) ?? this.zoom);
      case "zoomOut": return this.setZoom([...ZOOMS].reverse().find((z) => z < this.zoom - 1e-6) ?? this.zoom);
      case "actual": return this.setZoom(1);
      case "fit": return this.fitView();
      case "resetRotation": return this.setRotation(0);
      case "export": return this.showExportMenu();
      case "layers": return this.toggleLayers();
      case "undo":
      case "redo": return this.edit(action, {}, { all: true });
      default: return undefined;
    }
  }

  showStart() {
    this.root.querySelector(".app__loading")?.remove();
    this.showDocument(false);
    this.refreshRecents();
  }

  async refreshRecents() {
    this.recents = await storage.recentDocuments();
    if (!this.start.hidden) this.renderStart();
  }

  renderStart() {
    const recents = this.recents ?? [];
    const relative = new Intl.RelativeTimeFormat(language, { numeric: "auto" });
    const when = (time) => {
      const minutes = Math.round((time - Date.now()) / 60000);
      if (Math.abs(minutes) < 60) return relative.format(minutes, "minute");
      const hours = Math.round(minutes / 60);
      if (Math.abs(hours) < 24) return relative.format(hours, "hour");
      return new Intl.DateTimeFormat(language, { dateStyle: "medium" }).format(time);
    };
    this.start.innerHTML = `
      <div class="app__start-inner">
        <h1 class="ds-heading-04">Easel</h1>
        <p class="ds-body app__start-intro">${escapeHTML(t("Web.Start.Intro"))}</p>
        <div class="app__start-actions">
          <button class="ds-button ds-button--primary" data-action="new">${escapeHTML(t("Web.Start.New"))}</button>
          <button class="ds-button ds-button--bordered" data-action="open">${escapeHTML(t("Menu.Open"))}</button>
        </div>
        <h2 class="ds-heading-compact app__start-heading">${escapeHTML(t("Menu.OpenRecent"))}</h2>
        ${recents.length ? `<table class="ds-table app__recents"><tbody>
          ${recents.map((record) => `<tr data-id="${escapeHTML(record.id)}" tabindex="0">
            <td>${record.isPackage ? ICONS.folder : ICONS.picture} <span>${escapeHTML(record.name)}</span></td>
            <td class="ds-numeric app__recent-date">${escapeHTML(when(record.openedAt))}</td>
            <td class="app__recent-remove"><button class="ds-button ds-button--ghost ds-button--icon ds-button--xs" data-remove="${escapeHTML(record.id)}" aria-label="${escapeHTML(t("Web.Start.Remove"))}" title="${escapeHTML(t("Web.Start.Remove"))}">${ICONS.close}</button></td>
          </tr>`).join("")}</tbody></table>`
        : `<p class="ds-caption">${escapeHTML(t("Web.Start.NoRecent"))}</p>`}
      </div>`;
    for (const row of this.start.querySelectorAll("tr[data-id]")) {
      const record = recents.find((entry) => entry.id === row.dataset.id);
      row.addEventListener("click", (event) => {
        if (event.target.closest("[data-remove]")) return;
        this.openRecord(record);
      });
      row.addEventListener("keydown", (event) => event.target === row && event.key === "Enter" && this.openRecord(record));
    }
    for (const button of this.start.querySelectorAll("[data-remove]")) {
      button.addEventListener("click", async () => {
        await storage.removeRecord(button.dataset.remove);
        this.refreshRecents();
      });
    }
  }

  showDocument(shown) {
    this.start.hidden = shown;
    this.viewport.hidden = !shown;
    this.inspector.hidden = !shown;
    this.status.hidden = !shown;
    this.toolPicker.hidden = !shown;
    this.optionsBar.hidden = !shown;
    for (const button of this.root.querySelectorAll(".ds-toolbar [data-action]")) button.disabled = !shown;
    this.showUndo();
    this.tools.reset();
    if (!shown) this.toggleLayers(false);
    else this.tools.reveal();
    this.root.classList.toggle("is-empty", !shown);
    if (!shown) {
      this.renderStart();
      this.title.textContent = "Easel";
      this.subtitle.textContent = "";
      document.title = "Easel";
    }
  }

  // ------------------------------------------------------------ Documents

  async openChosen() {
    const chosen = await chooseFile();
    if (chosen) await this.openFile(chosen.file, { handle: chosen.handle });
  }

  async openPackage() {
    const chosen = await choosePackage();
    if (chosen) await this.openPackageBytes(chosen.name, chosen.bytes, null, chosen.directory, chosen.manifest);
  }

  async openPackageBytes(name, bytes, record = null, directory = null, manifest = null) {
    await this.load(() => this.openInEngine({ name, package: true }, bytes.slice()), name, { bytes: record ? null : bytes, isPackage: true, record, directory, manifest });
  }

  /** Opens a file, remembering it in Open Recent by its handle, or else by a copy of it. */
  async openFile(file, { handle = null, record = null } = {}) {
    let copy = null;
    try {
      if (!handle && !record?.kept) copy = new Uint8Array(await file.arrayBuffer());
    } catch (error) {
      this.alert(t("Web.Error.Open %@ %@", file.name, error.message));
      return;
    }
    await this.load(async () => {
      let bytes;
      try {
        bytes = await bytesForEngine(file);
      } catch {
        throw new Error(t("Web.Error.Picture"));
      }
      try {
        return await this.openInEngine({ name: file.name }, bytes);
      } catch (error) {
        // A picture the engine's decoder rejects, such as a 12-bit JPEG, may still be one the browser reads.
        const decoded = error.fatal || !isPicture(file) ? null : await decodePicture(file).catch(() => null);
        if (!decoded) throw error;
        return this.openInEngine({ name: file.name }, decoded);
      }
    }, file.name, { handle, bytes: copy, record, lastModified: file.lastModified });
  }

  /** Opens a document in the engine, first handing it the pictures inside that only the browser decodes. */
  async openInEngine(params, bytes) {
    for (const picture of await picturesInside(bytes)) await this.engine.call("picture", { key: picture.key }, picture.bytes);
    return this.engine.call("open", params, bytes);
  }

  async openRecord(record) {
    try {
      if (record.handle) {
        const file = await readHandle(record.handle);
        if (file) await this.openFile(file, { handle: record.handle, record });
        return;
      }
      const bytes = record.kept ? await storage.readCopy(record.id) : null;
      if (!bytes) {
        this.alert(t("Web.Error.Missing %@", record.name));
        return;
      }
      if (record.isPackage) await this.openPackageBytes(record.name, bytes, record);
      else await this.openFile(new File([bytes], record.name), { record });
    } catch (error) {
      this.alert(t("Web.Error.Open %@ %@", record.name, error.message));
    }
  }

  /** Puts a document at the top of Open Recent. */
  async remember(name, { handle = null, bytes = null, isPackage = false, record = null }) {
    const recents = await storage.recentDocuments();
    let existing = record;
    if (!existing && handle) {
      for (const entry of recents) {
        if (entry.handle && (await entry.handle.isSameEntry?.(handle))) {
          existing = entry;
          break;
        }
      }
    }
    // Without a handle there's no telling two files apart but by name: the newer copy replaces the older.
    if (!existing && !handle) existing = recents.find((entry) => !entry.handle && !entry.recovery && entry.name === name && Boolean(entry.isPackage) === isPackage) ?? null;
    const entry = { id: existing?.id ?? crypto.randomUUID(), name, openedAt: Date.now(), recovery: Boolean(existing?.recovery), isPackage: isPackage || Boolean(existing?.isPackage) };
    if (handle) {
      entry.handle = handle;
      if (existing?.kept) await storage.removeCopy(entry.id);
    } else if (bytes) {
      entry.kept = await storage.writeCopy(entry.id, bytes);
    } else {
      entry.kept = Boolean(existing?.kept);
    }
    await storage.saveRecord(entry);
    for (const old of recents.filter((r) => r.id !== entry.id && !r.recovery).slice(RECENT_LIMIT - 1)) await storage.removeRecord(old.id);
    storage.persist();
  }

  /** Runs `request`, which makes a document, and shows it. */
  async load(request, name, remembering = null) {
    if (!(await this.discardChanges())) return;
    this.setBusy(t("Web.Opening"));
    try {
      const { response } = await request();
      if (this.doc !== null) this.engine.call("close", { doc: this.doc }).catch(() => {});
      this.doc = response.doc;
      this.original = remembering?.directory ?? remembering?.handle ?? null;
      this.recoveryID = crypto.randomUUID();
      this.originalTimestamp = remembering?.lastModified;
      this.originalManifest = remembering?.manifest;
      this.name = name.replace(/\.(?:easel|pxd)\.zip$|\.[^.]+$/i, "");
      this.info = response;
      this.selected = response.rows.find((row) => row.kind === "layer")?.id ?? null;
      this.thumbnails.clear();
      this.editingMask = false;
      this.title.textContent = this.name;
      document.title = `${this.name} – Easel`;
      this.showDocument(true);
      this.showInfo();
      this.zoom = this.fitZoom();
      this.rotation = 0;
      this.layout();
      await this.render();
      if (remembering) this.remember(name, remembering).catch(() => {});
    } catch (error) {
      this.alert(t("Web.Error.Open %@ %@", name, error.message));
    } finally {
      this.setBusy(null);
    }
  }

  /** Whether the document has unsaved changes. */
  get edited() {
    return this.doc !== null && Boolean(this.info?.edited);
  }

  /** Asks before the document's unsaved changes are thrown away; resolves to whether they may be. */
  async discardChanges() {
    if (!this.edited || this.hasCrashed) return true;
    return this.confirm({ message: t("Web.Discard.Message %@", this.name), confirm: t("Web.Discard.Confirm"), danger: true });
  }

  async close() {
    if (this.doc === null || !(await this.discardChanges())) return;
    this.engine.call("close", { doc: this.doc }).catch(() => {});
    this.doc = null;
    this.info = null;
    this.original = null;
    this.scheduleDetail();
    this.showStart();
  }

  newImage(mode = "new") {
    const backdrop = this.sheet(`
      <form class="ds-sheet" role="dialog" aria-labelledby="new-title">
        <div class="ds-sheet__body">
          <h2 class="ds-sheet__title" id="new-title">${escapeHTML(t("Web.New.Title"))}</h2>
          <div class="ds-form app__new-form">
            <label class="ds-form__label" for="new-width">${escapeHTML(t("ImageSize.Width"))}</label>
            <span class="ds-form__control"><input class="ds-text-input ds-numeric" id="new-width" type="number" min="1" max="${MAX_SIDE}" value="2048" required> ${escapeHTML(t("ImageSize.Pixels"))}</span>
            <label class="ds-form__label" for="new-height">${escapeHTML(t("ImageSize.Height"))}</label>
            <span class="ds-form__control"><input class="ds-text-input ds-numeric" id="new-height" type="number" min="1" max="${MAX_SIDE}" value="1536" required> ${escapeHTML(t("ImageSize.Pixels"))}</span>
            <span class="ds-form__label">${escapeHTML(t("Web.New.Background"))}</span>
            <span class="ds-form__control"><span class="ds-segmented" role="radiogroup">
              <button type="button" class="ds-segmented__segment" role="radio" aria-checked="true" data-fill="white">${escapeHTML(t("Color.White"))}</button>
              <button type="button" class="ds-segmented__segment" role="radio" aria-checked="false" data-fill="clear">${escapeHTML(t("LayerFilters.Transparent"))}</button>
            </span></span>
          </div>
        </div>
        <div class="ds-sheet__buttons">
          <button class="ds-button" type="button" data-cancel>${escapeHTML(t("Common.Cancel"))}</button>
          <button class="ds-button ds-button--primary" type="submit">${escapeHTML(t("Web.New.Create"))}</button>
        </div>
      </form>`);
    const form = backdrop.querySelector("form");
    if (mode !== "new") {
      form.querySelector("#new-title").textContent = t(mode === "canvas" ? "Panel.ImageSize.Title" : "Canvas.Resample");
      form.querySelector("#new-width").value = this.info.width;
      form.querySelector("#new-height").value = this.info.height;
      form.querySelector("[type=submit]").textContent = t("Common.OK");
      const control = form.querySelector("[data-fill]").closest(".ds-form__control");
      const label = control.previousElementSibling;
      if (mode === "canvas") {
        label.textContent = t("Canvas.Extend");
        label.htmlFor = "extend";
        control.innerHTML = '<input type="checkbox" id="extend">';
      } else { label.remove(); control.remove(); }
    }
    const widthInput = form.querySelector("#new-width");
    const heightInput = form.querySelector("#new-height");
    const validate = () => {
      const exceeds = widthInput.valueAsNumber * heightInput.valueAsNumber > MAX_PIXELS;
      heightInput.setCustomValidity(exceeds ? "≤ " + MAX_PIXELS.toLocaleString() + " " + t("ImageSize.Pixels") : "");
    };
    form.addEventListener("input", validate);
    validate();
    let fill = "white";
    form.addEventListener("click", (event) => {
      const segment = event.target.closest("[data-fill]");
      if (!segment) return;
      fill = segment.dataset.fill;
      for (const s of form.querySelectorAll("[data-fill]")) s.setAttribute("aria-checked", String(s === segment));
    });
    form.addEventListener("submit", (event) => {
      event.preventDefault();
      const width = Number(form.querySelector("#new-width").value);
      const height = Number(form.querySelector("#new-height").value);
      dismissSheet(backdrop);
      if (mode !== "new") return this.edit("resize", { width, height, canvas: mode === "canvas", extend: Boolean(form.querySelector("#extend")?.checked) }, { all: true });
      this.load(() => this.engine.call("new", { width, height, fill: fill === "white" ? [1, 1, 1, 1] : [0, 0, 0, 0] }), t("Export.DefaultName"));
    });
    form.querySelector("#new-width").select();
  }

  /** Asks for a JPEG's quality, remembering the last one chosen, then exports. */
  exportJPEG() {
    if (this.doc === null) return;
    let quality = 92;
    try {
      quality = Number(localStorage.getItem("easel.jpegQuality")) || quality;
    } catch {
      // Storage may be unavailable; the default stands.
    }
    const backdrop = this.sheet(`
      <form class="ds-sheet" role="dialog" aria-labelledby="jpeg-title">
        <div class="ds-sheet__body">
          <h2 class="ds-sheet__title" id="jpeg-title">${escapeHTML(t("Export.JPEG"))}</h2>
          <div class="ds-form">
            <label class="ds-form__label" for="jpeg-quality">${escapeHTML(t("ExportPreset.Quality"))}</label>
            <div class="ds-slider"><input id="jpeg-quality" type="range" min="10" max="100" step="1" value="${quality}"><span class="ds-numeric app__setting-value">${quality}%</span></div>
          </div>
        </div>
        <div class="ds-sheet__buttons">
          <button class="ds-button" type="button" data-cancel>${escapeHTML(t("Common.Cancel"))}</button>
          <button class="ds-button ds-button--primary" type="submit">${escapeHTML(t("Menu.Export"))}</button>
        </div>
      </form>`);
    const form = backdrop.querySelector("form");
    const input = form.querySelector("#jpeg-quality");
    input.addEventListener("input", () => {
      form.querySelector(".app__setting-value").textContent = `${input.value}%`;
    });
    form.addEventListener("submit", (event) => {
      event.preventDefault();
      const chosen = Number(input.value);
      try {
        localStorage.setItem("easel.jpegQuality", String(chosen));
      } catch {
        // Not remembered; nothing else depends on it.
      }
      dismissSheet(backdrop);
      this.export("jpeg", { quality: chosen / 100 });
    });
    input.focus();
  }

  actionFiles() {
    const doc = this.doc;
    if (doc == null || this.saving || !this.info?.actionEditsLayers || this.info.recordingAction) return;
    const picker = document.createElement("input");
    picker.type = "file";
    picker.accept = "image/png,image/jpeg";
    picker.multiple = true;
    picker.addEventListener("change", async () => {
      if (!picker.files.length || this.saving || this.doc !== doc) return;
      this.saving = true;
      this.setBusy(t("Web.Exporting"));
      try {
        const entries = [];
        let total = 0;
        for (const file of picker.files) {
          if (doc !== this.doc) return;
          const { payload } = await this.engine.call("actionImage", { doc }, new Uint8Array(await file.arrayBuffer()));
          total += payload.byteLength;
          if (total > 256 * 1024 * 1024 || entries.length >= 1000) throw new Error(t("Error.ImageUnwritable"));
          const stem = file.name.replace(/\.[^.]*$/, "").replace(/[/\\:*?"<>|%\x00-\x1f]/g, "-").slice(0, 80);
          entries.push({ path: String(entries.length + 1) + "-" + stem + ".png", bytes: new Uint8Array(payload) });
        }
        this.setBusy(null);
        await saveFile(zip(entries), "Easel.zip", "application/zip");
      } catch (error) {
        if (error.name !== "AbortError") this.alert(t("Web.Error.Export %@", error.message));
      } finally {
        this.saving = false;
        this.setBusy(null);
      }
    }, { once: true });
    picker.click();
  }

  newExportPreset(save) {
    const field = (id, key, attributes) => `<label class="ds-form__label" for="${id}">${escapeHTML(t("ExportPreset." + key))}</label>
      <input id="${id}" class="ds-text-input" ${attributes}>`;
    const side = `type="number" min="1" max="${MAX_SIDE}" placeholder="${escapeHTML(t("ExportPreset.Any"))}"`;
    const backdrop = this.sheet(`<form class="ds-sheet" role="dialog" aria-labelledby="preset-title">
      <div class="ds-sheet__body"><h2 id="preset-title" class="ds-sheet__title">${escapeHTML(t("ExportPreset.New"))}</h2>
      <div class="ds-form app__new-form">
        ${field("preset-name", "Name", 'type="text" maxlength="60" required')}
        <label class="ds-form__label" for="preset-format">${escapeHTML(t("ExportPreset.Format"))}</label>
        <select class="ds-text-input" id="preset-format"><option>JPEG</option><option>PNG</option></select>
        ${field("preset-width", "MaxWidth", side)}
        ${field("preset-height", "MaxHeight", side)}
        ${field("preset-quality", "Quality", 'type="number" min="10" max="100" value="85" required')}
      </div></div>
      <div class="ds-sheet__buttons"><button class="ds-button" type="button" data-cancel>${escapeHTML(t("Common.Cancel"))}</button>
      <button class="ds-button ds-button--primary" type="submit">${escapeHTML(t("Menu.Save"))}</button></div></form>`);
    const input = key => backdrop.querySelector("#preset-" + key);
    const quality = input("quality"), format = input("format"), title = input("name");
    title.focus();
    format.onchange = () => { quality.disabled = format.value === "PNG"; };
    backdrop.querySelector("form").onsubmit = event => {
      event.preventDefault();
      if (!title.value.trim()) { title.focus(); return; }
      const key = "custom-" + Array.from(crypto.getRandomValues(new Uint8Array(16)), v => v.toString(16).padStart(2, "0")).join("");
      if (save([key, input("width").valueAsNumber || MAX_SIDE, input("height").valueAsNumber || MAX_SIDE,
        quality.disabled ? 0 : quality.valueAsNumber, title.value.trim()])) dismissSheet(backdrop);
    };
  }

  exportPresets() {
    const doc = this.doc, info = this.info, name = this.name;
    if (doc == null || this.saving) return;
    const presets = [
      ["Web", 1600, 1600, 80], ["Thumbnail", 400, 400, 75], ["Social", 1080, 1350, 90],
      ["AppStore", 1320, 2868, 0], ["FullPNG", MAX_SIDE, MAX_SIDE, 0],
    ];
    let selected = ["Web", "Thumbnail"];
    try {
      const previous = JSON.parse(localStorage.getItem("easel.exports"));
      if (Array.isArray(previous)) selected = previous;
    } catch {}
    const storageKey = "easel.customExports";
    const validSide = n => Number.isInteger(n) && n >= 1 && n <= MAX_SIDE;
    let custom = [];
    try {
      const saved = JSON.parse(localStorage.getItem(storageKey));
      const keys = new Set();
      if (Array.isArray(saved)) custom = saved.filter(row => Array.isArray(row) && row.length === 5 &&
        typeof row[0] === "string" && /^custom-[a-f0-9]{32}$/.test(row[0]) &&
        validSide(row[1]) && validSide(row[2]) && Number.isInteger(row[3]) &&
        (row[3] === 0 || (row[3] >= 10 && row[3] <= 100)) &&
        typeof row[4] === "string" && row[4].trim() && row[4].length <= 60 && !keys.has(row[0]) && keys.add(row[0]));
    } catch {}
    const backdrop = this.sheet(`<form class="ds-sheet" role="dialog" aria-labelledby="batch-title">
      <div class="ds-sheet__body"><h2 id="batch-title" class="ds-sheet__title">${escapeHTML(t("ExportPreset.Title"))}</h2>
      <div class="app__presets" data-presets></div>
      <button class="ds-button" type="button" data-new-preset>${escapeHTML(t("ExportPreset.New"))}</button></div>
      <div class="ds-sheet__buttons"><button class="ds-button" type="button" data-cancel>${escapeHTML(t("Common.Cancel"))}</button>
      <button class="ds-button ds-button--primary" type="submit">${escapeHTML(t("Menu.Export"))}</button></div></form>`);
    const form = backdrop.querySelector("form");
    const rows = form.querySelector("[data-presets]");
    const update = () => { form.querySelector("[type=submit]").disabled = !form.querySelector(":checked"); };
    const persist = items => {
      try {
        localStorage.setItem(storageKey, JSON.stringify(items));
        custom = items;
        return true;
      } catch (error) {
        this.alert(t("Web.Error.Export %@", error.message));
        return false;
      }
    };
    const addRow = ([key, w, h, q, title], checked) => {
      const row = document.createElement("p");
      const label = title ?? t("ExportPreset." + key);
      const size = w === MAX_SIDE && h === MAX_SIDE ? "" : " " + w + " × " + h;
      row.innerHTML = `<label><input type="checkbox" name="${key}" ${checked ? "checked" : ""}>
        ${escapeHTML(label)} · ${q ? "JPEG " + q + "%" : "PNG"}${size}</label>`;
      if (title) {
        const remove = document.createElement("button");
        remove.type = "button";
        remove.className = "ds-button";
        remove.textContent = t("ExportPreset.Delete");
        remove.setAttribute("aria-label", remove.textContent + " " + title);
        remove.onclick = () => {
          if (!persist(custom.filter(item => item[0] !== key))) return;
          row.remove();
          form.querySelector("[data-new-preset]").focus();
          update();
        };
        row.append(" ", remove);
      }
      rows.append(row);
    };
    for (const preset of [...presets, ...custom]) addRow(preset, selected.includes(preset[0]));
    form.querySelector("[data-new-preset]").onclick = () => this.newExportPreset(preset => {
      if (!persist([...custom, preset])) return false;
      addRow(preset, true);
      update();
      return true;
    });
    form.addEventListener("change", update);
    update();
    form.addEventListener("submit", async (event) => {
      event.preventDefault();
      const picked = [...presets, ...custom].filter(([key]) => form.elements.namedItem(key).checked);
      if (!picked.length || doc !== this.doc || this.saving) return;
      dismissSheet(backdrop);
      try { localStorage.setItem("easel.exports", JSON.stringify(picked.map(([key]) => key))); } catch {}
      this.saving = true;
      this.setBusy(t("Web.Exporting"));
      try {
        const entries = [];
        for (const [key, w, h, q, title] of picked) {
          const scale = Math.min(1, w / info.width, h / info.height);
          const { payload } = await this.engine.call("export", { doc, snapshot: true, scale, format: q ? "jpeg" : "png",
            quality: q / 100, background: q ? "white" : "transparent" });
          const stem = title ? (entries.length + 1) + " - " + title.replace(/[\\/:*?"<>|\x00-\x1f]/g, "-") : key;
          entries.push({ path: stem + (q ? ".jpg" : ".png"), bytes: new Uint8Array(payload) });
        }
        this.setBusy(null);
        await saveFile(zip(entries), name + ".exports.zip", "application/zip");
      } catch (error) {
        if (error.name !== "AbortError") this.alert(t("Web.Error.Export %@", error.message));
      } finally {
        this.saving = false;
        this.setBusy(null);
      }
    });
  }

  scheduleRecovery() {
    clearTimeout(this.recoveryTimer);
    if (!this.edited) return;
    const id = this.recoveryID, doc = this.doc;
    const name = this.name + " (" + t("Web.Recovery") + ").easel.zip";
    this.recoveryTimer = setTimeout(() => {
      this.recovering = (this.recovering ?? Promise.resolve()).then(async () => {
        if (this.doc !== doc || !this.edited) return;
        const { payload } = await this.engine.call("export", { doc, format: "easel", snapshot: true });
        if (await storage.writeCopy(id, payload)) {
          await storage.saveRecord({ id, name, openedAt: Date.now(), kept: true, recovery: true });
        }
      }).catch((error) => console.warn(error));
    }, 1500);
  }

  async save() {
    const doc = this.doc, handle = this.original;
    const directory = handle?.kind === "directory" && /\.easel$/i.test(handle.name);
    const format = directory || /\.easel\.zip$/i.test(handle?.name) ? "easel" : handle?.name.match(/\.(psd|psb)$/i)?.[1].toLowerCase();
    if (!format || this.info.losses.length || (this.info.hasSmartObjects && format !== "easel")) return this.export("easel");
    try {
      if (await handle.requestPermission({ mode: "readwrite" }) !== "granted") return;
      const timestamp = directory ? null : (await handle.getFile()).lastModified;
      if (doc !== this.doc || handle !== this.original) return;
      if (directory ? !this.originalManifest : timestamp !== this.originalTimestamp) return this.export("easel");
      await this.export(format, { handle, directory, manifest: this.originalManifest });
    } catch (error) {
      this.alert(error.message);
    }
  }

  async export(format, options = {}) {
    if (this.doc === null || this.saving) return;
    const kinds = {
      png: ["png", "image/png"], jpeg: ["jpg", "image/jpeg"], psd: ["psd", "image/vnd.adobe.photoshop"], psb: ["psb", "image/vnd.adobe.photoshop"],
      pdf: ["pdf", "application/pdf"], assets: ["assets.zip", "application/zip"], pxd: ["pxd", "application/octet-stream"], svg: ["svg", "image/svg+xml"], easel: ["easel.zip", "application/zip"],
    };
    const [ext, type] = kinds[format];
    const snapshot = format !== "easel" && !options.handle;
    if ((format === "psd" || format === "psb") && this.info.losses.length > 0 && !(await this.showLosses(true))) return;
    this.saving = true;
    this.setBusy(t("Web.Exporting"));
    try {
      const doc = this.doc;
      const parent = options.folder ? await window.showDirectoryPicker({ mode: "readwrite" }) : null;
      const { payload } = await this.engine.call("export", { doc, format: options.directory ? "package" : format, snapshot, quality: options.quality });
      this.setBusy(null);
      if (options.directory) {
        const manifest = await writePackage(options.handle, payload, options.manifest);
        if (this.doc === doc) this.originalManifest = manifest;
        await this.remember(options.handle.name, { bytes: payload, isPackage: true });
      } else if (options.handle) {
        const writable = await options.handle.createWritable();
        await writable.write(payload);
        await writable.close();
        if (this.doc === doc) this.originalTimestamp = (await options.handle.getFile()).lastModified;
      } else if (parent) await savePackage(parent, this.name, payload);
      else if (!(await saveFile(payload, `${this.name}.${ext}`, type))) return;
      if (this.doc !== doc || snapshot) return;
      const { response } = await this.engine.call("saved", { doc });
      if (this.doc === doc) {
        this.info = { ...this.info, ...response };
        if (!this.edited && format === "easel") {
          const id = this.recoveryID;
          clearTimeout(this.recoveryTimer);
          this.recovering = (this.recovering ?? Promise.resolve()).then(() => storage.removeRecord(id));
        }
      }
    } catch (error) {
      if (options.directory && error.name === "InvalidStateError") this.alert(t("Web.Save.Conflict"));
      else if (error.name !== "AbortError") this.alert(error.name === "InvalidModificationError" ? t("Web.Export.Exists") : t("Web.Error.Export %@", error.message));
    } finally {
      this.saving = false;
      this.setBusy(null);
    }
  }

  showExportMenu() {
    const buttons = [...this.root.querySelectorAll('[data-action="export"]')];
    openMenu(this.exportItems(), buttons.find((button) => button.offsetParent) ?? buttons[0]);
  }

  // Phones only: the Layers inspector opens under the canvas from the bottom bar.
  toggleLayers(open = !this.root.classList.contains("is-showing-layers")) {
    this.root.classList.toggle("is-showing-layers", open);
    this.layersToggle.setAttribute("aria-pressed", String(open));
    if (this.doc) this.layout();
  }

  // ------------------------------------------------------------ Canvas

  fitZoom() {
    if (!this.info) return 1;
    const width = this.viewport.clientWidth || this.root.clientWidth - 280;
    const height = this.viewport.clientHeight || this.root.clientHeight - 120;
    const fit = Math.min((width - 64) / this.info.width, (height - 64) / this.info.height);
    return Math.max(0.02, Math.min(1, fit));
  }

  setZoom(zoom, anchor = null) {
    this.setView({ zoom }, anchor);
  }

  /** Turns the view `rotation` radians clockwise, keeping the picture under `anchor` (or the middle) still. */
  setRotation(rotation, anchor = null) {
    this.setView({ rotation }, anchor);
  }

  setView({ zoom = this.zoom, rotation = this.rotation }, anchor = null) {
    if (!this.info) return;
    const viewport = this.viewport;
    const viewRect = viewport.getBoundingClientRect();
    const point = anchor ?? { x: viewport.clientWidth / 2, y: viewport.clientHeight / 2 };
    const before = this.pictureAt(point.x + viewRect.left, point.y + viewRect.top);
    this.zoom = Math.min(32, Math.max(0.02, zoom));
    let turn = Math.atan2(Math.sin(rotation), Math.cos(rotation));
    if (Math.abs(turn) < 1e-4) turn = 0;
    this.rotation = turn;
    this.layout();
    const after = this.screenAt(before);
    viewport.scrollLeft += after.x - viewRect.left - point.x;
    viewport.scrollTop += after.y - viewRect.top - point.y;
  }

  /** Settles a turn that ended near upright, or on its side, square. */
  settleRotation() {
    const quarter = Math.PI / 2;
    const nearest = Math.round(this.rotation / quarter) * quarter;
    if (this.rotation !== nearest && Math.abs(this.rotation - nearest) < (8 * Math.PI) / 180) this.setRotation(nearest);
  }

  fitView() {
    this.rotation = 0;
    this.setZoom(this.fitZoom());
  }

  /** Where a point in the picture is on the screen. */
  screenAt(point) {
    const rect = this.canvas.getBoundingClientRect();
    const dx = (point.x - this.info.width / 2) * this.zoom, dy = (point.y - this.info.height / 2) * this.zoom;
    const cos = Math.cos(this.rotation), sin = Math.sin(this.rotation);
    return { x: rect.left + rect.width / 2 + dx * cos - dy * sin, y: rect.top + rect.height / 2 + dx * sin + dy * cos };
  }

  layout() {
    const { width, height } = this.info;
    const w = width * this.zoom, h = height * this.zoom;
    const cos = Math.abs(Math.cos(this.rotation)), sin = Math.abs(Math.sin(this.rotation));
    // The turned picture's bounds, with room to scroll its edges to the middle when it's larger than the window.
    const bw = w * cos + h * sin, bh = w * sin + h * cos;
    const padX = Math.max(32, (this.viewport.clientWidth - bw) / 2);
    const padY = Math.max(32, (this.viewport.clientHeight - bh) / 2);
    Object.assign(this.stage.style, { width: `${bw + padX * 2}px`, height: `${bh + padY * 2}px` });
    const place = { left: `${padX + (bw - w) / 2}px`, top: `${padY + (bh - h) / 2}px`, width: `${w}px`, height: `${h}px`, transform: this.rotation ? `rotate(${this.rotation}rad)` : "" };
    Object.assign(this.canvas.style, place);
    Object.assign(this.overlay.style, place);
    Object.assign(this.detail.style, place);
    this.scheduleDetail();
    drawGuides(this);
    this.overlay.setAttribute("viewBox", `0 0 ${width} ${height}`);
    this.canvas.classList.toggle("is-pixelated", this.zoom > 2);
    for (const label of this.zoomLabels) label.textContent = t("Web.Zoom %lld", Math.round(this.zoom * 100));
    const degrees = Math.round((this.rotation * 180) / Math.PI);
    this.rotationButton.hidden = degrees === 0 && this.rotation === 0;
    this.rotationLabel.textContent = `${degrees}°`;
  }

  // Safari's pinch and turn on a trackpad. Touches are handled as pointers instead.
  trackpadGesture(event) {
    event.preventDefault();
    if (!this.info || this.tools.pointers.size) return;
    if (event.type === "gesturestart") {
      this.trackpad = { zoom: this.zoom, rotation: this.rotation, turning: false, offset: 0 };
      return;
    }
    const gesture = this.trackpad;
    if (!gesture) return;
    if (event.type === "gestureend") {
      if (gesture.turning) this.settleRotation();
      this.trackpad = null;
      return;
    }
    const twist = (event.rotation * Math.PI) / 180;
    if (!gesture.turning && Math.abs(twist) >= Math.PI / 18) {
      gesture.turning = true;
      gesture.offset = twist;
    }
    const viewRect = this.viewport.getBoundingClientRect();
    this.setView(
      { zoom: gesture.zoom * event.scale, rotation: gesture.turning ? gesture.rotation + twist - gesture.offset : this.rotation },
      { x: event.clientX - viewRect.left, y: event.clientY - viewRect.top },
    );
  }

  wheel(event) {
    if (!event.ctrlKey && !event.metaKey) return;
    event.preventDefault();
    const viewRect = this.viewport.getBoundingClientRect();
    this.setZoom(this.zoom * Math.exp(-event.deltaY * 0.01), { x: event.clientX - viewRect.left, y: event.clientY - viewRect.top });
  }

  /** Brings the canvas up to date with the engine: after a stroke (`onlyActive`), just the layer painted. */
  async render({ onlyActive = false } = {}) {
    if (this.doc === null) return;
    this.scheduleDetail();
    if (this.gpu) return this.refreshParts(onlyActive);
    const token = ++this.renderToken;
    const maxSize = Math.min(Math.max(this.info.width, this.info.height), DISPLAY_LIMIT);
    const { response, payload } = await this.engine.call("render", { doc: this.doc, maxSize });
    if (token !== this.renderToken) return;
    this.canvas.width = response.width;
    this.canvas.height = response.height;
    const context = this.canvas.getContext("2d");
    context.putImageData(new ImageData(new Uint8ClampedArray(payload.buffer, payload.byteOffset, payload.byteLength), response.width, response.height), 0, 0);
  }

  scheduleDetail() {
    clearTimeout(this.detailTimer);
    this.detail.replaceChildren();
    const generation = this.detailGeneration = (this.detailGeneration ?? 0) + 1;
    if (!this.info || Math.max(this.info.width, this.info.height) <= DISPLAY_LIMIT || this.zoom < 1) return;
    this.detailTimer = setTimeout(() => {
      if (!this.tools.pointers.size && !this.pendingEdits && this.doc !== null) {
        this.renderDetail(generation).catch((error) => console.warn(error));
      }
    }, 90);
  }

  async renderDetail(generation) {
    const { left, top, right, bottom } = this.viewport.getBoundingClientRect();
    const corners = [left, right].flatMap((x) => [top, bottom].map((y) => this.pictureAt(x, y)));
    const xs = corners.map((p) => p.x), ys = corners.map((p) => p.y);
    const x0 = Math.max(0, Math.floor(Math.min(...xs))), y0 = Math.max(0, Math.floor(Math.min(...ys)));
    const x1 = Math.min(this.info.width, Math.ceil(Math.max(...xs))), y1 = Math.min(this.info.height, Math.ceil(Math.max(...ys)));
    for (let y = y0; y < y1; y += 1536) {
      for (let x = x0; x < x1; x += 1536) {
        const width = Math.min(1536, x1 - x), height = Math.min(1536, y1 - y);
        const { payload } = await this.engine.call("region", { doc: this.doc, x, y, width, height });
        if (generation !== this.detailGeneration) return;
        const tile = document.createElement("canvas");
        tile.width = width;
        tile.height = height;
        tile.className = this.canvas.className;
        const px = x * this.zoom, py = y * this.zoom;
        Object.assign(tile.style, {
          left: px + "px", top: py + "px", width: width * this.zoom + "px", height: height * this.zoom + "px",
          backgroundPosition: `-${px}px -${py}px`, outline: "none",
        });
        const pixels = new Uint8ClampedArray(payload.buffer, payload.byteOffset, payload.byteLength);
        tile.getContext("2d").putImageData(new ImageData(pixels, width, height), 0, 0);
        this.detail.append(tile);
      }
    }
  }

  async refreshParts(onlyActive) {
    const token = ++this.renderToken;
    const view = this.canvasView;
    const request = { doc: this.doc, layer: this.selected, maxSize: Math.min(DISPLAY_LIMIT, view.maxSize) };
    let answer = await this.engine.call("canvas", onlyActive && view.key ? { ...request, only: "active" } : request);
    if (onlyActive && (!view.fits(answer.response.key) || !answer.response.rendered.length)) {
      answer = await this.engine.call("canvas", request);
    }
    if (token !== this.renderToken) return;
    view.scale = this.info.width / answer.response.width;
    view.setParts(answer.response, answer.payload);
    view.clearOverlay();
  }

  /** A point on the screen as a point in the picture's own pixels. */
  pictureAt(clientX, clientY) {
    const rect = this.canvas.getBoundingClientRect();
    const dx = clientX - rect.left - rect.width / 2, dy = clientY - rect.top - rect.height / 2;
    const cos = Math.cos(this.rotation), sin = Math.sin(this.rotation);
    return {
      x: (dx * cos + dy * sin) / this.zoom + this.info.width / 2,
      y: (-dx * sin + dy * cos) / this.zoom + this.info.height / 2,
    };
  }

  /** The colour shown at a point in the picture, straight alpha, 0–255. */
  colorAt(point) {
    const scale = this.canvas.width / this.info.width;
    const x = Math.floor(point.x * scale), y = Math.floor(point.y * scale);
    if (x < 0 || y < 0 || x >= this.canvas.width || y >= this.canvas.height) return null;
    if (this.gpu) return this.canvasView.colorAt(x, y);
    return [...this.canvas.getContext("2d").getImageData(x, y, 1, 1).data];
  }

  // ------------------------------------------------------------ Layers

  showInfo() {
    const info = this.info;
    this.showSelection();
    drawGuides(this);
    this.scheduleRecovery();
    const number = new Intl.NumberFormat(language);
    this.root.querySelector(".app__status-size").textContent = t("Web.Status.Size %lld %lld", number.format(Math.round(info.width)), number.format(Math.round(info.height)));
    this.root.querySelector(".app__status-layers").textContent = t("Web.Status.Layers %lld", info.rows.filter((row) => row.kind === "layer").length);
    this.subtitle.textContent = this.root.querySelector(".app__status-size").textContent;
    this.root.querySelector(".app__status-losses").hidden = info.losses.length === 0;
    this.panel.render();
  }

  selectedRow() {
    return this.info?.rows.find((row) => row.id === this.selected) ?? null;
  }

  /** Whether painting goes into the picked layer's mask: asked for, or an adjustment layer's, which is all it has. */
  paintsMask() {
    const row = this.selectedRow();
    return Boolean(row?.masked && (this.editingMask || row.type === "adjustment"));
  }

  select(id, { focus = false, mask = false } = {}) {
    const changed = id !== this.selected;
    this.selected = id;
    this.editingMask = mask;
    this.panel.render();
    if (focus) this.panel.list.querySelector('[aria-selected="true"]')?.focus();
    this.tools.changed();
    // The layer painted on is the one the canvas keeps apart.
    if (this.gpu && changed) this.render();
  }


  showUndo() {
    this.toolbar.querySelector('[data-action="undo"]').disabled = !this.info?.canUndo || this.doc === null;
    this.toolbar.querySelector('[data-action="redo"]').disabled = !this.info?.canRedo || this.doc === null;
  }

  /** A change the engine makes to the selected layer's pixels, or Undo or Redo (`all`, as any layer may change). */
  async edit(op, params, { all = false, select = true, payload } = {}) {
    if (this.doc === null) return false;
    this.pendingEdits++;
    try {
      const mask = ["stroke", "fill", "gradient"].includes(op) && this.editingMask ? { mask: true } : {};
      const { response } = await this.engine.call(op, { doc: this.doc, layer: this.selected, ...mask, ...params }, payload);
      const resized = response.width !== this.info.width || response.height !== this.info.height;
      this.info = { ...this.info, ...response };
      if (response.added && select && response.added !== this.selected) {
        this.selected = response.added;
        this.editingMask = false;
      }
      if (resized) {
        this.zoom = this.fitZoom();
        this.layout();
      }
      if (all) this.thumbnails.clear();
      else this.thumbnails.delete(this.selected);
      if (!this.info.rows.some((row) => row.id === this.selected)) this.selected = this.info.rows.find((row) => row.kind === "layer")?.id ?? null;
      if (!this.selectedRow()?.masked) this.editingMask = false;
      this.showInfo();
      this.showUndo();
      this.tools.changed();
      // Strokes drawn meanwhile are still showing; the canvas catches up once the last is painted.
      if (--this.pendingEdits === 0) await this.render({ onlyActive: !all });
      return true;
    } catch (error) {
      if (--this.pendingEdits === 0) await this.render();
      this.alert(error.message);
      return false;
    }
  }

  /** Changes the selection: a shape drawn, a colour picked, all, none or the rest. Not a step Undo takes back. */
  async selectArea(params) {
    if (this.doc === null) return;
    try {
      const { response } = await this.engine.call("select", { doc: this.doc, ...params });
      this.info = { ...this.info, ...response };
      this.showSelection();
    } catch (error) {
      this.alert(error.message);
    }
  }

  showSelection() {
    const path = this.info?.selection;
    this.ants.innerHTML = path
      ? `<path d="${path}" fill-rule="evenodd" class="app__ants-light"/><path d="${path}" fill-rule="evenodd" class="app__ants-dark"/>`
      : "";
  }

  /** What a tool is drawing, as SVG in the picture's pixels, shown over the canvas until it's done. */
  draft(markup = "") {
    this.draftLayer.innerHTML = markup;
  }

  /** Asks for a text layer's words; resolves to them, or null if cancelled. */
  askText(initial = "") {
    return new Promise((resolve) => {
      const backdrop = this.sheet(`
        <form class="ds-sheet" role="dialog" aria-labelledby="text-title">
          <div class="ds-sheet__body">
            <h2 class="ds-sheet__title" id="text-title">${escapeHTML(t("Options.EditText"))}</h2>
            <textarea class="ds-text-input app__text-input" rows="3" aria-labelledby="text-title"></textarea>
          </div>
          <div class="ds-sheet__buttons">
            <button class="ds-button" type="button" data-cancel>${escapeHTML(t("Common.Cancel"))}</button>
            <button class="ds-button ds-button--primary" type="submit">${escapeHTML(t("Common.Done"))}</button>
          </div>
        </form>`);
      const form = backdrop.querySelector("form");
      const input = form.querySelector("textarea");
      input.value = initial;
      let answer = null;
      const observer = new MutationObserver(() => {
        if (backdrop.isConnected) return;
        observer.disconnect();
        resolve(answer);
      });
      observer.observe(this.root, { childList: true });
      form.addEventListener("submit", (event) => {
        event.preventDefault();
        answer = input.value;
        dismissSheet(backdrop);
      });
      input.addEventListener("keydown", (event) => {
        if (event.key === "Enter" && (event.metaKey || event.ctrlKey)) form.requestSubmit();
      });
      input.select();
    });
  }

  generationPanel(expand = false) {
    const doc = this.doc;
    if (doc === null || (!expand && !this.info.selection)) return;
    const host = "http://127.0.0.1:7860";
    const dimension = (key, label) => `<label>${escapeHTML(t(label))}
      <input class="ds-text-input ds-numeric" type="number" name="${key}" min="${this.info[key]}" max="${MAX_SIDE}"
        value="${Math.min(MAX_SIDE, Math.ceil(this.info[key] * 1.25))}" required></label>`;
    const backdrop = this.sheet(`
      <form class="ds-sheet" role="dialog" aria-labelledby="generate-title">
        <div class="ds-sheet__body app__generation">
          <h2 class="ds-sheet__title" id="generate-title">${escapeHTML(t(expand ? "Generate.Expand" : "Generate.Fill"))}</h2>
          <fieldset>
            ${expand ? dimension("width", "ImageSize.Width") + dimension("height", "ImageSize.Height") : ""}
            <label>${escapeHTML(t("Generate.Prompt"))}
              <textarea class="ds-text-input app__text-input" rows="3" required maxlength="1024"></textarea>
            </label>
            <strong>${host}</strong>
            <p class="ds-sheet__message">${escapeHTML(t("Generate.Disclosure"))}</p>
          </fieldset>
          <div role="status"></div>
        </div>
        <div class="ds-sheet__buttons">
          <button class="ds-button" type="button" data-cancel>${escapeHTML(t("Common.Cancel"))}</button>
          <button class="ds-button ds-button--primary" type="submit">${escapeHTML(t("Generate.Start"))}</button>
        </div>
      </form>`);
    const form = backdrop.querySelector("form"), fieldset = form.querySelector("fieldset");
    const status = form.querySelector('[role="status"]'), button = form.querySelector('[type="submit"]');
    const input = form.querySelector("textarea");
    const controller = new AbortController();
    const { signal } = controller;
    form.querySelector("[data-cancel]").addEventListener("click", () => controller.abort());
    const observer = new MutationObserver(() => {
      if (backdrop.isConnected) return;
      observer.disconnect();
      controller.abort();
    });
    observer.observe(this.root, { childList: true });
    input.focus();
    form.onsubmit = async event => {
      event.preventDefault();
      if (button.disabled || signal.aborted || doc !== this.doc) return;
      const size = expand ? { width: form.elements.width.valueAsNumber, height: form.elements.height.valueAsNumber } : {};
      if (!input.value.trim() || (expand && size.width === this.info.width && size.height === this.info.height)) {
        status.textContent = t("Generate.Invalid");
        return;
      }
      fieldset.disabled = button.disabled = true;
      status.textContent = t("Generate.Wait");
      let token;
      try {
        const plan = await this.engine.call("generationRequest", { doc, prompt: input.value, ...size });
        token = plan.response.token;
        if (signal.aborted || doc !== this.doc) return;
        const reply = await fetch(host + "/sdapi/v1/img2img", {
          method: "POST", headers: { "Content-Type": "application/json" }, body: plan.payload,
          credentials: "omit", redirect: "error", referrerPolicy: "no-referrer", cache: "no-store", signal,
        });
        if (!reply.ok || !reply.body) throw new Error();
        const reader = reply.body.getReader(), chunks = [];
        let sizeRead = 0;
        for (;;) {
          const { done, value } = await reader.read();
          if (done) break;
          sizeRead += value.byteLength;
          if (sizeRead > 24 * 1024 * 1024) {
            await reader.cancel();
            throw new Error();
          }
          chunks.push(value);
        }
        const payload = new Uint8Array(await new Blob(chunks).arrayBuffer());
        if (signal.aborted || doc !== this.doc) return;
        const applied = this.edit("generationApply", { token }, { payload, all: true });
        token = null;
        dismissSheet(backdrop);
        await applied;
      } catch {
        if (!signal.aborted) status.textContent = t("Generate.Response");
      } finally {
        if (token) await this.engine.call("generationCancel", { doc, token }).catch(() => {});
        fieldset.disabled = button.disabled = false;
      }
    };
  }

  refinePanel() {
    const doc = this.doc, row = this.selectedRow();
    const controls = [["radius", "Select.Radius", 1, 4], ["feather", "Select.Feather", 0, 0],
      ["contrast", "Adjust.Contrast", 0, 0], ["shift", "LayerFilter.Offset", -100, 0]];
    const canMask = row && !row.masked && !row.locked && !row.groupLocked && row.type !== "group";
    const backdrop = this.sheet(`
      <div class="ds-sheet" role="dialog" aria-labelledby="refine-title">
        <div class="ds-sheet__body app__refine">
          <h2 class="ds-sheet__title" id="refine-title">${escapeHTML(t("Select.RefineEdge"))}</h2>
          <span>${escapeHTML(t("Refine.Brush"))}</span>
          <div class="app__edgeSurface">
            <img alt="${escapeHTML(t("Select.RefineEdge"))}">
            <canvas aria-label="${escapeHTML(t("Refine.Brush"))}"></canvas>
          </div>
          <button class="ds-button" data-unbrush disabled>${escapeHTML(t("Refine.UndoBrush"))}</button>
          <label>${escapeHTML(t("Refine.BrushSize"))}
            <span class="ds-slider"><input type="range" name="brushSize" min="1" max="50" value="10"><output class="ds-numeric">10</output></span>
          </label>
          <select class="ds-text-input" aria-label="${escapeHTML(t("Refine.View"))}">
            ${["Overlay", "Matte", "Black", "White"].map(view => `<option value="${view}">${escapeHTML(t("Refine." + view))}</option>`).join("")}
          </select>
          ${controls.map(([key, label, min, value]) => `
            <label>${escapeHTML(t(label))}
              <span class="ds-slider"><input type="range" name="${key}" min="${min}" max="100" value="${value}"><output class="ds-numeric">${value}</output></span>
            </label>`).join("")}
          ${canMask && row.type === "pixel" ? `<button class="ds-button" data-clean>${escapeHTML(t("Refine.CleanCopy"))}</button>` : ""}
          ${canMask ? `<button class="ds-button" data-mask>${escapeHTML(t("Mask.AddFromSelection"))}</button>` : ""}
        </div>
        <div class="ds-sheet__buttons">
          <button class="ds-button" data-cancel>${escapeHTML(t("Common.Cancel"))}</button>
          <button class="ds-button ds-button--primary" data-apply>${escapeHTML(t("Select.Apply"))}</button>
        </div>
      </div>`);
    const image = backdrop.querySelector("img");
    const brushes = [];
    const surface = backdrop.querySelector("canvas"), undoBrush = backdrop.querySelector("[data-unbrush]");
    const values = () => ({ brushes, ...Object.fromEntries(controls.map(([key]) => [
      key, backdrop.querySelector(`[name="${key}"]`).valueAsNumber / (key === "contrast" ? 100 : 1),
    ])) });
    let timer, generation = 0;
    const preview = () => {
      const ticket = ++generation;
      clearTimeout(timer);
      timer = setTimeout(async () => {
        if (!backdrop.isConnected || doc !== this.doc) return;
        try {
          const { payload } = await this.engine.call("refinePreview", { doc, ...values(), view: backdrop.querySelector("select").value });
          if (!backdrop.isConnected || ticket !== generation) return;
          const url = URL.createObjectURL(new Blob([payload], { type: "image/png" }));
          image.addEventListener("load", () => URL.revokeObjectURL(url), { once: true });
          image.src = url;
        } catch (error) {
          if (backdrop.isConnected && ticket === generation) this.alert(error.message);
        }
      }, 100);
    };
    backdrop.addEventListener("input", ({ target }) => {
      if (target.type === "range") target.nextElementSibling.value = target.value;
      if (target.name !== "brushSize") preview();
    });
    const pen = surface.getContext("2d");
    let pointer = null, samples = [];
    const mark = event => {
      if (!image.naturalWidth) return;
      const box = surface.getBoundingClientRect();
      const scale = Math.min(box.width / image.naturalWidth, box.height / image.naturalHeight);
      const w = image.naturalWidth * scale, h = image.naturalHeight * scale;
      const left = (box.width - w) / 2, top = (box.height - h) / 2;
      const x = (event.clientX - box.left - left) / w, y = (event.clientY - box.top - top) / h;
      if (x < 0 || y < 0 || x > 1 || y > 1) return;
      const r = backdrop.querySelector("[name=brushSize]").valueAsNumber / 200;
      samples.push([x, y, r]);
      pen.clearRect(0, 0, surface.width, surface.height);
      pen.strokeStyle = "rgba(0, 185, 255, 0.55)";
      pen.lineJoin = pen.lineCap = "round";
      pen.lineWidth = Math.min(w, h) * 2 * r;
      pen.beginPath();
      pen.moveTo(left + samples[0][0] * w, top + samples[0][1] * h);
      for (const [u, v] of samples) pen.lineTo(left + u * w, top + v * h);
      pen.stroke();
    };
    surface.onpointerdown = event => {
      if (pointer !== null || event.button !== 0) return;
      surface.width = surface.clientWidth;
      surface.height = surface.clientHeight;
      mark(event);
      if (!samples.length) return;
      pointer = event.pointerId;
      surface.setPointerCapture(pointer);
    };
    surface.onpointermove = event => { if (pointer === event.pointerId) mark(event); };
    surface.onlostpointercapture = surface.onpointercancel = surface.onpointerup = event => {
      if (event.pointerId !== pointer) return;
      pointer = null;
      if (event.type === "pointerup") {
        mark(event);
        brushes.push(samples);
        undoBrush.disabled = false;
        preview();
      }
      samples = [];
      pen.clearRect(0, 0, surface.width, surface.height);
    };
    undoBrush.onclick = () => {
      brushes.pop();
      undoBrush.disabled = !brushes.length;
      preview();
    };
    backdrop.querySelector("[data-apply]").onclick = () => {
      dismissSheet(backdrop);
      if (doc === this.doc) this.selectArea({ shape: "refine", ...values() });
    };
    for (const button of backdrop.querySelectorAll("[data-mask], [data-clean]")) button.onclick = () => {
      dismissSheet(backdrop);
      if (doc === this.doc && row.id === this.selected) {
        this.edit("layers", { action: "refineMask", ...values(), cleanColors: button.hasAttribute("data-clean") }, { all: true });
      }
    };
    preview();
  }

  async channelPanel(mode = "replace", ink = [0, 0, 0, 1]) {
    const doc = this.doc;
    if (doc === null) return;
    try {
      const { response } = await this.engine.call("channelPreviews", { doc });
      if (doc !== this.doc) return;
      const rows = ["red", "green", "blue", "alpha"].map((id, i) => ({
        id, name: t(["Color.Red", "Color.Green", "Color.Blue", "Channels.Alpha"][i]),
      })).concat(this.info.channels);
      const backdrop = this.sheet(`
        <div class="ds-sheet" role="dialog" aria-labelledby="channels-title">
          <div class="ds-sheet__body">
            <h2 class="ds-sheet__title" id="channels-title">${escapeHTML(t("Channels.Title"))}</h2>
            <div class="app__channels">${rows.map(({ name, spot }, i) => `
              <div>
                <button class="ds-button" data-load><img width="56" height="42" alt=""><span>${spot ? "◉ " : ""}${escapeHTML(name)}</span></button>
                ${i < 4 ? "" : `<button class="ds-button" data-rename>${escapeHTML(t("Layers.Rename.Confirm"))}</button>
                <button class="ds-button" data-delete>${escapeHTML(t("Channels.Delete"))}</button>`}
              </div>`).join("")}</div>
            ${this.info.selection ? `<label><input type="checkbox" data-spot> ${escapeHTML(t("Channels.Spot"))}</label>` : ""}
          </div>
          <div class="ds-sheet__buttons">
            <button class="ds-button" data-cancel>${escapeHTML(t("Common.Done"))}</button>
            <button class="ds-button ds-button--primary" data-save ${this.info.selection ? "" : "disabled"}>${escapeHTML(t("Channels.Save"))}</button>
          </div>
        </div>`);
      backdrop.querySelectorAll(".app__channels > div").forEach((row, i) => {
        const { id, name } = rows[i];
        row.querySelector("img").src = "data:image/png;base64," + response.previews[id];
        row.querySelector("[data-load]").onclick = () => {
          dismissSheet(backdrop);
          if (this.doc === doc) this.selectArea({ shape: "channel", id, mode });
        };
        if (i < 4) return;
        row.querySelector("[data-rename]").onclick = async () => {
          const title = await this.askName(name);
          if (!title?.trim() || this.doc !== doc) return;
          dismissSheet(backdrop);
          await this.edit("layers", { action: "renameChannel", id, name: title });
        };
        row.querySelector("[data-delete]").onclick = () => {
          dismissSheet(backdrop);
          if (this.doc === doc) this.edit("layers", { action: "deleteChannel", id });
        };
      });
      backdrop.querySelector("[data-save]").onclick = async () => {
        const name = await this.ask({ title: t("Channels.Save"), placeholder: "α" });
        if (name === null || this.doc !== doc) return;
        dismissSheet(backdrop);
        await this.edit("layers", { action: "saveChannel", name, spot: backdrop.querySelector("[data-spot]")?.checked ? ink : undefined });
      };
    } catch (error) {
      this.alert(error.message);
    }
  }

  /** Asks for a layer's or group's new name; resolves to it, or null if cancelled. */
  askName(initial = "") {
    return this.ask({ title: t("Layers.Rename.Title"), placeholder: t("Layers.Rename.Placeholder"), confirm: t("Layers.Rename.Confirm"), value: initial });
  }

  /** Asks for one line of text, or a number with `type: "number"`; resolves to it, or null if cancelled. */
  ask({ title, message = "", placeholder = "", confirm = t("Common.OK"), value = "", type = "text" }) {
    return new Promise((resolve) => {
      const backdrop = this.sheet(`
        <form class="ds-sheet" role="dialog" aria-labelledby="ask-title">
          <div class="ds-sheet__body">
            <h2 class="ds-sheet__title" id="ask-title">${escapeHTML(title)}</h2>
            ${message ? `<p class="ds-sheet__message">${escapeHTML(message)}</p>` : ""}
            <input class="ds-text-input${type === "number" ? " ds-numeric" : ""}" type="${type}" step="any" aria-labelledby="ask-title" placeholder="${escapeHTML(placeholder)}">
          </div>
          <div class="ds-sheet__buttons">
            <button class="ds-button" type="button" data-cancel>${escapeHTML(t("Common.Cancel"))}</button>
            <button class="ds-button ds-button--primary" type="submit">${escapeHTML(confirm)}</button>
          </div>
        </form>`);
      const form = backdrop.querySelector("form");
      const input = form.querySelector("input");
      input.value = value;
      let answer = null;
      const observer = new MutationObserver(() => {
        if (backdrop.isConnected) return;
        observer.disconnect();
        resolve(answer);
      });
      observer.observe(this.root, { childList: true });
      form.addEventListener("submit", (event) => {
        event.preventDefault();
        answer = input.value;
        dismissSheet(backdrop);
      });
      input.select();
    });
  }

  /** Asks a yes-or-no question; resolves to whether it was confirmed. */
  confirm({ title = null, message, items = [], confirm = null, danger = false }) {
    return new Promise((resolve) => {
      const heading = title === null ? "" : `<h2 class="ds-sheet__title">${escapeHTML(title)}</h2>`;
      const list = items.length === 0 ? "" : `<ul class="app__sheet-list">${items.map((item) => `<li>${escapeHTML(item)}</li>`).join("")}</ul>`;
      const buttons = confirm === null
        ? `<button class="ds-button ds-button--primary" type="button" data-cancel>${escapeHTML(t("Web.Common.OK"))}</button>`
        : `<button class="ds-button" type="button" data-cancel>${escapeHTML(t("Common.Cancel"))}</button>
            <button class="ds-button ${danger ? "ds-button--danger" : "ds-button--primary"}" type="button" data-confirm>${escapeHTML(confirm)}</button>`;
      const backdrop = this.sheet(`
        <div class="ds-sheet ds-alert" role="alertdialog" aria-labelledby="confirm-message">
          <div class="ds-sheet__body">
            <svg class="ds-alert__icon" viewBox="0 0 32 32" aria-hidden="true"><path d="M16 3 30 28H2z"/><path d="M16 11v9M16 23v2" stroke="var(--ds-layer-01)" stroke-width="2.5" stroke-linecap="round"/></svg>
            <div>${heading}<p class="ds-sheet__message" id="confirm-message">${escapeHTML(message)}</p>${list}</div>
          </div>
          <div class="ds-sheet__buttons">
            ${buttons}
          </div>
        </div>`);
      let answer = false;
      const observer = new MutationObserver(() => {
        if (backdrop.isConnected) return;
        observer.disconnect();
        resolve(answer);
      });
      observer.observe(this.root, { childList: true });
      backdrop.querySelector("[data-confirm]")?.addEventListener("click", () => {
        answer = true;
        dismissSheet(backdrop);
      });
      backdrop.querySelector("[data-cancel]").focus();
    });
  }

  /** Lists what a Photoshop export would lose; resolves to whether to export anyway. */
  showLosses(exporting = false) {
    return this.confirm({
      title: t("Web.Losses.Title"), message: t("Web.Losses.Message"), items: this.info.losses,
      confirm: exporting ? t("Web.Losses.Export") : null,
    });
  }

  /** A picture pasted with ⌘V becomes a layer of its own. */
  pasted(event) {
    if (this.doc === null || event.target.closest?.("input, textarea")) return;
    const file = [...(event.clipboardData?.files ?? [])].find((item) => item.type.startsWith("image/"));
    if (!file) return;
    event.preventDefault();
    this.panel.addPicture(file, file.name);
  }

  async update(changes, id = this.selected, { render = true } = {}) {
    if (this.doc === null || !id) return;
    try {
      const { response } = await this.engine.call("update", { doc: this.doc, id, ...changes });
      this.info = { ...this.info, ...response };
      this.showUndo();
      this.showInfo();
      this.tools.changed();
      if (render) await this.render();
    } catch (error) {
      this.alert(error.message);
    }
  }

  // ------------------------------------------------------------ Window

  keyDown(event) {
    if (event.defaultPrevented || this.root.querySelector(".ds-sheet-backdrop")) return;
    const command = isMac ? event.metaKey : event.ctrlKey;
    const typing = event.target.closest?.("input, select, textarea, .ds-sheet");
    if (!command && this.doc !== null && !typing && this.tools.key(event)) return;
    if (!command && (event.key === "Backspace" || event.key === "Delete") && this.info?.selection && !typing) {
      event.preventDefault();
      this.edit("clear", {});
      return;
    }
    if (!command || event.altKey) return;
    const key = event.key.toLowerCase();
    if (this.doc !== null && !typing && ["s", "x", "c"].includes(key)) {
      event.preventDefault();
      if (key === "s") this.save();
      else if (key === "c" || this.info.selection) this.panel.copy(key === "x");
      return;
    }
    if (this.doc !== null && !typing && (key === "a" || key === "d" || (key === "i" && event.shiftKey))) {
      event.preventDefault();
      this.selectArea({ shape: key === "a" && !event.shiftKey ? "all" : key === "i" ? "invert" : "none" });
      return;
    }
    if ((key === "z" || key === "y") && this.doc !== null && !event.target.closest?.("input, select, textarea")) {
      event.preventDefault();
      this.perform(key === "y" || event.shiftKey ? "redo" : "undo");
      return;
    }
    const actions = { o: "open", n: "new", w: "close", "=": "zoomIn", "+": "zoomIn", "-": "zoomOut", 0: "fit", 1: "actual" };
    const action = actions[key];
    if (!action) return;
    if (["close", "zoomIn", "zoomOut", "fit", "actual"].includes(action) && this.doc === null) return;
    event.preventDefault();
    this.perform(action);
  }

  watchDrops() {
    const content = this.root;
    content.addEventListener("dragover", (event) => {
      if (![...(event.dataTransfer?.types ?? [])].includes("Files")) return;
      event.preventDefault();
      event.dataTransfer.dropEffect = "copy";
      this.root.classList.add("is-dropping");
    });
    content.addEventListener("dragleave", (event) => {
      if (!event.relatedTarget || !this.root.contains(event.relatedTarget)) this.root.classList.remove("is-dropping");
    });
    content.addEventListener("drop", async (event) => {
      event.preventDefault();
      this.root.classList.remove("is-dropping");
      try {
        const dropped = await droppedDocument(event.dataTransfer);
        if (!dropped) return;
        if (dropped.file) await this.openFile(dropped.file, { handle: dropped.handle });
        else await this.openPackageBytes(dropped.name, dropped.bytes, null, dropped.directory, dropped.manifest);
      } catch (error) {
        this.alert(error.message);
      }
    });
  }

  /** Files opened with the installed app from the system (manifest file_handlers). */
  watchLaunches() {
    if (!("launchQueue" in window)) return;
    window.launchQueue.setConsumer(async (params) => {
      const handle = params.files?.[0];
      if (!handle) return;
      try {
        await this.openFile(await handle.getFile(), { handle });
      } catch (error) {
        this.alert(t("Web.Error.Open %@ %@", handle.name, error.message));
      }
    });
  }

  setBusy(message) {
    this.busy.hidden = !message;
    this.busy.querySelector(".ds-caption").textContent = message ?? "";
  }

  sheet(html) {
    const backdrop = document.createElement("div");
    backdrop.className = "ds-sheet-backdrop";
    backdrop.innerHTML = html;
    const previous = document.activeElement;
    const dialog = backdrop.querySelector(".ds-sheet");
    dialog.setAttribute("aria-modal", "true");
    dialog.tabIndex = -1;
    this.root.append(backdrop);
    const sync = () => {
      const top = this.root.querySelectorAll(".ds-sheet-backdrop");
      const active = top[top.length - 1];
      for (const child of this.root.children) child.inert = Boolean(active && child !== active);
      if (!backdrop.isConnected) {
        observer.disconnect();
        if (!active || active.contains(previous)) previous?.focus();
      }
    };
    const observer = new MutationObserver(sync);
    observer.observe(this.root, { childList: true });
    sync();
    dialog.focus();
    backdrop.querySelector("[data-cancel]")?.addEventListener("click", () => dismissSheet(backdrop));
    backdrop.addEventListener("keydown", (event) => {
      if (event.key === "Escape") {
        event.preventDefault();
        const cancel = backdrop.querySelector("[data-cancel]");
        if (cancel) cancel.click();
        else dismissSheet(backdrop);
      }
      if (event.key !== "Tab") return;
      const items = [...dialog.querySelectorAll("button, input, select, textarea, a[href], [tabindex]")]
        .filter((item) => item.tabIndex >= 0 && !item.disabled && item.getClientRects().length);
      const index = items.indexOf(document.activeElement);
      if (index < 0 || (event.shiftKey ? index === 0 : index === items.length - 1)) {
        event.preventDefault();
        (items.at(event.shiftKey ? -1 : 0) ?? dialog).focus();
      }
    });
    return backdrop;
  }

  /** Once the engine has trapped nothing more can be done but reload. */
  crashed() {
    if (this.hasCrashed) return;
    this.hasCrashed = true;
    this.setBusy(null);
    for (const sheet of this.root.querySelectorAll(".ds-sheet-backdrop")) sheet.remove();
    const backdrop = this.sheet(`
      <div class="ds-sheet ds-alert" role="alertdialog" aria-labelledby="crash-message">
        <div class="ds-sheet__body">
          <svg class="ds-alert__icon" viewBox="0 0 32 32" aria-hidden="true"><path d="M16 3 30 28H2z"/><path d="M16 11v9M16 23v2" stroke="var(--ds-layer-01)" stroke-width="2.5" stroke-linecap="round"/></svg>
          <div><p class="ds-sheet__message" id="crash-message">${escapeHTML(t("Web.Error.Crashed"))}</p></div>
        </div>
        <div class="ds-sheet__buttons"><button class="ds-button ds-button--primary" type="button" data-reload>${escapeHTML(t("Web.Common.Reload"))}</button></div>
      </div>`);
    const reload = backdrop.querySelector("[data-reload]");
    reload.addEventListener("click", () => location.reload());
    reload.focus();
  }

  alert(message) {
    if (this.hasCrashed) return;
    const backdrop = this.sheet(`
      <div class="ds-sheet ds-alert" role="alertdialog" aria-labelledby="alert-message">
        <div class="ds-sheet__body">
          <svg class="ds-alert__icon" viewBox="0 0 32 32" aria-hidden="true"><path d="M16 3 30 28H2z"/><path d="M16 11v9M16 23v2" stroke="var(--ds-layer-01)" stroke-width="2.5" stroke-linecap="round"/></svg>
          <div><p class="ds-sheet__message" id="alert-message">${escapeHTML(message)}</p></div>
        </div>
        <div class="ds-sheet__buttons"><button class="ds-button ds-button--primary" type="button" data-cancel>${escapeHTML(t("Web.Common.OK"))}</button></div>
      </div>`);
    backdrop.querySelector("[data-cancel]").focus();
  }

  about() {
    const backdrop = this.sheet(`
      <div class="ds-sheet ds-alert app__about" role="alertdialog" aria-labelledby="about-title" aria-describedby="about-message">
        <div class="ds-sheet__body">
          <img class="app__about-icon" src="app/icons/icon.svg" width="48" height="48" alt="" draggable="false">
          <div>
            <h2 class="ds-sheet__title" id="about-title">Easel</h2>
            <p class="ds-caption app__about-version"></p>
            <p class="ds-sheet__message" id="about-message"></p>
            <p class="ds-sheet__message app__about-suite"><a href="https://atelier.ktgk.app" target="_blank" rel="noopener"></a></p>
          </div>
        </div>
        <div class="ds-sheet__buttons">
          <button class="ds-button" type="button" data-source>${escapeHTML(t("Toolbar.SourceCode"))}</button>
          <button class="ds-button ds-button--primary" type="button" data-cancel>${escapeHTML(t("Web.Common.Close"))}</button>
        </div>
      </div>`);
    backdrop.querySelector("#about-message").textContent = t("Web.About.Message");
    backdrop.querySelector(".app__about-version").textContent = t("Web.About.Version", globalThis.EASEL_APP_VERSION ?? "");
    backdrop.querySelector(".app__about-suite a").textContent = t("Web.About.Suite");
    backdrop.querySelector("[data-source]").addEventListener("click", () => window.open(SOURCE_CODE_URL, "_blank", "noopener"));
    backdrop.querySelector("[data-cancel]").focus();
  }

  // ------------------------------------------------------------ Updates

  offerUpdate(download) {
    this.updateButton.classList.add("is-offered");
    this.updateButton.onclick = async () => {
      if (await this.discardChanges()) this.showUpdate(download);
    };
  }

  showUpdate(download) {
    const backdrop = this.sheet(`
      <div class="ds-sheet" role="dialog" aria-labelledby="update-title" aria-describedby="update-message">
        <div class="ds-sheet__body">
          <h2 class="ds-sheet__title" id="update-title">${escapeHTML(t("Web.Update.Title"))}</h2>
          <p class="ds-sheet__message" id="update-message"></p>
          <div class="ds-progress" role="progressbar" aria-labelledby="update-title" aria-valuemin="0" aria-valuemax="100" aria-valuenow="0"><div class="ds-progress__bar"></div></div>
        </div>
        <div class="ds-sheet__buttons">
          <button class="ds-button" type="button" data-cancel>${escapeHTML(t("Common.Cancel"))}</button>
          <button class="ds-button ds-button--primary" type="button" data-retry hidden>${escapeHTML(t("Web.Update.TryAgain"))}</button>
        </div>
      </div>`);
    const message = backdrop.querySelector("#update-message");
    const progress = backdrop.querySelector(".ds-progress");
    const retry = backdrop.querySelector("[data-retry]");
    let open = true;
    backdrop.querySelector("[data-cancel]").addEventListener("click", () => {
      open = false;
    });
    const attempt = async () => {
      message.textContent = t("Web.Update.Downloading");
      retry.hidden = true;
      progress.hidden = false;
      try {
        await download((fraction) => {
          if (!open) return;
          const percent = Math.round(Math.min(Math.max(fraction, 0), 1) * 100);
          progress.style.setProperty("--ds-progress", `${percent}%`);
          progress.setAttribute("aria-valuenow", String(percent));
        });
        if (open) {
          // Already asked about, before the download.
          this.leaving = true;
          location.reload();
        }
      } catch {
        if (!open) return;
        message.textContent = t("Web.Update.Failed");
        progress.hidden = true;
        retry.hidden = false;
      }
    };
    retry.addEventListener("click", attempt);
    attempt();
  }
}
