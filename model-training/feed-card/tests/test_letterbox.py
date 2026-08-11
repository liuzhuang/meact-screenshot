import unittest

from PIL import Image

from feed_card_dataset.letterbox import (
    CANVAS_H,
    CANVAS_W,
    PAD_COLOR,
    letterbox,
    letterbox_meta,
    letterbox_scale,
    to_source_box,
)

# 开发主机两块屏的实测窗口截图尺寸，期望值取自技术方案 8.2 的坐标还原表。
MACBOOK_16_SHOT = (3456, 1976)
EXTERNAL_1440P_SHOT = (2560, 1410)


class LetterboxTest(unittest.TestCase):
    def test_known_displays_match_documented_mapping(self):
        macbook = letterbox_meta(*MACBOOK_16_SHOT)
        self.assertAlmostEqual(macbook.scale, 7 / 18)
        self.assertEqual((macbook.pad_x, macbook.pad_y), (0, 16))

        external = letterbox_meta(*EXTERNAL_1440P_SHOT)
        self.assertAlmostEqual(external.scale, 0.525)
        self.assertEqual((external.pad_x, external.pad_y), (0, 30))

    def test_scale_fits_source_inside_canvas(self):
        for src_w, src_h in (MACBOOK_16_SHOT, EXTERNAL_1440P_SHOT, (3024, 1890), (1344, 800)):
            with self.subTest(size=(src_w, src_h)):
                scale = letterbox_scale(src_w, src_h)
                self.assertLessEqual(round(src_w * scale), CANVAS_W)
                self.assertLessEqual(round(src_h * scale), CANVAS_H)

    def test_narrow_source_pads_horizontally(self):
        # 宽高比小于画布的 1.68 时补边换到左右两侧，pad_x 不再为 0。
        meta = letterbox_meta(3024, 1890)
        self.assertGreater(meta.pad_x, 0)
        self.assertEqual(meta.pad_y, 0)

    def test_rejects_non_positive_source_size(self):
        for size in ((0, 800), (1344, 0), (-1, 100)):
            with self.subTest(size=size):
                with self.assertRaises(ValueError):
                    letterbox_scale(*size)

    def test_canvas_has_fixed_size_and_pad_color(self):
        canvas, meta = letterbox(Image.new("RGB", MACBOOK_16_SHOT, "white"))
        self.assertEqual(canvas.size, (CANVAS_W, CANVAS_H))
        self.assertEqual(canvas.getpixel((CANVAS_W // 2, meta.pad_y - 1)), PAD_COLOR)
        self.assertEqual(canvas.getpixel((CANVAS_W // 2, meta.pad_y + 1)), (255, 255, 255))

    def test_transparent_corners_are_flattened_to_rgb(self):
        # 窗口截图是带 alpha 的 PNG；两侧必须走同一条 RGB 转换路径，否则圆角会一边合成到黑、一边合成到白。
        source = Image.new("RGBA", MACBOOK_16_SHOT, (255, 255, 255, 255))
        # 圆角占据角落一小块而非单个像素，缩放后仍有若干像素，不会被邻近白像素插值抹平。
        source.paste((0, 0, 0, 0), (0, 0, 64, 64))
        canvas, meta = letterbox(source)
        self.assertEqual(canvas.mode, "RGB")
        self.assertEqual(canvas.getpixel((meta.pad_x + 5, meta.pad_y + 5)), (0, 0, 0))

    def test_to_source_box_inverts_the_forward_mapping(self):
        meta = letterbox_meta(*MACBOOK_16_SHOT)
        expected = (100.0, 200.0, 700.0, 1900.0)
        forward = tuple(
            value * meta.scale + (meta.pad_x if index % 2 == 0 else meta.pad_y)
            for index, value in enumerate(expected)
        )
        for restored, original in zip(to_source_box(forward, meta), expected):
            self.assertAlmostEqual(restored, original, places=6)


if __name__ == "__main__":
    unittest.main()
