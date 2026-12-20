import { styleSettings, styleChange, styleValue } from "./inspector.js";
import { t } from "./i18n.js";
import { saveFile } from "./files.js";

export function layerItems(win) {
  if (!win.info) return [];
  const { info, panel } = win;
  const change = (action, params = {}) => panel.layers({ action, ...params });
  const row = win.selectedRow();
  const disabled = row?.kind !== "layer" || row.type === "adjustment" || row.groupLocked;
  return [
    { label: t("Panel.Adjustments.Title"), submenu: panel.addItems()[1].submenu },
    ...["Filters", "Effects", "Looks"].map((name) => ({
      label: t("Panel." + name + ".Title"), disabled, action: () => styles(win, name),
    })),
    { separator: true },
    { label: t("Panel.Comps.Title"), submenu: [
      { label: t("Comps.Add"), action: () => change("capture") },
      ...info.comps.map(({ name, id }) => ({ label: name, action: () => change("applyComp", { id }) })),
    ] },
    { label: t("Panel.Artboards.Title"), submenu: [
      { label: t("Artboards.Add"), action: () => change("board") },
      ...info.boards.map(({ name, id }) => ({ label: name + " (.png)", action: async () => {
        try {
          const { payload } = await win.engine.call("board", { doc: win.doc, id });
          await saveFile(payload, name + ".png", "image/png");
        } catch (error) {
          win.alert(error.message);
        }
      } })),
    ] },
    { label: t("Swatches.Document"), submenu: [
      { label: t("Swatches.Add"), action: () => {
        const color = win.tools.color.slice(1).match(/../g).map((pair) => parseInt(pair, 16) / 255);
        change("swatch", { color: [...color, 1] });
      } },
      ...info.swatches.map((color) => ({ label: color, action: () => {
        win.tools.color = color;
        win.tools.renderOptions();
      } })),
    ] },
  ];
}

async function styles(win, name) {
  const doc = win.doc, layer = win.selected;
  const effects = name === "Effects", looks = name === "Looks";
  try {
    const { response } = await win.engine.call("styles", { doc, layer });
    if (doc !== win.doc || layer !== win.selected) return;
    const title = t("Panel." + name + ".Title");
    const sheet = win.sheet(`<div class="ds-sheet" role="dialog" aria-labelledby="style-title">
      <div class="ds-sheet__body"><h2 class="ds-sheet__title" id="style-title"></h2>
      <div class="app__styles"></div></div>
      <div class="ds-sheet__buttons"><button class="ds-button" data-cancel></button></div></div>`);
    sheet.querySelector("h2").textContent = title;
    sheet.querySelector("[data-cancel]").textContent = t("Common.Done");
    const body = sheet.querySelector(".app__styles");
    const apply = async (params) => {
      const refresh = params.remove || params.kind;
      if (refresh) body.inert = true;
      await win.panel.layers({ action: "style", ...params });
      if (refresh && sheet.isConnected) {
        sheet.remove();
        if (!win.root.querySelector(".ds-sheet-backdrop")) styles(win, name);
      }
    };
    const select = document.createElement("select");
    select.className = "ds-text-input";
    select.setAttribute("aria-label", title);
    select.add(new Option(title + "…", ""));
    for (const kind of effects ? response.effectKinds : looks ? response.looks : response.filterKinds) {
      select.add(new Option(kind.label, kind.id));
    }
    select.onchange = () => select.value && apply({ kind: select.value, effect: effects, look: looks });
    body.append(select);
    for (const [index, item] of (effects ? response.effects : response.filters).entries()) {
      const key = effects ? { effectIndex: index } : { filterIndex: index };
      const row = document.createElement("div");
      const prefix = "style-" + index + "-";
      row.className = "app__layer-settings";
      const title = document.createElement("h3");
      title.className = "ds-heading-compact app__setting-heading";
      title.textContent = item.label;
      row.innerHTML = styleSettings(item, prefix);
      row.prepend(title);
      row.oninput = ({ target }) => {
        if (target.type === "range") target.nextElementSibling.textContent = styleValue(item, target, prefix);
      };
      row.onchange = ({ target }) => apply({ ...key, ...styleChange(item, target, prefix) });
      const remove = document.createElement("button");
      remove.className = "ds-button ds-button--ghost";
      remove.textContent = t("Layers.Delete");
      remove.onclick = () => apply({ ...key, remove: true });
      row.append(remove);
      body.append(row);
    }
    select.focus();
  } catch (error) {
    win.alert(error.message);
  }
}

export function guideItems(win) {
  return [
    { label: t("Canvas.ShowRulers"), checked: win.rulers, action: () => {
      win.rulers = !win.rulers;
      drawGuides(win);
    } },
    ...["vertical", "horizontal"].map((axis) => {
      const label = t(axis === "vertical" ? "Web.Guide.Vertical" : "Web.Guide.Horizontal");
      return { label, action: async () => {
        const size = axis === "vertical" ? win.info.width : win.info.height;
        const value = await win.ask({ title: label, message: "0 – " + size + " px", value: size / 2, type: "number" });
        if (value && +value >= 0 && +value <= size) win.panel.layers({ action: "guide", axis, position: +value });
      } };
    }),
    { label: t("Options.Snap"), checked: win.snap, action: () => { win.snap = !win.snap; } },
    { label: t("Canvas.ClearGuides"), disabled: !win.info?.guides.length, action: () => win.panel.layers({ action: "clearGuides" }) },
  ];
}

export function drawGuides(win) {
  const { width, height, guides } = win.info;
  const lines = guides.map(({ axis, position }) => axis === "vertical" ? `M${position} 0v${height}` : `M0 ${position}h${width}`);
  let marks = "";
  if (win.rulers) {
    const step = 10 ** Math.ceil(Math.log10(40 / win.zoom));
    for (let n = 0; n < Math.max(width, height); n += step) {
      marks += `<text x="${n}" y="${12 / win.zoom}">${n}</text>`;
      if (n) marks += `<text x="0" y="${n}">${n}</text>`;
    }
  }
  win.overlay.querySelector(".app__guides").innerHTML =
    `<path d="${lines.join(" ")}" stroke="deepskyblue" vector-effect="non-scaling-stroke"/>
    <g font-size="${11 / win.zoom}" stroke="white" stroke-width="${2 / win.zoom}" paint-order="stroke" fill="black">${marks}</g>`;
}
