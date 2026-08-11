"""
Shared letterbox geometry for dataset preparation and model inference.
"""

# 训练集离线预处理和线上推理必须共用本模块；两侧各写一份实现时，指标正常但预测框会整体偏移，且不会报错。

from dataclasses import dataclass

from PIL import Image

# 边长取 32 的倍数以匹配 YOLO 的下采样步长；1.68 的宽高比贴近 Mac 窗口截图，使多数样本补边不足 10%。
CANVAS_W = 1344
CANVAS_H = 800
# 与 Ultralytics 内部 letterbox 的默认灰值一致；补边区域在训练和推理中必须是模型见过的同一种背景。
PAD_COLOR = (114, 114, 114)


@dataclass(frozen=True)
class LetterboxMeta:
    """
    单张截图的画布映射参数；原图尺寸不统一，因此每张图都要带着自己的这一组值走到后处理。
    """

    scale: float
    pad_x: int
    pad_y: int
    src_w: int
    src_h: int


def letterbox_scale(src_w: int, src_h: int) -> float:
    """
    返回原图等比缩放进固定画布的比例，取宽高两个方向中较小的那个。
    """
    if src_w <= 0 or src_h <= 0:
        raise ValueError("原图尺寸必须大于 0")
    return min(CANVAS_W / src_w, CANVAS_H / src_h)


def letterbox_meta(src_w: int, src_h: int) -> LetterboxMeta:
    """
    只按原图尺寸推导映射参数，不接触像素；供标签变换和尺度过滤在不解码图像时复用。
    """
    scale = letterbox_scale(src_w, src_h)
    new_w, new_h = round(src_w * scale), round(src_h * scale)
    # 余数为奇数时右侧和下侧各多一像素；to_source_box 反向只减左上补边，与此处保持同一约定。
    return LetterboxMeta(scale, (CANVAS_W - new_w) // 2, (CANVAS_H - new_h) // 2, src_w, src_h)


def letterbox(image: Image.Image) -> tuple[Image.Image, LetterboxMeta]:
    """
    把任意尺寸截图等比缩放并居中补边成固定画布，同时返回可还原坐标的映射参数。
    """
    meta = letterbox_meta(*image.size)
    canvas = Image.new("RGB", (CANVAS_W, CANVAS_H), PAD_COLOR)
    # 窗口截图带 alpha，四角圆角是透明像素；在此统一合成为黑色三角，使两侧不会一边合成到黑、一边合成到白。
    resized = image.convert("RGB").resize((round(meta.src_w * meta.scale), round(meta.src_h * meta.scale)), Image.Resampling.BILINEAR)
    canvas.paste(resized, (meta.pad_x, meta.pad_y))
    return canvas, meta


def to_source_box(box: tuple[float, float, float, float], meta: LetterboxMeta) -> tuple[float, float, float, float]:
    """
    把画布坐标系的 (x1, y1, x2, y2) 还原回原始截图像素坐标。
    """
    x1, y1, x2, y2 = box
    inverse = 1.0 / meta.scale
    return ((x1 - meta.pad_x) * inverse, (y1 - meta.pad_y) * inverse, (x2 - meta.pad_x) * inverse, (y2 - meta.pad_y) * inverse)
