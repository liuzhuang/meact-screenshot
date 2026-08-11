import assert from "node:assert/strict";
import { access, readFile } from "node:fs/promises";
import { dirname, resolve } from "node:path";
import { fileURLToPath } from "node:url";

const repoRoot = resolve(dirname(fileURLToPath(import.meta.url)), "..");
const websiteRoot = resolve(repoRoot, "website");
const [html, css, installGuide, readme, releaseWorkflow] = await Promise.all([
  readFile(resolve(websiteRoot, "index.html"), "utf8"),
  readFile(resolve(websiteRoot, "styles.css"), "utf8"),
  readFile(resolve(websiteRoot, "doc/install.md"), "utf8"),
  readFile(resolve(repoRoot, "README.md"), "utf8"),
  readFile(resolve(repoRoot, ".github/workflows/release.yml"), "utf8"),
]);

const scripts = [...html.matchAll(/<script>([\s\S]*?)<\/script>/g)];
assert.equal(scripts.length, 2, "expected the theme bootstrap and page script");
scripts.forEach(([, source]) => new Function(source));

const storage = new Map();
const listeners = {};
const themeToggle = {
  attributes: {},
  addEventListener(type, listener) {
    listeners[type] = listener;
  },
  setAttribute(name, value) {
    this.attributes[name] = value;
  },
};
const themeColor = {};
const documentElement = { dataset: {} };
const systemTheme = {
  matches: true,
  addEventListener(type, listener) {
    listeners[`system-${type}`] = listener;
  },
};
const documentMock = {
  documentElement,
  querySelector(selector) {
    if (selector === "[data-theme-toggle]") return themeToggle;
    if (selector === 'meta[name="theme-color"]') return themeColor;
    return null;
  },
};
const storageMock = {
  getItem(key) {
    return storage.get(key) ?? null;
  },
  setItem(key, value) {
    storage.set(key, value);
  },
  removeItem(key) {
    storage.delete(key);
  },
};

new Function("document", "window", "localStorage", scripts[1][1])(
  documentMock,
  { matchMedia: () => systemTheme },
  storageMock,
);
assert.equal(themeColor.content, "#000000");
assert.equal(themeToggle.attributes["data-theme-icon"], "dark");
assert.equal(themeToggle.attributes["aria-label"], "切换到浅色主题");
systemTheme.matches = false;
listeners["system-change"]();
assert.equal("theme" in documentElement.dataset, false);
assert.equal(storage.has("meactshotnote-theme"), false);
assert.equal(themeColor.content, "#ffffff");
listeners.click();
assert.equal(documentElement.dataset.theme, "dark");
assert.equal(storage.get("meactshotnote-theme"), "dark");
assert.equal(themeToggle.attributes["aria-label"], "切换到浅色主题");
listeners.click();
assert.equal(documentElement.dataset.theme, "light");
assert.equal(storage.get("meactshotnote-theme"), "light");
assert.equal(themeToggle.attributes["aria-label"], "切换到深色主题");

assert.match(html, /data-theme-toggle/);
assert.doesNotMatch(html, /data-theme-select/);
assert.match(css, /:root\[data-theme="dark"\]/);
assert.match(css, /prefers-color-scheme: dark/);
assert.match(css, /@media \(max-width: 734px\)/);
assert.doesNotMatch(css, /#f4f4f1|#e9eae6|#b74627|#0071e3|#2997ff/i);
assert.doesNotMatch(html, /真实使用示例/);
assert.match(html, /Core ML · 本机推理/);
assert.match(html, /class="section model-section viewport-section"/);
assert.doesNotMatch(html, /class="model-proof"/);

const releasePage =
  "https://github.com/liuzhuang/meact-screenshot/releases/latest";
const latestDmg = `${releasePage}/download/MeactShotNote.dmg`;
const latestChecksum = `${latestDmg}.sha256`;
assert.ok(html.includes(releasePage));
assert.ok(readme.includes(releasePage));
assert.ok(installGuide.includes(releasePage));
assert.ok(installGuide.includes(latestDmg));
assert.ok(installGuide.includes(latestChecksum));
assert.doesNotMatch(
  `${html}\n${installGuide}`,
  /首个公开安装包正在准备中|尚未发布|没有可公开下载的 DMG/,
);

for (const phrase of [
  "Apple Developer ID",
  "ad-hoc",
  "未经过 Apple 公证",
  "右键",
  "仍要打开",
  "屏幕与系统音频录制",
  "重新启动",
]) {
  assert.ok(installGuide.includes(phrase), `missing install guidance: ${phrase}`);
}

assert.match(releaseWorkflow, /--auto-region-logs off/);
assert.match(releaseWorkflow, /hdiutil verify/);
assert.match(releaseWorkflow, /shasum -a 256 -c/);
assert.match(releaseWorkflow, /--verify-tag/);

const examples = [...html.matchAll(/data-src="([^"]+)"/g)].map(
  ([, source]) => source,
);
assert.equal(examples.length, 5);
await Promise.all(
  examples.map((source) => access(resolve(websiteRoot, source))),
);

console.log(
  "website check passed: themes, responsive CSS, scripts, examples, and release guidance",
);
