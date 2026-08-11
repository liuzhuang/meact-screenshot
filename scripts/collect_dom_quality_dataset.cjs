#!/usr/bin/env node

const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const { chromium } = require("playwright");
const sharp = require("sharp");

function viewportFor(scale) {
  if (scale === 1) return { width: 2560, height: 1440 };
  if (scale === 2) return { width: 1728, height: 1152 };
  throw new Error(`仅支持原生 1x/2x，当前为 ${scale}`);
}

function clippedRect(rect, viewport) {
  const left = Math.max(0, Math.floor(rect.x));
  const top = Math.max(0, Math.floor(rect.y));
  const right = Math.min(viewport.width, Math.ceil(rect.x + rect.width));
  const bottom = Math.min(viewport.height, Math.ceil(rect.y + rect.height));
  if (right - left < 80 || bottom - top < 40) {
    throw new Error("目标 DOM 在当前视口内没有足够大的可见区域");
  }
  return { x: left, y: top, width: right - left, height: bottom - top };
}

function pixelRect(rect, scale) {
  return Object.fromEntries(
    Object.entries(rect).map(([key, value]) => [key, value * scale]),
  );
}

function clippedBottom(rect, overlayTop) {
  if (overlayTop === undefined || overlayTop <= rect.y || overlayTop >= rect.y + rect.height) return rect;
  return { ...rect, height: overlayTop - rect.y };
}

async function visibleSemanticBox(locators, fallback) {
  const boxes = [];
  for (const locator of locators) {
    const box = await locator.evaluate((root) => {
      const elements = [
        ...(root.matches("h1,h2,h3,p,pre,li,dt,dd,table,figure,blockquote,img,video,canvas,svg") ? [root] : []),
        ...root.querySelectorAll("h1,h2,h3,p,pre,li,dt,dd,table,figure,blockquote,img,video,canvas,svg"),
      ];
      const rects = elements
        .filter((element) => {
          const style = getComputedStyle(element);
          const rect = element.getBoundingClientRect();
          return style.display !== "none"
            && style.visibility !== "hidden"
            && Number(style.opacity) !== 0
            && rect.width >= 40
            && rect.height >= 8
            && rect.right > 0
            && rect.bottom > 0
            && rect.left < innerWidth
            && rect.top < innerHeight;
        })
        .map((element) => element.getBoundingClientRect());
      if (!rects.length) return undefined;
      const left = Math.min(...rects.map((rect) => rect.left));
      const top = Math.min(...rects.map((rect) => rect.top));
      const right = Math.max(...rects.map((rect) => rect.right));
      const bottom = Math.max(...rects.map((rect) => rect.bottom));
      return { x: left, y: top, width: right - left, height: bottom - top };
    });
    if (box) boxes.push(box);
  }
  if (!boxes.length) return fallback;
  const left = Math.min(...boxes.map((box) => box.x));
  const top = Math.min(...boxes.map((box) => box.y));
  const right = Math.max(...boxes.map((box) => box.x + box.width));
  const bottom = Math.max(...boxes.map((box) => box.y + box.height));
  return { x: left, y: top, width: right - left, height: bottom - top };
}

function offsets(truthHeight, frameHeight, step) {
  assert(frameHeight > step && step > 0);
  assert(truthHeight > frameHeight);
  const result = [0];
  while (result.at(-1) + frameHeight < truthHeight) {
    result.push(Math.min(result.at(-1) + step, truthHeight - frameHeight));
  }
  return result;
}

function ensureEmptyDirectory(directory) {
  if (fs.existsSync(directory) && fs.readdirSync(directory).length) {
    throw new Error(`输出目录必须不存在或为空：${directory}`);
  }
  fs.mkdirSync(directory, { recursive: true });
}

function writeJSON(filename, value) {
  fs.mkdirSync(path.dirname(filename), { recursive: true });
  fs.writeFileSync(filename, `${JSON.stringify(value, null, 2)}\n`);
}

async function openPage(browser, entry) {
  const viewport = viewportFor(entry.scale);
  const context = await browser.newContext({
    viewport,
    deviceScaleFactor: entry.scale,
    colorScheme: "light",
    locale: "en-US",
  });
  const page = await context.newPage();
  await page.emulateMedia({ reducedMotion: "reduce" });
  let lastError;
  for (let attempt = 0; attempt < 3; attempt += 1) {
    try {
      await page.goto(entry.url, { waitUntil: "domcontentloaded", timeout: 45_000 });
      lastError = undefined;
      break;
    } catch (error) {
      lastError = error;
      await page.waitForTimeout(500);
    }
  }
  if (lastError) {
    await context.close();
    throw lastError;
  }
  await page.addStyleTag({
    content: "*,*::before,*::after{animation:none!important;transition:none!important;caret-color:transparent!important}",
  });
  await page.waitForTimeout(1_000);
  const selectors = entry.selectors ?? [entry.selector];
  const locators = selectors.map((selector, index) =>
    page.locator(selector).nth(entry.selectorIndexes?.[index] ?? entry.selectorIndex ?? 0));
  const boxes = [];
  for (const [index, locator] of locators.entries()) {
    if (!(await locator.count())) {
      await context.close();
      throw new Error(`${entry.id} 找不到 DOM 真值选择器：${selectors[index]}`);
    }
    const box = await locator.boundingBox();
    if (!box) {
      await context.close();
      throw new Error(`${entry.id} 的 DOM 真值不可见：${selectors[index]}`);
    }
    boxes.push(box);
  }
  const left = Math.min(...boxes.map((box) => box.x));
  const top = Math.min(...boxes.map((box) => box.y));
  const right = Math.max(...boxes.map((box) => box.x + box.width));
  const bottom = Math.max(...boxes.map((box) => box.y + box.height));
  const box = { x: left, y: top, width: right - left, height: bottom - top };
  const locator = entry.anchorSelector
    ? page.locator(entry.anchorSelector).first()
    : locators.at(-1);
  return { context, page, locator, locators, box, viewport };
}

async function anchorInside(locator, target, scale) {
  const point = await locator.evaluate((root, targetRect) => {
    const desiredY = targetRect.y + targetRect.height * 0.38;
    const descendants = [
      ...(root.matches("h1,h2,h3,p,pre,li,dt,dd") ? [root] : []),
      ...root.querySelectorAll("h1,h2,h3,p,pre,li,dt,dd"),
    ]
      .map((element) => element.getBoundingClientRect())
      .filter((rect) =>
        rect.width >= 40
          && rect.height >= 8
          && rect.left < targetRect.x + targetRect.width
          && rect.right > targetRect.x
          && rect.top < targetRect.y + targetRect.height
          && rect.bottom > targetRect.y
      )
      .sort((a, b) => Math.abs(a.top + a.height / 2 - desiredY) - Math.abs(b.top + b.height / 2 - desiredY));
    const rect = descendants[0];
    if (!rect) {
      return { x: targetRect.x + targetRect.width / 2, y: desiredY };
    }
    return {
      x: Math.max(targetRect.x + 1, Math.min(targetRect.x + targetRect.width - 1, rect.left + rect.width / 2)),
      y: Math.max(targetRect.y + 1, Math.min(targetRect.y + targetRect.height - 1, rect.top + rect.height / 2)),
    };
  }, target);
  return { x: Math.round(point.x * scale), y: Math.round(point.y * scale) };
}

function anchorOutside(target, viewport, scale) {
  const candidates = [
    { room: target.x, point: { x: target.x / 2, y: target.y + target.height / 2 } },
    {
      room: viewport.width - target.x - target.width,
      point: { x: target.x + target.width + (viewport.width - target.x - target.width) / 2, y: target.y + target.height / 2 },
    },
    { room: target.y, point: { x: target.x + target.width / 2, y: target.y / 2 } },
  ].filter(({ room }) => room >= 40);
  if (!candidates.length) throw new Error("负例页面在目标区域外没有可点击空间");
  const point = candidates.sort((a, b) => b.room - a.room)[0].point;
  return { x: Math.round(point.x * scale), y: Math.round(point.y * scale) };
}

async function collectAuto(browser, root, entry, negative) {
  const { context, page, locator, locators, box, viewport } = await openPage(browser, entry);
  try {
    const bottomOverlayTop = await page.evaluate(() => {
      const candidates = [...document.querySelectorAll("body *")]
        .filter((element) => {
          const style = getComputedStyle(element);
          const rect = element.getBoundingClientRect();
          return style.position === "fixed"
            && style.visibility !== "hidden"
            && Number(style.opacity) !== 0
            && rect.width >= innerWidth * 0.5
            && rect.height >= 8
            && rect.bottom >= innerHeight - 2;
        })
        .map((element) => element.getBoundingClientRect().top);
      return candidates.length ? Math.min(...candidates) : undefined;
    });
    const semanticBox = negative ? box : await visibleSemanticBox(locators, box);
    const target = clippedBottom(clippedRect(semanticBox, viewport), bottomOverlayTop);
    const directory = negative
      ? path.join(root, "validation", "auto-region", entry.id)
      : path.join(root, "validation", "main-display", `${entry.scale}x`, "auto-region", entry.id);
    fs.mkdirSync(directory, { recursive: true });
    await page.screenshot({
      path: path.join(directory, "source.png"),
      animations: "disabled",
      timeout: 60_000,
    });
    return negative
      ? {
          id: entry.id,
          split: "validation",
          backingScaleFactor: entry.scale,
          anchor: anchorOutside(target, viewport, entry.scale),
        }
      : {
          id: entry.id,
          split: "validation",
          backingScaleFactor: entry.scale,
          expectedRect: pixelRect(target, entry.scale),
          anchor: await anchorInside(locator, target, entry.scale),
        };
  } finally {
    await context.close();
  }
}

async function collectScroll(browser, root, entry) {
  const { context, page, box, viewport } = await openPage(browser, entry);
  try {
    const left = Math.max(0, Math.floor(box.x));
    const right = Math.min(viewport.width, Math.ceil(box.x + box.width));
    const top = Math.max(0, Math.floor(box.y));
    const availableHeight = Math.floor(box.y + box.height - top);
    const frameHeight = Math.floor((entry.frameHeight ?? (entry.scale === 1 ? 900 : 1400)) / entry.scale);
    const step = Math.floor((entry.step ?? (entry.scale === 1 ? 650 : 1000)) / entry.scale);
    const truthHeight = Math.min(
      availableHeight,
      Math.floor((entry.maxHeight ?? (entry.scale === 1 ? 12_000 : 13_000)) / entry.scale),
    );
    const frameOffsets = offsets(truthHeight, frameHeight, step);
    const directory = path.join(
      root,
      "validation",
      "main-display",
      `${entry.scale}x`,
      "scroll-capture",
      entry.id,
    );
    const framesDirectory = path.join(directory, "frames");
    fs.mkdirSync(framesDirectory, { recursive: true });
    await page.evaluate(() => {
      document.documentElement.style.scrollBehavior = "auto";
      for (const element of document.querySelectorAll("body *")) {
        const position = getComputedStyle(element).position;
        if (position === "fixed" || position === "sticky") element.style.visibility = "hidden";
      }
    });
    const frameBuffers = [];
    for (const [index, offset] of frameOffsets.entries()) {
      const desiredTop = top + offset;
      const actualTop = await page.evaluate((scrollTop) => {
        scrollTo(0, scrollTop);
        return scrollY;
      }, desiredTop);
      await page.waitForTimeout(80);
      const viewportBuffer = await page.screenshot({ animations: "disabled", timeout: 60_000 });
      const buffer = await sharp(viewportBuffer)
        .extract({
          left: left * entry.scale,
          top: Math.round((desiredTop - actualTop) * entry.scale),
          width: (right - left) * entry.scale,
          height: frameHeight * entry.scale,
        })
        .png()
        .toBuffer();
      frameBuffers.push(buffer);
      fs.writeFileSync(
        path.join(framesDirectory, `frame_${String(index).padStart(3, "0")}.png`),
        buffer,
      );
    }
    const pixelOffsets = frameOffsets.map((value) => value * entry.scale);
    const physicalOffsets = pixelOffsets.map((value, index) => index ? value - pixelOffsets[index - 1] : 0);
    const frameSize = { width: (right - left) * entry.scale, height: frameHeight * entry.scale };
    const truthSize = { width: frameSize.width, height: truthHeight * entry.scale };
    await sharp({
      create: {
        width: truthSize.width,
        height: truthSize.height,
        channels: 4,
        background: "#ffffff",
      },
    })
      .composite(frameBuffers.map((input, index) => ({
        input,
        left: 0,
        top: pixelOffsets[index],
      })))
      .png()
      .toFile(path.join(directory, "truth.png"));
    writeJSON(path.join(directory, "capture.json"), {
      createdAt: new Date().toISOString(),
      directoryName: entry.id,
      frameCount: frameOffsets.length,
      resultFilename: "result.png",
      scale: entry.scale,
    });
    writeJSON(path.join(directory, "manifest.json"), frameOffsets.map((value, index) => ({
      index,
      filename: `frame_${String(index).padStart(3, "0")}.png`,
      offset: value * entry.scale,
      physicalOffset: physicalOffsets[index],
      allowsOffsetStabilization: true,
      ...frameSize,
    })));
    return {
      id: entry.id,
      split: "validation",
      backingScaleFactor: entry.scale,
      frameSize,
      truthSize,
      frameOffsets: pixelOffsets,
      physicalOffsets,
    };
  } finally {
    await context.close();
  }
}

async function collect(configPath, outputPath) {
  const config = JSON.parse(fs.readFileSync(configPath, "utf8"));
  ensureEmptyDirectory(outputPath);
  const browser = await chromium.launch({ headless: true });
  try {
    const mainDisplayAutoRegion = [];
    for (const entry of config.autoRegion) {
      console.error(`auto ${entry.id}`);
      mainDisplayAutoRegion.push(await collectAuto(browser, outputPath, entry, false));
    }
    const autoRegionNegative = [];
    for (const entry of config.autoRegionNegative) {
      console.error(`negative ${entry.id}`);
      autoRegionNegative.push(await collectAuto(browser, outputPath, entry, true));
    }
    const mainDisplayScrollCapture = [];
    for (const entry of config.scrollCapture) {
      console.error(`scroll ${entry.id}`);
      mainDisplayScrollCapture.push(await collectScroll(browser, outputPath, entry));
    }
    writeJSON(path.join(outputPath, "manifest.json"), {
      defaultBackingScaleFactor: 1,
      autoRegion: [],
      autoRegionNegative,
      mainDisplayAutoRegion,
      scrollCapture: [],
      mainDisplayScrollCapture,
    });
    writeJSON(path.join(outputPath, "sources.json"), config);
  } finally {
    await browser.close();
  }
}

function selfCheck() {
  assert.deepEqual(clippedRect({ x: -5.2, y: 10.4, width: 100.3, height: 80.2 }, { width: 90, height: 100 }), {
    x: 0, y: 10, width: 90, height: 81,
  });
  assert.deepEqual(offsets(2_200, 900, 650), [0, 650, 1_300]);
  assert.deepEqual(pixelRect({ x: 2, y: 3, width: 4, height: 5 }, 2), {
    x: 4, y: 6, width: 8, height: 10,
  });
  assert.deepEqual(clippedBottom({ x: 2, y: 10, width: 80, height: 90 }, 80), {
    x: 2, y: 10, width: 80, height: 70,
  });
  console.log("collect_dom_quality_dataset self-check passed");
}

if (process.argv[2] === "--self-check") {
  selfCheck();
} else if (process.argv.length === 4) {
  collect(path.resolve(process.argv[2]), path.resolve(process.argv[3])).catch((error) => {
    console.error(error.stack || error);
    process.exitCode = 1;
  });
} else {
  console.error("用法: collect_dom_quality_dataset.cjs <config.json> <output-dir> | --self-check");
  process.exitCode = 2;
}
