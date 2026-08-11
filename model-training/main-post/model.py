"""MobileNetV3-Small single-region localizer with a stride-16 spatial head."""

from __future__ import annotations

import math

import torch
import torch.nn.functional as F
from torch import Tensor, nn
from torchvision.models import MobileNet_V3_Small_Weights, mobilenet_v3_small


INPUT_SIZE = 416
GRID_SIZE = 26
SPATIAL_OUTPUT_CHANNELS = 5
OUTPUT_CHANNELS = 6
BACKBONE_WEIGHTS = "MobileNet_V3_Small_Weights.IMAGENET1K_V1"


class MainPostModel(nn.Module):
    """Predict one objectness grid and one normalized box per grid cell."""

    def __init__(self, pretrained: bool) -> None:
        super().__init__()
        weights = MobileNet_V3_Small_Weights.DEFAULT if pretrained else None
        backbone = mobilenet_v3_small(weights=weights)
        layers = list(backbone.features.children())
        self.low_features = nn.Sequential(*layers[:9])
        self.high_features = nn.Sequential(*layers[9:])

        low_channels = layers[8].out_channels
        high_channels = backbone.classifier[0].in_features
        self.low_projection = nn.Conv2d(low_channels, 32, kernel_size=1)
        self.high_projection = nn.Conv2d(high_channels, 32, kernel_size=1)
        self.head = nn.Sequential(
            nn.Hardswish(),
            nn.Conv2d(64, 64, kernel_size=3, padding=1, groups=64),
            nn.Hardswish(),
            nn.Conv2d(64, 32, kernel_size=1),
            nn.Hardswish(),
            nn.Conv2d(32, SPATIAL_OUTPUT_CHANNELS, kernel_size=1),
        )
        with torch.no_grad():
            self.head[-1].bias[0] = math.log(0.01 / 0.99)

    def forward(self, images: Tensor) -> Tensor:
        low = self.low_features(images)
        high = self.high_features(low)
        high_upsampled = F.interpolate(
            high,
            size=low.shape[-2:],
            mode="bilinear",
            align_corners=False,
        )
        features = torch.cat(
            (self.low_projection(low), self.high_projection(high_upsampled)),
            dim=1,
        )
        spatial = self.head(features)
        maximum_objectness = spatial[:, :1].amax(dim=(-2, -1), keepdim=True)
        maximum_objectness = maximum_objectness.expand(
            -1,
            -1,
            spatial.shape[-2],
            spatial.shape[-1],
        )
        return torch.cat((spatial, maximum_objectness), dim=1)


def keep_backbone_batch_norm_frozen(model: MainPostModel) -> None:
    """Keep ImageNet running statistics stable for the small screenshot dataset."""

    for backbone in (model.low_features, model.high_features):
        for module in backbone.modules():
            if isinstance(module, nn.BatchNorm2d):
                module.eval()


def cxcywh_to_xyxy(boxes: Tensor) -> Tensor:
    center_x, center_y, width, height = boxes.unbind(dim=-1)
    return torch.stack(
        (
            center_x - width / 2,
            center_y - height / 2,
            center_x + width / 2,
            center_y + height / 2,
        ),
        dim=-1,
    )


def generalized_iou(first: Tensor, second: Tensor) -> Tensor:
    intersection_left_top = torch.maximum(first[:, :2], second[:, :2])
    intersection_right_bottom = torch.minimum(first[:, 2:], second[:, 2:])
    intersection_size = (intersection_right_bottom - intersection_left_top).clamp(min=0)
    intersection = intersection_size[:, 0] * intersection_size[:, 1]

    first_size = (first[:, 2:] - first[:, :2]).clamp(min=0)
    second_size = (second[:, 2:] - second[:, :2]).clamp(min=0)
    union = (
        first_size[:, 0] * first_size[:, 1]
        + second_size[:, 0] * second_size[:, 1]
        - intersection
    )
    iou = intersection / union.clamp(min=1e-7)

    enclosure_left_top = torch.minimum(first[:, :2], second[:, :2])
    enclosure_right_bottom = torch.maximum(first[:, 2:], second[:, 2:])
    enclosure_size = (enclosure_right_bottom - enclosure_left_top).clamp(min=0)
    enclosure = enclosure_size[:, 0] * enclosure_size[:, 1]
    return iou - (enclosure - union) / enclosure.clamp(min=1e-7)


def training_loss(
    predictions: Tensor,
    presence: Tensor,
    boxes: Tensor,
) -> dict[str, Tensor]:
    """Compute objectness on every image and box loss only on positive images."""

    if predictions.shape[1:] != (OUTPUT_CHANNELS, GRID_SIZE, GRID_SIZE):
        raise ValueError(f"unexpected model output shape: {tuple(predictions.shape)}")

    positive_batches = torch.where(presence > 0.5)[0]
    objectness_logits = predictions[:, 0]
    objectness_targets = torch.zeros_like(objectness_logits)
    if positive_batches.numel():
        positive_boxes = boxes[positive_batches]
        cell_x = torch.clamp(
            (positive_boxes[:, 0] * GRID_SIZE).long(),
            0,
            GRID_SIZE - 1,
        )
        cell_y = torch.clamp(
            (positive_boxes[:, 1] * GRID_SIZE).long(),
            0,
            GRID_SIZE - 1,
        )
        objectness_targets[positive_batches, cell_y, cell_x] = 1
    binary_loss = F.binary_cross_entropy_with_logits(
        objectness_logits,
        objectness_targets,
        reduction="none",
    )
    probabilities = objectness_logits.sigmoid()
    target_probabilities = (
        probabilities * objectness_targets
        + (1 - probabilities) * (1 - objectness_targets)
    )
    focal_loss = (1 - target_probabilities).pow(2) * binary_loss
    positive_mask = objectness_targets.bool()
    positive_objectness = (
        focal_loss[positive_mask].mean()
        if positive_batches.numel()
        else predictions.sum() * 0
    )
    background_objectness = focal_loss[~positive_mask].mean()
    hard_negative_objectness = (
        focal_loss.masked_fill(positive_mask, 0).flatten(1).amax(dim=1).mean()
    )
    objectness_loss = (
        positive_objectness + background_objectness + hard_negative_objectness
    )

    if not positive_batches.numel():
        zero = predictions.sum() * 0
        return {
            "loss": objectness_loss,
            "objectness": objectness_loss,
            "box": zero,
            "giou": zero,
        }

    encoded = predictions[positive_batches, 1:5, cell_y, cell_x].sigmoid()
    target_encoded = torch.stack(
        (
            boxes[positive_batches, 0] * GRID_SIZE - cell_x,
            boxes[positive_batches, 1] * GRID_SIZE - cell_y,
            boxes[positive_batches, 2],
            boxes[positive_batches, 3],
        ),
        dim=1,
    )
    box_loss = F.smooth_l1_loss(encoded, target_encoded)

    predicted_boxes = torch.stack(
        (
            (cell_x + encoded[:, 0]) / GRID_SIZE,
            (cell_y + encoded[:, 1]) / GRID_SIZE,
            encoded[:, 2],
            encoded[:, 3],
        ),
        dim=1,
    )
    giou_loss = (
        1
        - generalized_iou(
            cxcywh_to_xyxy(predicted_boxes),
            cxcywh_to_xyxy(boxes[positive_batches]),
        )
    ).mean()
    total = objectness_loss + 5 * box_loss + 2 * giou_loss
    return {
        "loss": total,
        "objectness": objectness_loss,
        "box": box_loss,
        "giou": giou_loss,
    }
