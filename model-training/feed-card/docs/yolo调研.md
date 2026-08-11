# YOLO 产业与技术投研报告

> 研究日期：2026-08-03
> 研究对象：YOLO 系列实时视觉模型、Ultralytics 商业平台及主要替代方案
> 研究方法：类股票投研框架，技术与商业信息优先采用论文、官方文档、官方代码仓库和官方价格页
> 评级口径：不是证券投资建议。Ultralytics 不是公开交易标的，本文不做财务估值，评级仅表示技术采用建议。

## 一、投资结论

### 1.1 评级

| 维度 | 评级 | 结论 |
|---|---|---|
| YOLO 技术生态 | 增持 | 实时检测领域的工程标准之一，优势主要来自统一 API、文档、预训练权重和导出能力 |
| Ultralytics 商业采购 | 审慎增持 | 时间成本优势明显，但闭源、内部业务和商业产品通常需要 Enterprise License，价格不公开 |
| Ultralytics Free / Pro | 中性 | 适合个人、研究和完整开源项目；Pro 是平台订阅，不等于闭源商业授权 |
| 闭源且不采购商业授权 | 回避 Ultralytics 方案 | 优先评估 Apache-2.0 或 MIT 路线，例如 RF-DETR、D-FINE、RT-DETR、YOLOX、PP-YOLOE |
| 当前 `model-training/feed-card` 项目 | 维持 YOLOv8n | 暂不因版本号升级。先完成数据修正和独立人工验收，再用同一验证集比较 YOLOv8n、YOLO26n 和一个宽松许可证替代模型 |

### 1.2 核心判断

1. **YOLO 不是单一公司维护的连续产品。** YOLOv1–v3 来自 Joseph Redmon 团队，YOLOv4 来自 Alexey Bochkovskiy 等人，YOLOv5、YOLOv8、YOLO11、YOLO26 属于 Ultralytics 路线，YOLOv6、YOLOv7、YOLOv9、YOLOv10、YOLOv12、YOLOv13 又来自不同团队。版本号不能代表统一血缘、统一接口或统一许可证。本文覆盖有论文、官方仓库或产业影响力的主要主线，不穷举仅改名或缺少可验证来源的第三方分叉。
2. **截至研究日，Ultralytics 最新稳定版是 YOLO26。** YOLO26 于 2026 年 1 月正式发布，默认采用端到端、无 NMS 推理，并覆盖检测、实例分割、语义分割、深度估计、分类、姿态和旋转框任务。[Ultralytics 模型总览](https://docs.ultralytics.com/models/)、[YOLO26 官方文档](https://docs.ultralytics.com/models/yolo26/)
3. **Ultralytics 的护城河在工程效率，不在所有精度区间都绝对领先。** `pip install`、统一训练/验证/导出接口、20 种导出格式和多任务模型显著降低实施成本；D-FINE、RF-DETR 等端到端 Transformer 检测器已经在厂商公开基准中形成精度竞争。
4. **许可证是商业决策的第一道门槛。** Ultralytics Free 和 Pro 均为 AGPL-3.0；官方要求不愿完整开源的内部工具、SaaS、嵌入式设备、闭源或商业产品购买 Enterprise License。Enterprise 采用年度费用和定制报价，公开页面没有固定金额。[Ultralytics License](https://www.ultralytics.com/license)、[Ultralytics Pricing](https://www.ultralytics.com/pricing)
5. **Windows 和 macOS 都可开发、训练和部署，但最佳技术路线不同。** Windows 的优势是 NVIDIA CUDA/TensorRT 和 Windows ML；Apple Silicon 可用 PyTorch MPS 训练，原生应用优先导出 Core ML，利用 CPU、GPU 和 Apple Neural Engine。
6. **模型升级不能替代数据治理。** 对自定义单类别检测，标注语义、场景覆盖、独立验证集和目标设备实测通常比从 YOLOv8 切换到 YOLO26 更影响实际结果。

### 1.3 一页评分卡

| 指标 | 评分 | 依据 |
|---|---:|---|
| 开发者体验 | 5/5 | CLI、Python API、自动下载权重、训练/验证/导出接口统一 |
| 任务覆盖 | 5/5 | YOLO26 官方覆盖 7 类视觉任务，并提供开放词汇扩展 |
| 跨平台部署 | 4.5/5 | ONNX、TensorRT、Core ML、OpenVINO、LiteRT 等格式完整 |
| 桌面端支持 | 4.5/5 | Windows、macOS 均可用；各自有 Windows ML 和 Core ML 原生路径 |
| 学术可复现性 | 3.5/5 | YOLO26 有论文；YOLOv5、YOLOv8、YOLO11 没有正式论文，部分结论依赖官方文档和厂商基准 |
| 商业许可友好度 | 2/5 | AGPL-3.0 与闭源产品冲突面较大；Enterprise 价格不透明 |
| 迁移成本 | 4/5 | YOLO 标签、COCO 数据和 ONNX 接口可复用，但后处理、增强、输出张量和权重不可直接等同 |
| 替代风险 | 中高 | Apache-2.0 的 RF-DETR、D-FINE、RT-DETR、YOLOX、PP-YOLOE 已覆盖多种性能区间 |

## 二、行业定义与价值链

### 2.1 YOLO 解决什么问题

目标检测需要同时回答「图中有什么」和「对象在哪里」。早期两阶段检测器先生成候选区域，再分类和回归；YOLOv1 把任务统一为一次神经网络前向计算，直接从整张图像预测边界框和类别概率，从而建立了单阶段实时检测范式。[YOLOv1 论文](https://openaccess.thecvf.com/content_cvpr_2016/papers/Redmon_You_Only_Look_CVPR_2016_paper.pdf)

现代 YOLO 已不再只是一个检测网络，而是由以下环节组成的工具与资产集合：

```text
数据采集 → 标注与质检 → 预训练权重 → 微调/训练 → 评估 → 导出 → 目标运行时 → 监控与再训练
```

主要价值分布如下：

| 环节 | 主要价值 | 典型产品或技术 |
|---|---|---|
| 数据与标注 | 决定类别定义、边界一致性和长尾覆盖 | Label Studio、Ultralytics Platform、Roboflow、COCO/YOLO 格式 |
| 模型研发 | 决定精度、参数量、训练稳定性和任务范围 | YOLO26、YOLOv12、D-FINE、RF-DETR、RT-DETR |
| 训练基础设施 | 决定迭代速度和计算成本 | PyTorch、MPS、CUDA、云 GPU |
| 模型转换 | 决定能否脱离 Python/PyTorch | ONNX、Core ML、TensorRT、OpenVINO、LiteRT |
| 端侧运行时 | 决定真实延迟、功耗、内存和平台兼容性 | Windows ML、ONNX Runtime、Core ML、TensorRT |
| 商业服务 | 提供团队协作、托管训练、部署、监控与技术支持 | Ultralytics Platform、Enterprise License、Roboflow |

### 2.2 行业评价指标

投研时不能只看一个 `mAP` 数字。至少需要同时比较：

- 精度：COCO `AP50-95`、`AP50`，以及自有独立验证集的 precision、recall、漏检和误检。
- 效率：参数量、FLOPs、模型文件大小、峰值内存、冷启动、p50/p95 端到端延迟。
- 测试条件：输入尺寸、batch size、FP32/FP16/INT8、GPU/CPU/NPU 型号、TensorRT/ONNX/Core ML 版本。
- 工程成本：训练脚本、导出成功率、算子兼容、后处理、移动端和桌面端集成工作量。
- 商业约束：代码、架构、预训练权重、自训练权重和部署运行时的许可证是否一致。
- 数据适配：公开 COCO 指标不能替代自有图像、目标尺寸、主题、分辨率和域偏移验证。

## 三、发展历程

### 3.1 关键时间线

| 年份 | 系列 | 主要团队 | 关键变化 | 当前判断 |
|---:|---|---|---|---|
| 2016 | YOLOv1 | Joseph Redmon 等 | 将检测统一为单次回归；448×448 输入，强调实时性 | 奠基性工作，不建议新项目直接采用 |
| 2017 | YOLOv2 / YOLO9000 | Redmon、Farhadi | BatchNorm、anchor、多尺度训练；联合检测与分类，可识别 9000 多类 | 历史意义大，工程上已被后续版本替代。[论文](https://openaccess.thecvf.com/content_cvpr_2017/html/Redmon_YOLO9000_Better_Faster_CVPR_2017_paper.html) |
| 2018 | YOLOv3 | Redmon、Farhadi | Darknet-53、多尺度预测、独立 logistic 分类 | 仍常见于旧设备和教材；原论文报告 320×320 下 22 ms。[论文](https://arxiv.org/abs/1804.02767) |
| 2020 | YOLOv4 | Bochkovskiy、Wang、Liao | CSP、Mosaic、CIoU、SAT 等「bag of freebies/specials」组合 | Darknet 路线高点；论文报告 V100 上 43.5 AP、约 65 FPS。[论文](https://arxiv.org/abs/2004.10934) |
| 2020 | YOLOv5 | Ultralytics | PyTorch 原生、易训练与易导出，版本从模型架构扩展为工程产品 | 生态影响大；没有正式论文，当前仓库为 AGPL-3.0 / Enterprise。[官方仓库](https://github.com/ultralytics/yolov5) |
| 2021 | YOLOX | Megvii | Anchor-free、decoupled head、SimOTA | Apache-2.0，仍是闭源商业替代项，但官方最新 Release 停留在 2022 年。[官方仓库](https://github.com/Megvii-BaseDetection/YOLOX) |
| 2022 | YOLOv6 | 美团 | 面向工业部署，RepVGG 风格骨干、量化和蒸馏 | 官方仓库为 GPL-3.0，不是宽松许可证。[官方仓库](https://github.com/meituan/YOLOv6)、[LICENSE](https://raw.githubusercontent.com/meituan/YOLOv6/main/LICENSE) |
| 2022 | YOLOv7 | Wang 等 | Trainable bag-of-freebies、可重参数化设计 | 原仓库为 GPL-3.0；后续作者另建 MIT 实现。[论文](https://arxiv.org/abs/2207.02696)、[MIT 实现](https://github.com/MultimediaTechLab/YOLO) |
| 2022 | PP-YOLOE | 百度 PaddlePaddle | Anchor-free、TAL、面向产业部署 | Apache-2.0；适合 Paddle 体系和中国本地部署。[论文](https://arxiv.org/abs/2203.16250) |
| 2023 | YOLOv8 | Ultralytics | Anchor-free split head；检测、分割、分类、姿态、旋转框统一 | 工程成熟，当前大量存量项目使用；没有正式论文。[官方文档](https://docs.ultralytics.com/models/yolov8/) |
| 2023 | YOLO-NAS | Deci | 神经架构搜索和量化友好设计 | 代码与预训练权重许可证分离，官方预训练权重存在非商业限制，采购前需逐项核查 |
| 2024 | YOLOv9 | Wang 等 | GELAN、Programmable Gradient Information | 论文完整；原实现 GPL-3.0，新实现 MIT。[论文](https://arxiv.org/abs/2402.13616) |
| 2024 | YOLOv10 | 清华大学 | Consistent dual assignments，端到端无 NMS | NeurIPS 2024；官方实现为 AGPL-3.0。[官方仓库](https://github.com/THU-MIG/yolov10) |
| 2024 | YOLO11 | Ultralytics | 改进骨干与 neck，以更少参数提高精度 | 多任务工程版；没有正式论文，AGPL-3.0 / Enterprise。[官方文档](https://docs.ultralytics.com/models/yolo11/) |
| 2024 | RT-DETR | 百度 | 把 DETR 做到实时，端到端、无 NMS | CVPR 2024，Apache-2.0；已发展到 RT-DETRv2/v4。[官方仓库](https://github.com/lyuwenyu/RT-DETR) |
| 2025 | YOLOv12 | Tian、Ye、Doermann | 以 Area Attention 为核心，尝试兼顾注意力与实时性 | NeurIPS 2025，AGPL-3.0；不是 Ultralytics YOLO11 的官方下一版。[官方仓库](https://github.com/sunsmarterjie/yolov12) |
| 2025 | YOLOv13 | iMoonLab 等 | HyperACE 建模高阶相关性，FullPAD 聚合并分发全流程特征 | 独立学术分支，AGPL-3.0；不是 Ultralytics 产品线。[论文](https://arxiv.org/abs/2506.17733)、[官方仓库](https://github.com/iMoonLab/yolov13) |
| 2025 | D-FINE | 中国科学技术大学 | DETR 框回归改为细粒度分布迭代细化，并做定位自蒸馏 | ICLR 2025 Spotlight，Apache-2.0，检测替代价值高。[官方仓库](https://github.com/Peterande/D-FINE) |
| 2025–2026 | RF-DETR | Roboflow、CMU | DINOv2 骨干、面向自定义微调，检测和实例分割 | ICLR 2026；N–L 代码和权重为 Apache-2.0，XL/2XL 检测模型改用 PML 1.0。[官方仓库](https://github.com/roboflow/rf-detr) |
| 2026 | YOLO26 | Ultralytics | 默认端到端无 NMS、移除 DFL、MuSGD、Progressive Loss、STAL | 当前 Ultralytics 稳定旗舰；2026 年 6 月发布论文。[论文](https://arxiv.org/abs/2606.03748)、[官方文档](https://docs.ultralytics.com/models/yolo26/) |
| 2026-09，计划 | YOLO27 | Ultralytics | 官方路线图计划扩展到双目 3D 感知 | 尚未发布，不能用于当前选型或性能承诺。[官方路线图](https://www.ultralytics.com/roadmap) |

### 3.2 为什么版本号容易误导

- `YOLOv4 → YOLOv5` 发生了作者、框架和商业主体变化，不是同一团队的自然升级。
- `YOLOv6`、`YOLOv7`、`YOLOv9`、`YOLOv10`、`YOLOv12`、`YOLOv13` 分属不同团队，训练代码、输出格式和许可证不同。
- Ultralytics 从 `YOLO11` 直接使用 `YOLO26` 作为 2026 代产品名称；不存在由 Ultralytics 连续发布的 `YOLO12` 至 `YOLO25` 产品线。
- 选型时必须固定四个对象：**仓库与 commit、代码许可证、权重来源与许可证、导出后运行时**。

## 四、主要系列拆解

### 4.1 原始 Darknet 系列：YOLOv1–v4

**定位：** 算法历史和旧系统维护。

优势：

- C/CUDA 实现简单直接，依赖较少。
- YOLOv1–v4 建立了单阶段检测、多尺度预测、CSP、Mosaic 等后续常用思想。
- Darknet 官方许可证文本声明代码进入 public domain，可自由使用。[pjreddie/darknet LICENSE](https://raw.githubusercontent.com/pjreddie/darknet/master/LICENSE)、[AlexeyAB/darknet LICENSE](https://raw.githubusercontent.com/AlexeyAB/darknet/master/LICENSE)

局限：

- 训练体验、模型导出、多任务覆盖和现代 PyTorch 生态不如 Ultralytics。
- public domain 类声明在不同司法辖区的效力可能不同；商业项目仍应进行法律审核。
- 适合维持已有 Darknet 系统，不适合作为 2026 年新项目默认起点。

### 4.2 Ultralytics 系列：YOLOv5、YOLOv8、YOLO11、YOLO26

**定位：** 工程效率和多任务平台。

共同优势：

- `ultralytics` Python 包提供统一的训练、验证、预测、跟踪、基准和导出接口。
- 模型规模通常分为 `n/s/m/l/x`，便于在速度、精度和内存之间切换。
- 导出覆盖 ONNX、TensorRT、Core ML、OpenVINO、LiteRT 等格式。
- 数据、模型、云训练、部署和监控逐步纳入同一商业平台。

代际差异：

| 系列 | 主要特点 | 任务 | 适用判断 |
|---|---|---|---|
| YOLOv5 | PyTorch 工程化、成熟脚本、大量社区样例 | 检测、分割、分类 | 维护存量项目；不建议无原因新建 |
| YOLOv8 | Anchor-free、统一 Python 包、多任务成熟 | 检测、实例分割、分类、姿态、OBB | 稳定基线，第三方集成最丰富之一 |
| YOLO11 | 更高参数效率、延续统一 API | 检测、分割、分类、姿态、OBB | YOLO26 上线前的生产主线；适合要求保守的已有项目 |
| YOLO26 | 默认无 NMS、DFL-free、端侧优化，并增加语义分割和深度 | 7 类任务及 YOLOE 开放词汇扩展 | 新建 Ultralytics 项目的优先候选，但必须重新验证输出契约和许可证 |

YOLO26 的官方 COCO 检测数据为 40.9–57.5 `mAP50-95`，T4 TensorRT10 延迟为 1.7–11.8 ms；`YOLO26n` 的融合模型为 2.4M 参数。数据来自官方固定环境，不代表桌面应用端到端延迟。[YOLO26 性能表](https://docs.ultralytics.com/models/yolo26/#performance-metrics)

### 4.3 Wong / CSP 系列：YOLOv4、Scaled-YOLOv4、YOLOR、YOLOv7、YOLOv9

**定位：** 论文驱动的 CNN 检测器演进。

- YOLOv7 强调不增加推理成本的训练技巧与可重参数化。
- YOLOv9 通过 GELAN 和 PGI 改善深层网络的信息与梯度传递。
- 原始 YOLOv7、YOLOv9 仓库为 GPL-3.0；作者团队现有 `MultimediaTechLab/YOLO` 仓库采用 MIT，并声明提供 YOLOv7、YOLOv9 和 YOLO-RD 的官方实现。[原 YOLOv9 仓库](https://github.com/WongKinYiu/yolov9)、[MIT LICENSE](https://raw.githubusercontent.com/MultimediaTechLab/YOLO/main/LICENSE)
- 新 MIT 仓库为商业替代带来价值，但仍需对具体权重、依赖和导出链做一次完整许可证清单，不能只看顶层 LICENSE。

### 4.4 工业分支：YOLOv6、YOLOX、PP-YOLOE

| 系列 | 优点 | 主要限制 | 许可证 |
|---|---|---|---|
| YOLOv6 | 工业量化、蒸馏和移动模型资料较多 | 官方主线更新较慢，许可证有传染性 | GPL-3.0 |
| YOLOX | Anchor-free，设计清晰，ONNX/TensorRT/ncnn/OpenVINO 路径成熟 | 官方 Release 较旧，多任务覆盖有限 | Apache-2.0 |
| PP-YOLOE | PaddleDetection 工业工具完整，含小目标、旋转框、人车分析等模型 | PyTorch 社区和 Apple 原生资料少于 Ultralytics | Apache-2.0 |

### 4.5 端到端与注意力分支：YOLOv10、YOLOv12、YOLO26

- **YOLOv10：** 用一致双重分配实现无 NMS。官方报告 `YOLOv10-S` 在相近 AP 下比 RT-DETR-R18 快 1.8 倍；官方代码建立在 Ultralytics 上，因此使用 AGPL-3.0。[YOLOv10 官方仓库](https://github.com/THU-MIG/yolov10)
- **YOLOv12：** 用 Area Attention 和 R-ELAN 将注意力引入实时检测，NeurIPS 2025 收录；代码也建立在 Ultralytics 上，采用 AGPL-3.0。[YOLOv12 官方文档](https://docs.ultralytics.com/models/yolo12/)
- **YOLO26：** 将端到端无 NMS 变成默认推理头，同时保留准确率略高、需要 NMS 的 one-to-many 头。默认输出约定为 `(N, 300, 6)`，传统头为 `(N, nc + 4, 8400)`；升级时必须同步修改后处理和集成测试。[YOLO26 双头说明](https://docs.ultralytics.com/models/yolo26/#usage-examples)

### 4.6 高阶相关、开放词汇与 NAS 分支

- **YOLOv13：** 用 HyperACE 和 FullPAD 加强跨位置、跨尺度的高阶相关建模，论文报告 `YOLOv13-N` 比 `YOLO11-N` 高 3.0 个 mAP 点、比 `YOLOv12-N` 高 1.5 个点。它是基于 Ultralytics 代码的独立 AGPL-3.0 学术分支，不能因编号更大而视为 YOLO26 的升级版。[论文](https://arxiv.org/abs/2506.17733)、[LICENSE](https://raw.githubusercontent.com/iMoonLab/yolov13/main/LICENSE)
- **YOLOE：** Ultralytics 的开放词汇扩展，可用文本或视觉提示识别训练类别以外的对象；适合探索和半自动标注，但推理成本、类别稳定性和许可证仍需单独验证。[YOLOE 文档](https://docs.ultralytics.com/models/yoloe/)
- **YOLO-NAS：** 通过神经架构搜索优化速度、精度和量化友好性。主要风险不是算法，而是代码、架构和官方预训练权重的条款并不完全相同；闭源采用前必须按具体模型卡审查。[SuperGradients YOLO-NAS](https://github.com/Deci-AI/super-gradients/blob/master/YOLONAS.md)

## 五、收费标准与许可证

### 5.1 Ultralytics 当前价格快照

以下价格来自 2026-08-03 的官方页面，币种为美元，未计税费。平台可能随时调价，应在采购时重新核对。

| 项目 | 公开价格 | 许可证 | 主要内容 | 关键限制 |
|---|---:|---|---|---|
| Free | `$0/月` | AGPL-3.0 | 100 GB 存储、100 个模型、3 个并发云训练、3 个云部署、全部导出格式；注册赠 `$5`，工作邮箱验证后为 `$25` credits | 适合个人、研究和完整开源；不是闭源商业授权 |
| Pro | `$29/席位/月` 或 `$290/席位/年` | AGPL-3.0 | 500 GB、500 个模型、10 个并发训练、10 个部署、最多 5 人协作；每席位每月含 `$30` credits | 购买 Pro 仍受 AGPL-3.0，不自动获得 Enterprise License |
| Enterprise | 定制报价 | Enterprise License | 无限存储/模型/训练/部署、自定义团队、SSO/SAML、RBAC、On-Premise、SLA 与支持 | 年度费用；需联系销售，公开页面无标准价 |
| 云 GPU | `$0.24–$7.39/小时` | 与所用模型许可证分开 | 页面列出 RTX 2000 Ada 至 B300 等 GPU | 训练失败但已经开始计算时，已用时长仍计费 |

来源：[Ultralytics Pricing](https://www.ultralytics.com/pricing)、[Billing & Credits](https://docs.ultralytics.com/platform/account/billing)、[Cloud Training](https://docs.ultralytics.com/platform/train/)

### 5.2 三个容易混淆的费用概念

1. **本地软件费用：** 接受 AGPL-3.0 义务时，可以免费安装、训练、导出和本地运行开源版本；自有硬件、电力和工程人力另计。
2. **平台订阅费：** Free/Pro 支付或消耗的是存储、协作、云训练和部署能力，不改变底层代码与模型的 AGPL-3.0 许可。
3. **闭源商业授权费：** Enterprise License 允许在不履行 AGPL 完整开源要求的情况下集成到闭源、内部或商业系统。官方采用定制年费，不按公开的固定席位价格销售。[Enterprise Software License](https://www.ultralytics.com/legal/enterprise-software-license)

一个 5 人团队购买 Pro 的名义订阅费为 `$145/月`，但项目若闭源或用于内部商业业务，仍需另外确认 Enterprise License。不能把 Pro 订阅当作商业授权替代品。

### 5.3 Ultralytics 官方许可口径

Ultralytics 官方页面明确列出以下 Enterprise 触发项：

- 内部业务工具或私有公司应用；
- 商业产品与服务；
- 闭源软件；
- SaaS、API 或私有云系统；
- 嵌入式硬件、机器人、相机或设备；
- 商业环境中的自训练或微调模型；
- 不完整开源的研发项目。

官方还主张，使用 Ultralytics 代码、模型、架构、训练流程或由其训练出的权重时，要么完整按 AGPL-3.0 开源，要么购买 Enterprise License。[Ultralytics License FAQ](https://www.ultralytics.com/license)

> 法律边界提示：以上是供应商公开口径，不构成法律意见。软件代码是否使整个应用构成衍生作品、自训练权重是否受代码许可证约束，在不同事实和司法辖区下可能存在争议。正式商业发布前应由法务核对实际仓库、依赖、权重来源、训练过程和分发方式。

### 5.4 各系列许可证对照

| 模型或仓库 | 当前主要许可证 | 闭源商业采用判断 |
|---|---|---|
| Darknet YOLOv1–v4 | 自定义 YOLO LICENSE，声明 public domain | 相对宽松，但文本非标准 OSI 许可证，需法务确认 |
| Ultralytics YOLOv5 / v8 / 11 / 26 | AGPL-3.0 或付费 Enterprise | 不采购 Enterprise 时不建议闭源采用 |
| YOLOv6 | GPL-3.0 | 分发闭源软件有明显冲突风险；SaaS 的网络条款弱于 AGPL，但仍需法务审核 |
| YOLOv7 / YOLOv9 原仓库 | GPL-3.0 | 同上 |
| `MultimediaTechLab/YOLO` 新实现 | MIT | 顶层代码宽松；仍需核对预训练权重与依赖 |
| YOLOv10 | AGPL-3.0 | 不建议无商业授权地用于闭源产品 |
| YOLOv12 | AGPL-3.0 | 不建议无商业授权地用于闭源产品 |
| YOLOv13 | AGPL-3.0 | 不建议用于不履行 AGPL 义务的闭源产品 |
| YOLOX | Apache-2.0 | 可作为闭源商业替代，保留许可证与 NOTICE |
| PP-YOLOE / PaddleDetection | Apache-2.0 | 可作为闭源商业替代 |
| RTMDet / MMDetection | Apache-2.0 | 可作为闭源商业替代，需保留许可证与 NOTICE |
| RT-DETR | Apache-2.0 | 可作为闭源商业替代 |
| D-FINE | Apache-2.0 | 可作为闭源商业替代。[LICENSE](https://raw.githubusercontent.com/Peterande/D-FINE/master/LICENSE) |
| RF-DETR N/S/M/L 与核心代码 | Apache-2.0 | 可作为闭源商业替代 |
| RF-DETR XL/2XL 检测 | PML 1.0 | 不是 Apache-2.0，需单独评估商业条款 |
| NanoDet-Plus | Apache-2.0 | 适合资源极紧张的端侧项目 |
| Grounding DINO | Apache-2.0 | 适合开放词汇和自动标注，不是轻量实时检测的直接等价替换 |
| YOLO-NAS | 代码与权重条款分离；官方预训练权重有定制许可 | 不能仅凭框架许可证判断；商业采用前必须核对具体权重 |

## 六、使用方式

### 6.1 最小本地流程

Ultralytics 当前推荐通过 PyPI 安装。PyTorch 会随操作系统和加速后端变化，复杂环境应先按 PyTorch 官方说明安装合适版本，再安装 Ultralytics。[Ultralytics Quickstart](https://docs.ultralytics.com/quickstart/)

```bash
python -m venv .venv

# macOS / Linux
source .venv/bin/activate

# Windows PowerShell
# .venv\Scripts\Activate.ps1

python -m pip install -U pip ultralytics
```

最小预测：

```bash
yolo predict model=yolo26n.pt source=image.jpg
```

```python
from ultralytics import YOLO

model = YOLO("yolo26n.pt")
results = model("image.jpg")
```

### 6.2 自定义数据训练

典型检测数据目录：

```text
dataset/
├── images/
│   ├── train/
│   └── val/
├── labels/
│   ├── train/
│   └── val/
└── data.yaml
```

每个 YOLO 检测标签行为：

```text
class_id center_x center_y width height
```

坐标通常归一化到 `[0, 1]`。`data.yaml` 至少描述训练/验证图像路径与类别：

```yaml
path: /absolute/path/to/dataset
train: images/train
val: images/val
names:
  0: content_block
```

训练、验证、导出：

```bash
yolo detect train model=yolo26n.pt data=dataset/data.yaml epochs=100 imgsz=640
yolo detect val model=runs/detect/train/weights/best.pt data=dataset/data.yaml imgsz=640
yolo export model=runs/detect/train/weights/best.pt format=onnx
yolo export model=runs/detect/train/weights/best.pt format=coreml
```

Python 接口：

```python
from ultralytics import YOLO

model = YOLO("yolo26n.pt")
model.train(data="dataset/data.yaml", epochs=100, imgsz=640)
model.val(data="dataset/data.yaml")
model.export(format="onnx")
```

### 6.3 模型尺寸选择

| 后缀 | 一般定位 | 适用硬件 | 风险 |
|---|---|---|---|
| `n` | 最小、最快 | CPU、移动端、桌面端实时功能 | 小目标和复杂背景精度上限较低 |
| `s` | 轻量平衡 | 消费级 GPU、较强 CPU/NPU | 延迟和内存高于 `n` |
| `m` | 精度与成本平衡 | 独立 GPU、服务器、较强边缘设备 | 不一定适合桌面常驻进程 |
| `l` | 高精度 | 服务器 GPU | 部署成本明显增加 |
| `x` | 最高容量 | 高端 GPU、离线或高价值任务 | 参数、功耗、延迟和许可采购成本最高 |

选择规则不是「越新越大越好」，而是在目标设备上找到满足最低召回率、最大误检率和 p95 延迟约束的最小模型。

### 6.4 导出与部署格式

| 格式 | 主要平台 | 优势 | 注意事项 |
|---|---|---|---|
| PyTorch `.pt` | Python、研究与服务端 | 训练和调试最方便 | 运行时体积大，原生桌面集成弱 |
| ONNX | Windows、macOS、Linux、服务端 | 跨平台、语言绑定多 | 算子、动态形状、NMS 和后处理需要验证 |
| TensorRT | NVIDIA GPU | FP16/INT8 延迟低 | 绑定 NVIDIA、CUDA、TensorRT 版本 |
| Core ML `.mlpackage` | macOS、iOS、iPadOS 等 | Apple 原生，利用 CPU/GPU/ANE | 要在目标 Mac 上验证算子下沉、量化和输出契约 |
| OpenVINO | Intel CPU/GPU/NPU | Intel 平台部署成熟 | 非 Intel 平台收益有限 |
| LiteRT / TFLite | Android、移动与嵌入式 | 移动生态广 | 量化和算子兼容需单独测试 |

## 七、Windows 与 macOS 支持

### 7.1 支持矩阵

| 环节 | Windows | macOS |
|---|---|---|
| 安装 | Python + pip/conda；官方 `ultralytics` 包 | Python + pip/conda；官方 `ultralytics` 包 |
| CPU 推理 | PyTorch、ONNX Runtime、Windows ML | PyTorch、ONNX Runtime、Core ML |
| GPU 训练 | NVIDIA CUDA 是主流；多 GPU 支持成熟 | Apple Silicon 使用 PyTorch MPS；无 CUDA |
| GPU/NPU 推理 | TensorRT、CUDA、Windows ML、DirectML、OpenVINO、QNN 等 | Core ML 自动利用 CPU/GPU/ANE；也可用 ONNX Runtime CoreML EP |
| 原生应用 | C#、C++、WinUI/WPF 可接 Windows ML 或 ONNX Runtime | Swift/Objective-C、AppKit/SwiftUI 可接 Core ML/Vision |
| 推荐交换格式 | ONNX；NVIDIA 固定设备可进一步编译 TensorRT | Core ML；需要一套跨平台模型时保留 ONNX |
| 主要限制 | CUDA、驱动、TensorRT 和显卡代际组合复杂 | MPS 训练算子与 CUDA 不完全等价；Intel Mac 没有 Apple Neural Engine |

### 7.2 Windows 建议

**开发与训练：**

- CPU 可以运行，但自定义训练通常应使用 NVIDIA CUDA GPU。
- AMD、Intel、Qualcomm 等不同硬件的统一推理优先评估 Windows ML，而不是为每家 GPU 手工维护 DirectML 路径。
- DirectML 仍受支持，但 ONNX Runtime 官方已将其置于 sustained engineering，新功能转向 Windows ML。[DirectML EP](https://onnxruntime.ai/docs/execution-providers/DirectML-ExecutionProvider.html)

**部署：**

- Windows ML 以 ONNX Runtime 为核心，可在 x64 和 ARM64 上通过 CPU、GPU、NPU Execution Provider 本地推理；Windows 11 24H2 及兼容驱动可动态获取厂商 EP。[Windows ML 总览](https://learn.microsoft.com/en-us/windows/ai/new-windows-ml/overview)、[Execution Providers](https://learn.microsoft.com/en-us/windows/ai/new-windows-ml/supported-execution-providers)
- NVIDIA 设备固定、追求极致延迟时使用 TensorRT。
- 面向大量未知 PC 硬件分发时，ONNX + Windows ML 的维护成本通常低于硬编码 CUDA 或 DirectML。
- YOLO26 默认无 NMS 输出能减少平台特定后处理，但必须确认导出模型实际采用 one-to-one 头。

### 7.3 macOS 建议

**开发与训练：**

- Ultralytics 官方支持 Apple Silicon MPS 训练，命令参数为 `device=mps`。[Ultralytics MPS Training](https://docs.ultralytics.com/modes/train/#apple-silicon-mps-training)
- PyTorch 的 `mps` 后端通过 Metal Performance Shaders 在 Mac GPU 上执行训练和推理。[PyTorch MPS](https://docs.pytorch.org/docs/stable/notes/mps.html)
- 小型模型和中小数据集适合本机迭代；大规模训练、多模型搜索或需要 CUDA 专用算子时仍应使用 NVIDIA 服务器。

**部署：**

- 原生 macOS 应用优先 Core ML。Apple 官方说明 Core ML 会利用 CPU、GPU 和 Neural Engine，并优化内存与功耗。[Apple Core ML](https://developer.apple.com/documentation/CoreML)
- Ultralytics 可导出 `.mlpackage`，同一模型可用于 iOS、iPadOS、macOS、watchOS、tvOS 和 visionOS。[Ultralytics CoreML Export](https://docs.ultralytics.com/integrations/coreml/)
- 已有 ONNX 流程也可使用 ONNX Runtime CPU 或 CoreML EP。CoreML EP 要求 macOS 10.15 或更高版本，Apple Neural Engine 设备性能更好。[ONNX Runtime CoreML EP](https://onnxruntime.ai/docs/execution-providers/CoreML-ExecutionProvider.html)
- Intel Mac 可以使用 CPU/GPU 路径，但没有 Apple Neural Engine；不能把 Apple Silicon 测试结果外推到 Intel Mac。

### 7.4 跨平台交付建议

```text
训练权重 .pt
    ├── Windows：导出 ONNX → Windows ML / TensorRT / OpenVINO
    └── macOS：导出 Core ML → Swift/Vision/Core ML
               └── 兼容或诊断路径：ONNX Runtime CPU/CoreML EP
```

必须对每个目标产物分别验证：

1. 输入尺寸、颜色顺序、归一化和 letterbox 是否一致；
2. 输出张量是传统 YOLO 候选框还是 YOLO26 端到端最终框；
3. NMS 是否在模型内、运行时内或应用代码内执行；
4. 坐标是否正确还原到原图和系统坐标；
5. FP32、FP16、INT8 或 Core ML 量化后的精度变化；
6. 冷启动、p50/p95 延迟、峰值内存、连续运行温升和功耗。

## 八、竞品与替代者分析

### 8.1 代表性基准

下表均为各项目官方公布的 COCO `AP50-95` 和 NVIDIA T4 TensorRT FP16、batch 1 附近条件。输入分辨率、TensorRT 版本、模型融合和计时范围不同，只能观察量级，不能作为采购排名。正式选型必须在同一设备、同一输入尺寸、同一数据集和同一端到端计时口径重跑。

| 模型 | 输入 | COCO AP50-95 | T4 延迟 | 参数量 | 许可证 |
|---|---:|---:|---:|---:|---|
| YOLO26n | 640 | 40.9 | 1.7 ms | 2.4M | AGPL-3.0 / Enterprise |
| YOLO26s | 640 | 48.6 | 2.5 ms | 9.5M | AGPL-3.0 / Enterprise |
| YOLO26m | 640 | 53.1 | 4.7 ms | 20.4M | AGPL-3.0 / Enterprise |
| D-FINE-N | 未在摘要表统一注明 | 42.8 | 2.12 ms | 4M | Apache-2.0 |
| D-FINE-S | 同上 | 48.5 | 3.49 ms | 10M | Apache-2.0 |
| D-FINE-M | 同上 | 52.3 | 5.62 ms | 19M | Apache-2.0 |
| RF-DETR-N | 384 | 48.4 | 2.3 ms | 30.5M | Apache-2.0 |
| RF-DETR-S | 512 | 53.0 | 3.5 ms | 32.1M | Apache-2.0 |
| RF-DETR-L | 704 | 56.5 | 6.8 ms | 33.9M | Apache-2.0 |
| RF-DETR-XL | 700 | 58.6 | 11.5 ms | 126.4M | PML 1.0 |

来源：[YOLO26 性能表](https://docs.ultralytics.com/models/yolo26/#performance-metrics)、[D-FINE Model Zoo](https://github.com/Peterande/D-FINE#model-zoo)、[RF-DETR Benchmarks](https://github.com/roboflow/rf-detr#benchmarks)

读表结论：

- YOLO26 在参数量和延迟上仍有明显优势，适合 CPU、端侧和小包体积场景。
- RF-DETR 用更高参数量换取较高 COCO AP；Nano 模型也有 30.5M 参数，不能只按 `Nano` 名称理解为超轻量。
- D-FINE 的参数量与 YOLO26 接近，是兼顾 Apache-2.0 和端到端检测的强替代项。
- 公开 COCO AP 不代表 UI 截图、工业缺陷、遥感小目标或自定义单类别任务的优劣。

### 8.2 主要竞品

| 方案 | 技术路线 | 优势 | 劣势 | 最适合 |
|---|---|---|---|---|
| Ultralytics YOLO26 | CNN 为主、端到端双头、多任务 | API 与导出最省工程时间；参数效率高；Windows/macOS 文档完整 | AGPL/Enterprise；升级快；部分能力依赖供应商口径 | 允许开源或愿意采购授权、重视上线速度的团队 |
| RF-DETR | DINOv2 + Detection Transformer | 自定义微调与复杂场景精度强；N–L 为 Apache-2.0；检测和实例分割统一 | 参数量大；XL/2XL 许可证改变；Apple 端部署资料少于 Ultralytics | 闭源商业、高精度、GPU/服务器或较强边缘设备 |
| D-FINE | 实时 DETR + 分布细化 | Apache-2.0；端到端；N/S 参数和延迟有竞争力 | 任务覆盖和工具链不如 Ultralytics；官方训练命令偏研究仓库 | 闭源商业检测、愿意承担少量集成成本 |
| RT-DETRv2/v4 | 实时 DETR | Apache-2.0；论文路线连续；无 NMS | 统一多任务和桌面端导出体验较弱 | 研究、服务器检测、Paddle/PyTorch 团队 |
| RTMDet / MMDetection | 模块化实时 CNN 检测器 | Apache-2.0；检测、实例分割、旋转框齐全；组件可组合 | 配置和依赖体系比 Ultralytics 复杂，端侧导出需更多工程 | 已使用 OpenMMLab、需要可控研究框架或旋转检测的团队 |
| YOLOX | Anchor-free CNN | Apache-2.0；Nano/Tiny；ONNX、ncnn、OpenVINO 成熟 | 模型较旧，官方更新较慢，精度上限落后新模型 | 成熟闭源产品、极小改动维护、资源受限设备 |
| PP-YOLOE | Paddle 工业检测 | Apache-2.0；小目标、旋转框、人车解决方案多 | PyTorch 和 Apple 开发者生态较弱 | Paddle 体系、国产化或行业分析系统 |
| MIT YOLOv7/v9 | CNN + PGI/GELAN | MIT；继承 YOLOv7/v9 论文能力 | 新统一仓库的成熟度和第三方集成少于 Ultralytics | 需要 YOLO 结构又要求宽松许可证的团队 |
| NanoDet-Plus | 超轻量 anchor-free | Apache-2.0；INT8 体积小，ncnn 移动部署成熟 | 精度和任务范围低于新一代模型 | 极小包体、低功耗移动或嵌入式设备 |
| Grounding DINO | 文本—视觉开放词汇 DETR | 可按类别名或描述做零样本检测，适合冷启动和自动标注 | 模型重、延迟高、提示词敏感，不是固定类别实时检测器 | 类别经常变化、数据标注冷启动、开放世界检索 |
| Apple Create ML | Apple 原生训练与 Core ML | Xcode 内置、Core ML 原生、无第三方 YOLO 代码许可 | 仅 Apple 生态，训练控制和跨平台复用较弱 | 纯 macOS/iOS、需求简单、重视原生维护成本 |

### 8.3 替代路线选择

**闭源商业且不采购 Ultralytics Enterprise：**

1. 先用 D-FINE-N/S 和 RF-DETR-N/S 做自有数据对比；
2. 若目标设备很弱，再加入 YOLOX-Nano 或 NanoDet-Plus；
3. 若团队已经使用 Paddle，直接评估 PP-YOLOE+；
4. 需要 YOLOv9 能力时评估 MIT 新实现，但先核对权重与依赖清单。

**macOS 原生部署：**

- Ultralytics 的 Core ML 导出最省集成时间，但需要解决商业许可。
- 许可证宽松的模型通常可以先导出 ONNX，再用 `coremltools` 转换；转换成功不等于全部算子运行在 Neural Engine，必须用 Xcode Performance Report 检查真实设备放置和延迟。
- 若模型替换只为规避 NMS，YOLO26、D-FINE、RF-DETR、RT-DETR 都有端到端路线；但输出张量和后处理约定不能复用旧 YOLO 代码。

## 九、商业模式与竞争格局

### 9.1 Ultralytics 的商业模式

Ultralytics 形成了三层变现结构：

1. **开源获客：** 通过 PyPI、GitHub、文档、预训练权重和社区降低试用成本。
2. **平台订阅与计算：** 通过数据管理、协作、云训练、部署和监控收取席位费与 GPU credits。
3. **Enterprise License：** 对闭源、内部、SaaS、嵌入式和商业部署收取定制年费，并提供 SLA、On-Premise、SSO/RBAC 和支持。

这一模式的优点是开发者覆盖广、从试验到采购的转化路径清晰；缺点是 Free/Pro 与商业许可的界限容易被误解，许可证摩擦会把部分客户推向 Apache-2.0 替代模型。

### 9.2 护城河

- **统一体验：** 同一 API 覆盖多版本、多任务和多导出格式。
- **部署资料：** Windows、Apple、NVIDIA、Intel、移动端和云平台文档齐全。
- **品牌与社区：** Ultralytics 主仓库和 YOLOv5 仓库均有数万 GitHub Stars，形成样例、教程和招聘供给。
- **模型—平台结合：** 数据、训练、部署、监控和许可证由同一供应商提供，采购和支持路径清楚。
- **较低迁移门槛反而扩大生态：** YOLO 标签和 ONNX 格式广泛使用，团队可先采用 Ultralytics，再评估其他模型；这既扩大了 YOLO 格式影响力，也降低了模型本身的锁定强度。

### 9.3 竞争压力

- Apache-2.0 的实时 DETR 在精度和许可证上同时施压。
- 端到端无 NMS 已不是独占能力，YOLOv10、RT-DETR、D-FINE、RF-DETR 都能减少传统后处理。
- YOLOv8、YOLO11 没有正式论文，企业需要自行承担更高的技术尽调成本。
- 高频版本更新提高营销热度，也增加权重、输出格式、增强参数和部署产物的回归成本。
- 云平台和模型权重都能被替代，长期定价能力主要来自 Enterprise 支持、合规和部署效率，而不是单一网络结构。

## 十、催化剂、风险与观察指标

### 10.1 正向催化剂

- YOLO26 论文在 2026 年 6 月发布，提高了架构和训练配方的可审查性。
- YOLO26 增加语义分割和深度估计，扩大单一平台的任务范围。
- 官方路线图计划在 2026 年 9 月发布 YOLO27，并扩展双目 3D 感知；这是预期，不是已交付能力。[Ultralytics Roadmap](https://www.ultralytics.com/roadmap)
- Windows ML 将 ONNX Runtime 与多厂商 GPU/NPU Execution Provider 统一，降低 Windows 端侧部署成本。
- Apple Core ML 与计划中的 Core AI 导出继续扩大 Apple 设备覆盖，但未来路线图不能替代当前 Core ML 验证。

### 10.2 主要风险

| 风险 | 概率 | 影响 | 应对 |
|---|---|---|---|
| AGPL 与闭源商业模式冲突 | 高 | 高 | 立项前决定完整开源、采购 Enterprise 或选择宽松许可证替代项 |
| 权重许可证与代码许可证不一致 | 中 | 高 | 保存权重下载页、哈希、条款快照和训练来源；逐个模型核对 |
| 不可信 `.pt` 权重触发 Python 反序列化风险 | 中 | 高 | 只从可信来源获取并校验哈希；隔离转换环境；分发优先使用 ONNX/Core ML 等非 Python 运行时产物 |
| 厂商基准不可直接比较 | 高 | 中 | 在同一设备、同一数据、同一输入和端到端计时口径复测 |
| 新版本输出契约变化 | 高 | 高 | 固定版本；保存 golden images；对预处理、输出、NMS、坐标还原做回归测试 |
| MPS/Core ML/Windows ML 算子不兼容 | 中 | 高 | 导出后在目标系统真实运行，检查 fallback、延迟、内存和精度 |
| 自有数据域偏移或标注错误 | 高 | 高 | 独立人工验证、分组指标、错误样本复核；模型升级不能替代数据修正 |
| 供应商平台锁定 | 中 | 中 | 保留原始数据、标准标签、独立训练日志和 ONNX/Core ML 产物 |
| 路线图延期或改变 | 中 | 中 | 只基于已发布稳定版做项目承诺，未来能力列为可选催化剂 |

### 10.3 持续观察指标

- Ultralytics Enterprise 报价结构是否更透明，是否区分项目、组织、设备数或收入规模。
- YOLO26 在独立复现中的 CPU、Core ML、Windows ML 延迟，而非仅 T4 TensorRT。
- RF-DETR Apache 模型与 PML Plus 模型的边界是否继续变化。
- D-FINE、RT-DETR、MIT YOLOv7/v9 的维护活跃度和跨平台导出成熟度。
- YOLO27 是否按期发布，3D 能力是否有论文、权重、导出和许可证完整说明。
- Apple Core AI `.aimodel` 与 Windows ML 新 EP 对实际桌面部署成本的影响。

## 十一、选型建议

### 11.1 按业务条件选择

| 条件 | 首选 | 备选 | 原因 |
|---|---|---|---|
| 个人、教学、完整开源 | YOLO26n/s | YOLOv8n/s | 上手快、资料全，AGPL 义务可接受 |
| 闭源商业，愿意付费 | YOLO26 + Enterprise | YOLO11 + Enterprise | 工程时间最少，支持和多平台导出完整 |
| 闭源商业，不接受定制授权 | D-FINE-N/S | RF-DETR-N/S、RT-DETR、YOLOX | Apache-2.0，避免 AGPL 主体风险 |
| Windows NVIDIA 固定设备 | YOLO26 ONNX/TensorRT | D-FINE TensorRT | TensorRT 延迟和工具成熟 |
| Windows 混合硬件分发 | ONNX + Windows ML | OpenVINO、供应商 EP | 同一 ONNX API 覆盖 CPU/GPU/NPU |
| macOS 原生应用 | YOLO26 Core ML，前提是许可合规 | 宽松模型转 Core ML | Swift/Core ML 集成与 ANE 利用更自然 |
| 极低资源移动端 | NanoDet-Plus、YOLOX-Nano | YOLO26n 量化 | 体积与运行时成熟度优先 |
| 高精度 GPU 检测 | RF-DETR、D-FINE | YOLO26m/l | 较高 COCO AP，但需接受参数量和集成成本 |
| 多任务统一平台 | YOLO26 | RF-DETR + 其他模型组合 | YOLO26 的任务覆盖与统一 API 更完整 |

### 11.2 采购决策门

在模型训练前完成许可证判断，避免训练完成后才发现无法分发：

```text
项目是否完整按 AGPL-3.0 开源？
├── 是：可直接评估 Ultralytics Free / Pro / 本地开源版本
└── 否：是否愿意购买 Enterprise？
    ├── 是：获取书面报价与适用范围，再评估 YOLO26
    └── 否：只评估 MIT / Apache-2.0 等宽松路线，并逐项核对权重
```

### 11.3 技术 PoC 建议

只做一轮三模型对比，不进行大规模架构搜索：

1. 固定一份独立人工标注验证集，禁止用训练来源或自动标签当正式验收集；
2. 选择 `YOLO26n`、`D-FINE-N`、`RF-DETR-N`；当前已有稳定 YOLOv8n 时把它作为第四个基线；
3. 使用相同训练/验证划分，记录各自最佳 checkpoint 与完整配置；
4. 在实际 Windows 或 Mac 上测预处理、推理、后处理全流程 p50/p95；
5. 统计整体、小目标、边缘截断、暗色主题、不同分辨率等分组指标；
6. 只有当替代模型在验收指标、许可和维护成本上同时更优时才迁移。

## 十二、对当前项目的判断

当前仓库不是通用 Agent 项目，而是 macOS 截图采集、DOM 生成标签、YOLOv8n 训练、ONNX/Core ML 导出和 macOS 端侧检测流程。项目依赖和入口已经明确固定：

- [`pyproject.toml`](../pyproject.toml) 使用 `ultralytics>=8.2`、ONNX Runtime 和仅 Darwin 安装的 `coremltools`；
- [`README.md`](../README.md) 明确训练 YOLOv8n，并导出固定 `[1, 3, 800, 1344]` 输入的 ONNX / Core ML；
- [`model_pipeline.py`](../src/feed_card_dataset/model_pipeline.py) 默认 `yolov8n.pt`、`device=mps`，ONNX 使用 opset 17，Core ML 导出包含 NMS。

### 12.1 当前评级：维持 YOLOv8n，暂不换模

原因：

1. 这是单类别 UI 内容块检测，当前网络容量不是已经证明的瓶颈；
2. YOLO26 默认输出和当前 YOLOv8 后处理不同，升级会影响 ONNX/Core ML 输出契约、NMS 和 macOS 集成；
3. 当前最优先事项是修复语义标签并建立独立人工验证集，不能用新模型掩盖数据问题；
4. 当前项目按个人使用与开源定位时可接受 AGPL；若改为闭源收费分发，必须在发布前购买 Enterprise 或迁移到宽松许可证模型；
5. YOLOv8n 已有训练、导出和真实截图验证代码，保留它作为基线的成本最低。

### 12.2 何时评估 YOLO26

满足以下条件后再增加一次对照实验：

- 独立人工验证集已经冻结；
- YOLOv8n 的 precision、recall、`mAP50-95`、分组漏检和 p95 延迟已经在目标 Mac 上记录；
- 能接受 YOLO26 的 AGPL / Enterprise 条款；
- 计划利用无 NMS、CPU 提速、语义分割或深度估计中的至少一项，而不是只追逐版本号。

PoC 时保留 `YOLOv8n` 生产路径，只新增一次离线 `YOLO26n` 导出和相同图像对比。若没有达到预先定义的精度或延迟增益，不迁移。

### 12.3 闭源商业化替代顺序

若未来不愿购买 Ultralytics Enterprise：

1. **D-FINE-N：** 参数量和 T4 延迟与轻量 YOLO 接近，Apache-2.0，是第一替代候选；
2. **RF-DETR-N：** 精度潜力较高，但参数量约 30.5M，需要验证 Core ML 包体积、内存和延迟；
3. **YOLOX-Nano：** 性能较旧，但迁移思路接近 YOLO，Apache-2.0，适合端侧资源紧张场景；
4. **Apple Create ML：** 仅在长期确定为纯 Apple 平台且任务简单时评估。

YOLO 标签可以继续作为数据交换格式，但训练增强、输入画布、输出张量、损失函数和后处理需要分别适配。不能假设「能读取 YOLO 标签」就代表模型可无成本替换。

## 十三、最终结论

YOLO 仍是实时视觉工程的优先入口，Ultralytics 在开发体验、任务覆盖和跨平台导出方面保持领先，因此技术生态评级为「增持」。但其商业许可与平台订阅分离、Enterprise 价格不公开，闭源商业采购评级为「审慎增持」。

2026 年的竞争重点已经从「单阶段 YOLO 对两阶段检测器」转向三件事：

1. 端到端无 NMS 是否真正降低目标硬件上的总延迟；
2. 多任务与部署工具能否减少工程和运维成本；
3. 模型、权重和运行时许可证是否支持预期商业模式。

对新建开源项目，YOLO26 是合理默认候选；对闭源商业项目，先做许可证决策，再在 YOLO26 Enterprise 与 Apache-2.0 的 D-FINE、RF-DETR、RT-DETR、YOLOX、PP-YOLOE 之间选择。对当前项目，最有价值的行动不是立即换模型，而是维持 YOLOv8n 基线，完成数据修正与独立人工验收，再进行一次受控的 YOLO26n / D-FINE-N 对照。

## 十四、主要来源

### 14.1 论文

- [YOLOv1：You Only Look Once](https://openaccess.thecvf.com/content_cvpr_2016/papers/Redmon_You_Only_Look_CVPR_2016_paper.pdf)
- [YOLOv2 / YOLO9000](https://arxiv.org/abs/1612.08242)
- [YOLOv3](https://arxiv.org/abs/1804.02767)
- [YOLOv4](https://arxiv.org/abs/2004.10934)
- [YOLOv6](https://arxiv.org/abs/2209.02976)
- [YOLOv7](https://arxiv.org/abs/2207.02696)
- [YOLOv9](https://arxiv.org/abs/2402.13616)
- [YOLOv10](https://arxiv.org/abs/2405.14458)
- [YOLOv12](https://arxiv.org/abs/2502.12524)
- [YOLOv13](https://arxiv.org/abs/2506.17733)
- [YOLO26](https://arxiv.org/abs/2606.03748)
- [YOLOX](https://arxiv.org/abs/2107.08430)
- [PP-YOLOE](https://arxiv.org/abs/2203.16250)
- [RT-DETRv2](https://arxiv.org/abs/2407.17140)
- [RTMDet](https://arxiv.org/abs/2212.07784)
- [Grounding DINO](https://arxiv.org/abs/2303.05499)
- [RF-DETR](https://arxiv.org/abs/2511.09554)

### 14.2 官方产品、平台与运行时

- [Ultralytics Models](https://docs.ultralytics.com/models/)
- [Ultralytics YOLO26](https://docs.ultralytics.com/models/yolo26/)
- [Ultralytics Quickstart](https://docs.ultralytics.com/quickstart/)
- [Ultralytics Pricing](https://www.ultralytics.com/pricing)
- [Ultralytics Billing & Credits](https://docs.ultralytics.com/platform/account/billing)
- [Ultralytics License](https://www.ultralytics.com/license)
- [Ultralytics Enterprise Terms](https://www.ultralytics.com/legal/enterprise-software-license)
- [Ultralytics Roadmap](https://www.ultralytics.com/roadmap)
- [Windows ML](https://learn.microsoft.com/en-us/windows/ai/new-windows-ml/overview)
- [ONNX Runtime Execution Providers](https://onnxruntime.ai/docs/execution-providers/)
- [Apple Core ML](https://developer.apple.com/documentation/CoreML)
- [PyTorch MPS](https://docs.pytorch.org/docs/stable/notes/mps.html)

### 14.3 官方代码仓库

- [Ultralytics](https://github.com/ultralytics/ultralytics)
- [Darknet](https://github.com/pjreddie/darknet)
- [YOLOv4 Darknet](https://github.com/AlexeyAB/darknet)
- [YOLOv6](https://github.com/meituan/YOLOv6)
- [YOLOv7](https://github.com/WongKinYiu/yolov7)
- [YOLOv9](https://github.com/WongKinYiu/yolov9)
- [MIT YOLOv7 / YOLOv9](https://github.com/MultimediaTechLab/YOLO)
- [YOLOv10](https://github.com/THU-MIG/yolov10)
- [YOLOv12](https://github.com/sunsmarterjie/yolov12)
- [YOLOv13](https://github.com/iMoonLab/yolov13)
- [YOLOX](https://github.com/Megvii-BaseDetection/YOLOX)
- [PaddleDetection / PP-YOLOE](https://github.com/PaddlePaddle/PaddleDetection)
- [RT-DETR](https://github.com/lyuwenyu/RT-DETR)
- [RTMDet / MMDetection](https://github.com/open-mmlab/mmdetection/tree/main/configs/rtmdet)
- [D-FINE](https://github.com/Peterande/D-FINE)
- [RF-DETR](https://github.com/roboflow/rf-detr)
- [NanoDet](https://github.com/RangiLyu/nanodet)
- [Grounding DINO](https://github.com/IDEA-Research/GroundingDINO)

## 十五、免责声明

本文用于技术选型和商业尽调，不构成证券、财务或法律意见。公开基准多由模型作者或供应商测得，测试条件不完全一致；价格、许可证、路线图和平台能力以采购与发布当日的官方条款为准。商业发布前应由法务审查具体代码版本、预训练权重、自训练权重、依赖、分发方式和最终用户条款。
