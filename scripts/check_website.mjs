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
const copyListeners = {};
const themeToggle = {
  attributes: {},
  addEventListener(type, listener) {
    listeners[type] = listener;
  },
  setAttribute(name, value) {
    this.attributes[name] = value;
  },
};
const copyInstallLink = {
  href: "https://meact-screenshot.vercel.app/doc/install.md",
  addEventListener(type, listener) {
    copyListeners[type] = listener;
  },
};
const copyInstallStatus = { textContent: "" };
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
    if (selector === "[data-copy-install]") return copyInstallLink;
    if (selector === "[data-copy-status]") return copyInstallStatus;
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
const clipboardWrites = [];
let rejectClipboardWrite = false;
let fallbackLocation;
const windowMock = {
  matchMedia: () => systemTheme,
  navigator: {
    clipboard: {
      async writeText(value) {
        if (rejectClipboardWrite) throw new Error("clipboard unavailable");
        clipboardWrites.push(value);
      },
    },
  },
  location: {
    assign(value) {
      fallbackLocation = value;
    },
  },
};

new Function("document", "window", "localStorage", scripts[1][1])(
  documentMock,
  windowMock,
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

let copyPrevented = false;
await copyListeners.click({
  preventDefault() {
    copyPrevented = true;
  },
});
assert.equal(copyPrevented, true);
assert.equal(clipboardWrites.length, 1);
assert.equal(
  copyInstallStatus.textContent,
  "安装说明已复制，可以粘贴给你的 Agent。",
);

const copiedInstallPrompt = clipboardWrites[0];
for (const phrase of [
  "https://meact-screenshot.vercel.app/doc/install.md",
  "MeactShotNote.dmg",
  "MeactShotNote.dmg.sha256",
  "shasum -a 256 -c",
  "Apple Silicon",
  "macOS 26.2",
  "Apple Developer ID",
  "ad-hoc",
  "未经过 Apple 公证",
  "仍要打开",
  "不要关闭 Gatekeeper",
  "不要移除 quarantine",
  "屏幕与系统音频录制",
  "必须由我手动授予",
  "重新启动应用",
  "执行前先向我说明并征得确认",
]) {
  assert.ok(copiedInstallPrompt.includes(phrase), `missing Agent prompt: ${phrase}`);
}
assert.doesNotMatch(
  copiedInstallPrompt,
  /xattr\s+-|spctl\s+--master-disable|sudo\s+spctl/,
);

rejectClipboardWrite = true;
await copyListeners.click({ preventDefault() {} });
assert.equal(
  copyInstallStatus.textContent,
  "复制失败，正在打开完整安装说明。",
);
assert.equal(fallbackLocation, copyInstallLink.href);

assert.match(html, /data-theme-toggle/);
assert.match(html, /data-copy-install/);
assert.match(html, /data-copy-status/);
assert.doesNotMatch(html, /data-theme-select/);
assert.ok(
  html.includes('href="https://github.com/liuzhuang/meact-screenshot"'),
);
assert.ok(html.includes('aria-label="在 GitHub 查看 meact-screenshot 源码"'));
assert.match(html, /class="github-icon"/);
assert.match(css, /:root\[data-theme="dark"\]/);
assert.match(css, /prefers-color-scheme: dark/);
assert.match(css, /@media \(max-width: 734px\)/);
assert.match(css, /\.header-icon-link/);
assert.match(css, /\.hero-actions/);
assert.match(css, /\.button-secondary/);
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
  "website check passed: themes, responsive CSS, GitHub link, Agent install copy, examples, and release guidance",
);
