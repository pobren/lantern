// Makes the coloured app icons for the colour themes (1.6) from icon-ios.svg: every blue in the icon moves to the
// theme's hue (graphite takes the colour out) and the gold ring stays gold. Renders 1024 px PNGs with Playwright.
// Run from the repo root: node design/theme_icons.cjs
const fs = require("fs"), path = require("path");
const { chromium } = require("playwright");
const THEMES = { Indigo: [245, 1], Teal: [183, 0.9], Green: [148, 0.85], Orange: [22, 1],
                 Rose: [340, 0.9], Purple: [275, 0.95], Graphite: [220, 0.12] };
const root = path.resolve(__dirname, "..");
const src = fs.readFileSync(path.join(root, "design", "icon-ios.svg"), "utf8");

function hsl(r, g, b) {
  const max = Math.max(r, g, b), min = Math.min(r, g, b), l = (max + min) / 2;
  if (max === min) return [0, 0, l];
  const d = max - min, s = l > 0.5 ? d / (2 - max - min) : d / (max + min);
  let h = max === r ? (g - b) / d + (g < b ? 6 : 0) : max === g ? (b - r) / d + 2 : (r - g) / d + 4;
  return [h * 60, s, l];
}
function rgb(h, s, l) {
  const k = n => (n + h / 30) % 12, a = s * Math.min(l, 1 - l);
  const f = n => l - a * Math.max(-1, Math.min(k(n) - 3, Math.min(9 - k(n), 1)));
  return [f(0), f(8), f(4)];
}
function shift(hex, hue, sat) {
  const [h, s, l] = hsl(...[1, 3, 5].map(i => parseInt(hex.slice(i, i + 2), 16) / 255));
  if (h < 195 || h > 255 || s < 0.15) return hex;
  return "#" + rgb(hue, Math.min(1, s * sat), l).map(v => Math.round(v * 255).toString(16).padStart(2, "0")).join("");
}

(async () => {
  const browser = await chromium.launch();
  const page = await browser.newPage({ viewport: { width: 1024, height: 1024 } });
  for (const [name, [hue, sat]] of Object.entries(THEMES)) {
    const svg = src.replace(/#[0-9a-fA-F]{6}/g, m => shift(m, hue, sat));
    await page.setContent(`<html><body style="margin:0">${svg}</body></html>`);
    const out = path.join(root, "apps", "Lantern", "Assets.xcassets", `AppIcon-${name}.appiconset`);
    fs.mkdirSync(out, { recursive: true });
    await page.locator("svg").screenshot({ path: path.join(out, "ios-1024.png") });
    fs.writeFileSync(path.join(out, "Contents.json"), JSON.stringify({ images: [{ filename: "ios-1024.png", idiom: "universal", platform: "ios", size: "1024x1024" }], info: { author: "xcode", version: 1 } }, null, 2) + "\n");
    console.log("made", name);
  }
  await browser.close();
})();
