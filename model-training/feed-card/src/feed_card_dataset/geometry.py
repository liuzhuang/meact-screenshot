"""
Validate screenshot, browser-window, and DOM coordinate alignment.
"""

# 本模块负责校验截图设备像素、Chrome 外框逻辑坐标与 DOM viewport CSS 坐标是否对齐。

def validate_capture_geometry(shot_w: int, shot_h: int, meta: dict, name: str, browser_ui_height: float | None = None) -> tuple[float, float]:
    """
    验证三套坐标系可互相换算，
    并返回顶部浏览器 UI 高度与横向残差（截图像素）；
    outerWidth/outerHeight 和 browser_ui_height 以窗口逻辑点计，
    截图尺寸以设备像素计；
    vw/vh 与卡片矩形以 CSS px 计，
    乘 dpr 后才进入截图像素坐标系；
    4px 容差仅吸收窗口截图和浏览器 API 的边界取整；
    超过该范围通常意味着 DOM 来自别的窗口、
    DevTools 改变了 viewport，
    或 browser_ui_height 尚未按当前 Chrome 外观校准。
    """
    dpr = float(meta["dpr"])
    if dpr <= 0:
        raise ValueError(f"{name}: dpr 必须大于 0")

    outer_width = float(meta["outerWidth"])
    outer_height = float(meta["outerHeight"])
    # 窗口截图宽度覆盖完整外框，因此宽度比值给出当前屏幕每个逻辑点对应的截图设备像素数。
    screen_scale = shot_w / outer_width
    if abs(shot_h - outer_height * screen_scale) > 4:
        raise ValueError(f"{name}: 截图尺寸与浏览器外框不匹配")

    if browser_ui_height is None:
        # 离线转标签时复用采集当时写入的校准值，避免使用当前机器的 Chrome UI 高度。
        browser_ui_height = float(meta["capture"]["browserUiHeight"])
    chrome_h = browser_ui_height * screen_scale
    # viewport 高度受页面缩放影响而使用 dpr；浏览器顶部 UI 不受页面缩放影响而使用 screen_scale。
    total_ui = shot_h - float(meta["vh"]) * dpr
    if abs(total_ui - chrome_h) > 4:
        raise ValueError(f"{name}: 非页面区域为 {total_ui / screen_scale:.1f}pt，" f"预期 {browser_ui_height:.1f}pt；请关闭 DevTools/底栏或校准 " "--browser-ui-height")
    # 横向没有额外偏移补偿：残差必须只剩取整误差，后续才能直接把 DOM x 坐标映射到截图左边缘。
    side = shot_w - float(meta["vw"]) * dpr
    if abs(side) > 4:
        raise ValueError(f"{name}: 横向残差 {side:.1f}px，窗口和 viewport 不匹配")
    return chrome_h, side
