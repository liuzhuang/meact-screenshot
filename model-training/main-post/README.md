# 主贴区域模型训练

本目录在 Apple Silicon macOS 本机完成训练，不要求 CUDA：

```text
Label Studio COCO
→ 校验与按组切分
→ MobileNetV3-Small 预训练骨干 + 单目标空间头
→ Apple Silicon MPS（同一环境可显式使用 CPU）
→ 固定 416×416、opset 17 ONNX
→ ONNX Runtime CPU 验证
```

模型共 949,925 个可训练参数。一张截图最多只有一个 `main_post`，因此模型输出一个
`26×26` 空间网格：前 5 个通道为 `objectness + dx + dy + width + height`，第 6 个通道
广播空间网格中的最大 `objectness`。推理按最大 `objectness` 判断是否存在主贴，再从同一
空间头解码 Top-1 坐标，不使用 anchors 或 NMS。正例在中心格学习主贴和坐标；负例在整个
空间网格学习无主贴，避免独立 presence 头只记住页面风格。

本说明描述 V3 训练产物。应用当前集成的 V3 ONNX 使用第 6 通道广播空间网格中的最大
`objectness`。Swift 解码器仍把该通道作为中性的置信度 gate，因此也能读取第 6 通道为
全局 `presence` 的旧模型。

训练数据、checkpoint、ONNX 和报告不进入 Git。推荐分别放在仓库已忽略的
`quality-dataset/main-post-model/` 和 `quality-artifacts/main-post-model/`。

## 1. 安装

```bash
python3 -m venv model-training/main-post/.venv
source model-training/main-post/.venv/bin/activate
python -m pip install --upgrade pip
python -m pip install -r model-training/main-post/requirements.txt
```

若本机 pip 使用的镜像出现证书错误，改用系统 CA 与官方 PyPI：

```bash
python -m pip install --cert /etc/ssl/cert.pem \
  --index-url https://pypi.org/simple \
  -r model-training/main-post/requirements.txt
```

确认当前设备。Apple Silicon Mac 应显示 `mps=True`：

```bash
python -c "import torch; print(torch.__version__, torch.backends.mps.is_available())"
```

当前 Apple Silicon 基线固定使用 PyTorch 2.12.0 与 TorchVision 0.27.0。该依赖组合
不承诺支持 Intel Mac；Intel Mac 如需训练，应先单独选择可安装的配套版本并重新验证
训练和导出。训练采用 FP32 eager，不启用 AMP 或 `torch.compile`，避免把 CUDA 专用
路径带入 Mac 基线。

## 2. 准备 Label Studio 导出

COCO 必须只有 `main_post` 一个类别；一张图只能有一个框或零个框。正式训练还应
准备 `groups.csv`，防止同一页面或连续截图跨训练集和验证集：

```csv
file_name,group_id,split
shot-0001.png,x-session-001,train
shot-0002.png,x-session-001,train
shot-0201.png,reddit-session-009,val
```

`split` 可留空，此时按 `group_id` 和固定 seed 稳定切分。首批 250 张若要严格保持
200/50，应显式填写 `train` 或 `val`。

```bash
python3 model-training/main-post/pipeline.py prepare \
  --annotations /path/to/label-studio/result.json \
  --images /path/to/label-studio/images \
  --groups /path/to/groups.csv \
  --require-groups \
  --output quality-dataset/main-post-model/batch-0500
```

脚本会拒绝非 PNG、尺寸不一致、越界框、一图多框、分组泄漏，以及任一集合负例
不足 25% 的数据。准备过程会读取 PNG 的 ICC profile，将像素转换为 sRGB，并把
`groups.csv` 的路径与 SHA-256 写入 manifest。

如果 Label Studio 标注的是固定尺寸整屏图，而应用实际输入是其中的浏览器窗口，可在
准备阶段统一裁剪，并同步平移 COCO bbox。以下参数对应当前 `3456×2234` 整屏图中的
`3456×1976` 浏览器窗口：

```bash
python3 model-training/main-post/pipeline.py prepare \
  --annotations /path/to/label-studio/result.json \
  --images /path/to/label-studio/images \
  --groups /path/to/groups.csv \
  --require-groups \
  --crop-rect 0 66 3456 1976 \
  --output quality-dataset/main-post-model/batch-0500-window
```

原图尺寸或窗口位置不固定时，不使用同一个 `--crop-rect`，应直接保存应用实际收到的窗口
截图。输出为：

```text
batch-0500/
├── annotations/
│   ├── instances_train2017.json
│   └── instances_val2017.json
├── train2017/
├── val2017/
└── dataset-manifest.json
```

## 3. 在 Apple Silicon Mac 上训练

默认加载 TorchVision 的 ImageNet 预训练 MobileNetV3-Small；250 张阶段不从头
训练。`--device auto` 在这台 Apple Silicon Mac 上会自动选择 MPS。

```bash
model-training/main-post/.venv/bin/python \
  model-training/main-post/pipeline.py train \
  --dataset quality-dataset/main-post-model/batch-0500-window \
  --output model-training/main-post/runs/batch-0500-window \
  --device auto \
  --batch-size 8 \
  --epochs 50 \
  --window-crop-augmentation
```

产物是 `best.pt` 和 `latest.pt`。checkpoint 记录数据 manifest 哈希；`--resume` 只允许
继续同一份 prepared dataset，并写回 checkpoint 原目录。默认沿用 checkpoint 的学习率；
显式传入 `--learning-rate` 才会覆盖。`--window-crop-augmentation` 只扩增训练集：除完整
窗口外，增加一个顶部居中的窄窗口视图；当前比例来自 `3456×1976 → 3040×1940` 的真实
窗口对。被窄窗口截断的正例不生成该变体。验证损失连续 10 轮不改善会提前停止。中断后
恢复：

```bash
model-training/main-post/.venv/bin/python \
  model-training/main-post/pipeline.py train \
  --dataset quality-dataset/main-post-model/batch-0500-window \
  --output model-training/main-post/runs/batch-0500-window \
  --resume model-training/main-post/runs/batch-0500-window/latest.pt \
  --window-crop-augmentation
```

只有数据达到 5,000 张且确有需要时，才用 `--from-scratch` 做同条件对照。

## 4. 导出 ONNX

```bash
model-training/main-post/.venv/bin/python \
  model-training/main-post/pipeline.py export \
  --checkpoint model-training/main-post/runs/batch-0500-window/best.pt \
  --output quality-artifacts/main-post-model/main-post-416.onnx
```

标准产物固定为 RGB、FP32、`[1,3,416,416]`、opset 17；原始输出为
`[1,6,26,26]`。ONNX metadata 会记录架构、backbone 权重、checkpoint 哈希和
PyTorch/TorchVision 版本。

Windows 部署基线使用 ONNX Runtime 加载同一 ONNX。WinML 不作为当前基线；如后续
必须接入，应先验证目标 Windows 版本对 opset 17 模型的兼容性。

## 5. 验证固定验证集

```bash
model-training/main-post/.venv/bin/python \
  model-training/main-post/pipeline.py verify \
  --model quality-artifacts/main-post-model/main-post-416.onnx \
  --dataset quality-dataset/main-post-model/batch-0500-window \
  --score-threshold 0.5
```

验证使用 ONNX Runtime CPU，并生成：

- `main-post-416.verification.json`：漏检、负例误报、AUC、置信度分布、四边像素误差与
  强制 Top-1 IoU；
- `model-manifest.json`：sRGB、固定 half-pixel 双线性缩放、左上 letterbox、ImageNet
  归一化、输出解码和统一阈值。

当前停止门槛为：正例召回率不低于 90%、负例误报率不高于 5%、平均 IoU 不低于
0.80，并且 8 个独立真实页面的最大化与非最大化窗口共 16 张全部框选正确。达到门槛
就停止增加数据。

当前累计 544 张。新增 44 张为同一次 X 运行时采集的 22 张正例和 22 张负例，作为
一个 session 全部加入训练集；固定验证集保持不变。最终为 462 张训练、82 张验证。
使用 MPS 训练 3 个固定随机种子：

| seed | 阈值 0.5 | 已检出正例平均 IoU | 阈值扫描 |
|---|---|---:|---|
| 20260728 | 37/48，误报 1/34 | 0.8876 | 误报不超过 1 张时最多检出 40/48 |
| 20260729 | 41/48，误报 1/34 | 0.8963 | 误报不超过 1 张时最多检出 42/48 |
| 20260730 | 39/48，误报 1/34 | 0.8877 | 阈值 0.44 时检出 44/48，误报 1/34 |

seed 20260730 在阈值 0.44 时的已检出正例平均 IoU 为 0.8822，首次通过内部三项门槛；
ONNX SHA-256 为
`0a64d6f6f5f1ae04a2ca6179a6b2339534222fd124cbc687bd44ce9c22e0000c`。
8 个独立页面的最大化与非最大化窗口共 16 张只接受 1 张，外部门槛失败。当前按试用
目的集成到应用，供真实操作观察，不视为发布模型。下一批应根据该模型在真实窗口上的
低置信度漏报定向采集，不再增加同模板的随机正例。

## 最小自检

```bash
python3 model-training/main-post/tests/test_pipeline.py
model-training/main-post/.venv/bin/python model-training/main-post/tests/test_model.py
```
