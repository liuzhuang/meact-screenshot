#!/usr/bin/env python3

from __future__ import annotations

import sys
from pathlib import Path

import numpy as np
import torch
from PIL import Image


ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))

from model import MainPostModel, training_loss  # noqa: E402
from pipeline import (  # noqa: E402
    binary_auc,
    confidence_logit_name,
    crop_bbox_to_window,
    decode_top_detection,
    preprocess_image,
    training_window_crop_rect,
)


def preprocessed_rgb_hash(tensor: np.ndarray) -> int:
    mean = np.asarray((0.485, 0.456, 0.406), dtype=np.float32)
    standard_deviation = np.asarray((0.229, 0.224, 0.225), dtype=np.float32)
    pixels = np.rint(
        (tensor.transpose(1, 2, 0) * standard_deviation + mean) * 255
    ).clip(0, 255).astype(np.uint8)
    result = 0xCBF29CE484222325
    for byte in pixels.reshape(-1):
        result = ((result ^ int(byte)) * 0x100000001B3) & 0xFFFFFFFFFFFFFFFF
    return result


model = MainPostModel(pretrained=False)
images = torch.randn(2, 3, 416, 416)
presence = torch.tensor([1.0, 0.0])
boxes = torch.tensor([[0.5, 0.5, 0.6, 0.7], [0.0, 0.0, 0.0, 0.0]])
predictions = model(images)
losses = training_loss(predictions, presence, boxes)
losses["loss"].backward()
assert predictions.shape == (2, 6, 26, 26)
assert torch.equal(
    predictions[:, 5],
    predictions[:, 0].flatten(1).amax(dim=1)[:, None, None].expand(-1, 26, 26),
)
assert torch.isfinite(losses["loss"])
assert binary_auc([0.8, 0.9], [0.1, 0.2]) == 1
assert binary_auc([0.1], [0.2]) == 0
assert (
    confidence_logit_name("mobilenet_v3_small_shared_objectness_head_v3")
    == "maximum_objectness_logit"
)
assert (
    confidence_logit_name("mobilenet_v3_small_presence_spatial_head")
    == "presence_logit"
)
assert confidence_logit_name("unknown") == "confidence_logit"
window_crop = training_window_crop_rect(3456, 1976)
assert window_crop == (208, 0, 3040, 1940)
assert crop_bbox_to_window(
    [720.0, 300.0, 2000.0, 1500.0],
    window_crop,
) == [512.0, 300.0, 2000.0, 1500.0]
assert crop_bbox_to_window(
    [720.0, 300.0, 2000.0, 1650.0],
    window_crop,
) is None

negative_predictions = torch.zeros(2, 6, 26, 26, requires_grad=True)
negative_losses = training_loss(
    negative_predictions,
    torch.zeros(2),
    torch.zeros(2, 4),
)
negative_losses["loss"].backward()
assert torch.isfinite(negative_losses["loss"])
assert negative_predictions.grad[:, 5].abs().sum() == 0
assert negative_predictions.grad[:, 0].abs().sum() > 0
assert negative_losses["box"].item() == 0
assert negative_losses["giou"].item() == 0

hard_negative_predictions = torch.full(
    (1, 6, 26, 26),
    -10.0,
    requires_grad=True,
)
with torch.no_grad():
    hard_negative_predictions[0, 5, 0, 0] = 10.0
    hard_negative_predictions[0, 0, 13, 13] = 10.0
    hard_negative_predictions[0, 0, 7, 11] = 10.0
hard_negative_loss = training_loss(
    hard_negative_predictions,
    torch.ones(1),
    torch.tensor([[0.5, 0.5, 0.6, 0.7]]),
)["objectness"]
hard_negative_loss.backward()
assert hard_negative_loss.item() > 1
assert (
    hard_negative_predictions.grad[0, 0, 7, 11].abs()
    > hard_negative_predictions.grad[0, 0, 0, 0].abs() * 100
)

_, scale_x, scale_y = preprocess_image(Image.new("RGB", (80, 61)), Image, np)
assert scale_x == 416 / 80
assert scale_y == (61 * 416 // 80) / 61

small_source = Image.fromarray(
    np.asarray(
        [
            [[255, 0, 0], [0, 255, 0], [0, 0, 255]],
            [[255, 255, 255], [0, 0, 0], [255, 255, 0]],
        ],
        dtype=np.uint8,
    ),
    "RGB",
)
small_tensor, _, _ = preprocess_image(small_source, Image, np)
assert preprocessed_rgb_hash(small_tensor) == 0x81AF86515D569E82

y, x = np.indices((313, 521))
downsample_source = Image.fromarray(
    np.stack(
        (
            (17 * x + 3 * y) % 256,
            (5 * x + 11 * y) % 256,
            (13 * x + 7 * y) % 256,
        ),
        axis=2,
    ).astype(np.uint8),
    "RGB",
)
downsample_tensor, _, downsample_scale_y = preprocess_image(
    downsample_source,
    Image,
    np,
)
assert downsample_scale_y == 249 / 313
assert preprocessed_rgb_hash(downsample_tensor) == 0xF9B61905C9DC6DAE

raw = np.full((1, 6, 26, 26), -10.0, dtype=np.float32)
raw[0, 0, 5, 7] = 10.0
raw[0, 1:3, 5, 7] = 0.0
raw[0, 3:5, 5, 7] = -2.1972246
raw[0, 5] = 10.0
detection = decode_top_detection(raw, 1.0, 1.0, 416, 416, 0.5, np)
assert detection is not None
assert detection["confidence"] > 0.99
assert all(0 <= value <= 416 for value in detection["bbox"])

raw[0, 0] = -10.0
raw[0, 0, 25, 7] = 10.0
assert decode_top_detection(raw, 1.0, 1.0, 416, 100, 0.5, np) is None

raw[0, 5] = -10.0
assert decode_top_detection(raw, 1.0, 1.0, 416, 416, 0.5, np) is None

print("main_post_model: ok")
