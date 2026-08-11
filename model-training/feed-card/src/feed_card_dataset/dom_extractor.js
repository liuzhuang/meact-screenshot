// Extract visible social-feed card geometry from the active browser page.
(() => {
  const selectors = {
    "x.com": 'article[data-testid="tweet"]',
    "twitter.com": 'article[data-testid="tweet"]',
    "weibo.com": "main article",
    "www.weibo.com": "main article",
    "zhihu.com": ".TopstoryItem:not(.TopstoryItem--advertCard):has(.ContentItem), .QuestionAnswer-content:has(.AnswerItem), .List-item:has(.AnswerItem)",
    "www.zhihu.com": ".TopstoryItem:not(.TopstoryItem--advertCard):has(.ContentItem), .QuestionAnswer-content:has(.AnswerItem), .List-item:has(.AnswerItem)",
    "reddit.com": 'shreddit-post[id^="t3_"], shreddit-ad-post',
    "www.reddit.com": 'shreddit-post[id^="t3_"], shreddit-ad-post',
    "producthunt.com": 'main [data-test^="product:"]',
    "www.producthunt.com": 'main [data-test^="product:"]',
  };

  const hostname = location.hostname.toLowerCase();
  const selector = selectors[hostname] || null;
  const failure = (code, message) =>
    JSON.stringify({
      ok: false,
      error: {
        code,
        message,
        url: location.href,
        readyState: document.readyState,
        selector,
      },
    });

  if (!selector) return failure("UNSUPPORTED_HOST", `未配置选择器: ${hostname}`);
  const dpr = window.devicePixelRatio;
  const vw = window.innerWidth;
  const vh = window.innerHeight;
  const rawCards = [...document.querySelectorAll(selector)]
    .map((element) => ({ element, rect: element.getBoundingClientRect() }))
    .filter(
      ({ rect }) =>
        rect.width > 0 &&
        rect.height > 0 &&
        rect.bottom > 0 &&
        rect.top < vh &&
        rect.right > 0 &&
        rect.left < vw,
    );
  if (!rawCards.length) {
    return failure("NO_VISIBLE_CARDS", `选择器未匹配可见卡片: ${selector}`);
  }
  let themeBackground = null;
  // 页面根背景代表最终主题；卡片祖先可能只是深色加载框或局部组件背景。
  for (const themeNode of [document.body, document.documentElement]) {
    if (!themeNode) continue;
    const background = getComputedStyle(themeNode).backgroundColor;
    const channels = background.match(
      /^rgba?\(([\d.]+),\s*([\d.]+),\s*([\d.]+)(?:,\s*([\d.]+))?\)$/,
    );
    if (channels && (channels[4] === undefined || Number(channels[4]) >= 0.999)) {
      themeBackground = channels.slice(1, 4).map(Number);
      break;
    }
  }
  if (!themeBackground) {
    return failure("THEME_BACKGROUND_NOT_FOUND", "无法识别页面实际背景色");
  }
  const theme =
    0.2126 * themeBackground[0] +
      0.7152 * themeBackground[1] +
      0.0722 * themeBackground[2] <
    128
      ? "dark"
      : "light";
  const occluders = [...document.querySelectorAll("body *")]
    .map((element) => {
      const style = getComputedStyle(element);
      const rect = element.getBoundingClientRect();
      return {
        element,
        position: style.position,
        visible:
          style.display !== "none" &&
          style.visibility !== "hidden" &&
          Number(style.opacity) !== 0,
        rect,
      };
    })
    .filter(
      ({ position, visible, rect }) =>
        visible &&
        (position === "fixed" || position === "sticky") &&
        rect.bottom > 0 &&
        rect.top < vh &&
        rect.width > 0 &&
        rect.height > 0 &&
        rect.right > 0 &&
        rect.left < vw,
    );
  const cards = rawCards
    .map(({ element, rect }) => {
      const overlappingOccluders = occluders.filter(({ element: overlay, rect: occluder }) => {
        if (element.contains(overlay)) return false;
        const overlap =
          Math.min(rect.right, occluder.right) -
          Math.max(rect.left, occluder.left);
        if (overlap < rect.width * 0.8) return false;
        const y = Math.max(
          0,
          Math.min(
            vh - 1,
            (Math.max(rect.top, occluder.top) +
              Math.min(rect.bottom, occluder.bottom)) /
              2,
          ),
        );
        const x = Math.max(
          0,
          Math.min(
            vw - 1,
            (Math.max(rect.left, occluder.left) +
              Math.min(rect.right, occluder.right)) /
              2,
          ),
        );
        const stack = document.elementsFromPoint(x, y);
        const overlayIndex = stack.findIndex(
          (node) => node === overlay || overlay.contains(node),
        );
        const cardIndex = stack.findIndex(
          (node) => node === element || element.contains(node),
        );
        return overlayIndex >= 0 && (cardIndex < 0 || overlayIndex < cardIndex);
      });
      const visibleTop = Math.max(
        0,
        ...overlappingOccluders
          .filter(({ rect: occluder }) => occluder.top <= 1)
          .map(({ rect: occluder }) => occluder.bottom),
      );
      const visibleBottom = Math.min(
        vh,
        ...overlappingOccluders
          .filter(({ rect: occluder }) => occluder.bottom >= vh - 1)
          .map(({ rect: occluder }) => occluder.top),
      );
      const coveredInside = overlappingOccluders.some(
        ({ rect: occluder }) =>
          occluder.top > 1 &&
          occluder.bottom < vh - 1 &&
          occluder.bottom > rect.top &&
          occluder.top < rect.bottom,
      );
      if (coveredInside) return null;
      const top = Math.max(rect.top, visibleTop);
      const bottom = Math.min(rect.bottom, visibleBottom);
      if (bottom <= top) return null;
      return {
        css: [rect.left, rect.top, rect.right, rect.bottom],
        visibleCss: [rect.left, top, rect.right, bottom],
        truncated: rect.top < visibleTop || rect.bottom > visibleBottom,
      };
    })
    .filter(Boolean);

  if (!cards.length) {
    return failure("NO_VISIBLE_CARDS", `选择器未匹配可见卡片: ${selector}`);
  }

  return JSON.stringify({
    ok: true,
    data: {
      url: location.href,
      title: document.title,
      hostname,
      scrollY: window.scrollY,
      screenX: window.screenX,
      screenY: window.screenY,
      outerWidth: window.outerWidth,
      outerHeight: window.outerHeight,
      dpr,
      vw,
      vh,
      theme,
      themeBackground,
      cards,
    },
  });
})();
