# Python 项目打包、可编辑安装与命令行入口

本文以当前项目的 `feed_card_dataset.egg-info` 为例，说明 Python 项目如何通过 `pyproject.toml` 描述包信息、如何借助 `pip` 和 `setuptools` 完成安装，以及终端中的 `feed-card-collect` 等命令如何映射到普通 Python 函数。

## 1. `feed_card_dataset.egg-info` 是什么

`feed_card_dataset.egg-info` 是 Python 打包工具生成的项目元数据目录，通常由以下操作产生：

```bash
python -m pip install -e .
```

旧式项目也可能通过以下命令生成：

```bash
python setup.py egg_info
```

当前项目使用现代的 `pyproject.toml` 配置，不需要直接调用 `setup.py`。

`egg-info` 不是业务代码，也不是可直接执行的程序。它用于记录项目的名称、版本、依赖、文件清单和命令行入口，让构建工具及安装器能够识别这个 Python 项目。

当前目录为：

```text
src/feed_card_dataset.egg-info/
```

其中通常包含：

| 文件 | 作用 |
|---|---|
| `PKG-INFO` | 记录项目名称、版本、说明、Python 版本要求等信息 |
| `requires.txt` | 记录第三方依赖 |
| `entry_points.txt` | 记录命令行入口等 Entry Point |
| `SOURCES.txt` | 记录构建发行包时包含的文件 |
| `top_level.txt` | 记录可导入的顶层 Python 包 |
| `dependency_links.txt` | 旧式依赖链接信息，现代项目中通常为空 |

可以把这个目录理解为项目的「登记信息」。它告诉 Python 工具链：

- 这个项目叫什么；
- 当前版本是什么；
- 运行时依赖哪些包；
- 哪些源码属于这个项目；
- 安装后需要提供哪些终端命令；
- 代码可以通过哪个顶层包名导入。

## 2. 完整工作流程

当前项目从配置到执行命令的流程如下：

```text
pyproject.toml
      ↓
pip 读取项目配置
      ↓
setuptools 识别、构建并登记项目
      ↓
生成 egg-info 等项目元数据
      ↓
pip 在当前 Python 环境中安装项目
      ↓
pip 为 [project.scripts] 创建命令启动脚本
      ↓
执行命令时导入指定模块并调用指定函数
```

其中涉及三个主要角色：

| 角色 | 作用 |
|---|---|
| `pyproject.toml` | 描述项目、依赖、构建方式、源码位置和命令入口 |
| `setuptools` | 按照配置识别 Python 包并生成构建结果和元数据 |
| `pip` | 发起安装、安装依赖，并在 Python 环境中创建命令启动脚本 |

可以把 `pip` 理解为安装器，把 `setuptools` 理解为构建工具。

## 3. `pyproject.toml` 如何描述项目

### 3.1 指定构建工具

当前项目包含：

```toml
[build-system]
requires = ["setuptools>=68"]
build-backend = "setuptools.build_meta"
```

这段配置表示：

- 构建当前项目需要 `setuptools>=68`；
- Python 构建前端应调用 `setuptools.build_meta` 完成构建；
- `pip` 不需要依赖项目中的 `setup.py` 才能安装项目。

### 3.2 声明项目信息

当前项目的主要信息为：

```toml
[project]
name = "feed-card-dataset"
version = "0.1.0"
description = "Build YOLO datasets from synchronized Chrome screenshots and DOM geometry."
readme = "README.md"
requires-python = ">=3.10"
dependencies = [
  "Pillow>=9.1",
]
```

它表示：

- 项目发行名称是 `feed-card-dataset`；
- 当前版本是 `0.1.0`；
- 要求 Python 3.10 或更高版本；
- 运行时依赖 `Pillow>=9.1`；
- `README.md` 作为项目说明。

这些信息会进入生成的项目元数据，并由 `pip` 用于依赖解析和安装管理。

### 3.3 指定源码位置

当前项目采用常见的 `src` 目录布局：

```toml
[tool.setuptools]
package-dir = {"" = "src"}

[tool.setuptools.packages.find]
where = ["src"]
```

对应源码目录为：

```text
src/feed_card_dataset/
```

这两段配置告诉 `setuptools`：需要从 `src/` 下查找 Python 包，而不是从仓库根目录查找。

### 3.4 包含非 Python 文件

当前项目还声明：

```toml
[tool.setuptools.package-data]
feed_card_dataset = ["dom_extractor.js"]
```

它表示 `dom_extractor.js` 虽然不是 `.py` 文件，但仍然属于 `feed_card_dataset` 包，构建和安装时需要包含。

## 4. 项目名、包名和命令名的区别

Python 项目中经常同时出现项目发行名称、Python 包名和终端命令名。三者用途不同，不要求完全一致。

当前项目包含：

| 类型 | 当前名称 | 用途 |
|---|---|---|
| 项目发行名称 | `feed-card-dataset` | 供 `pip` 安装、查询和卸载 |
| Python 包名 | `feed_card_dataset` | 供 Python 代码执行 `import` |
| 终端命令名 | `feed-card-collect` 等 | 供 Shell 直接执行 |

项目发行名称来自：

```toml
[project]
name = "feed-card-dataset"
```

因此可以使用：

```bash
python -m pip show feed-card-dataset
python -m pip uninstall feed-card-dataset
```

Python 包名来自源码目录：

```text
src/feed_card_dataset/
```

因此代码中使用：

```python
import feed_card_dataset
```

Python 标识符不能包含连字符，所以导入包通常使用下划线。项目发行名称和终端命令则经常使用连字符，以便阅读。

## 5. `[project.scripts]` 如何生成终端命令

当前项目在 `pyproject.toml` 中声明：

```toml
[project.scripts]
feed-card-collect = "feed_card_dataset.collector:main"
feed-card-capture = "feed_card_dataset.capture:main"
feed-card-label = "feed_card_dataset.yolo_labels:main"
```

通用格式为：

```toml
命令名 = "Python包.模块:函数"
```

以第一条为例：

```text
feed-card-collect = "feed_card_dataset.collector:main"
        │                        │             │
        │                        │             └─ 调用 main() 函数
        │                        └─ 导入 collector.py 模块
        └─ 在终端中生成的命令名
```

安装完成后，三个命令分别映射到：

| 终端命令 | Python 调用目标 |
|---|---|
| `feed-card-collect` | `feed_card_dataset.collector.main()` |
| `feed-card-capture` | `feed_card_dataset.capture.main()` |
| `feed-card-label` | `feed_card_dataset.yolo_labels.main()` |

生成的 `entry_points.txt` 也会记录这些映射：

```ini
[console_scripts]
feed-card-capture = feed_card_dataset.capture:main
feed-card-collect = feed_card_dataset.collector:main
feed-card-label = feed_card_dataset.yolo_labels:main
```

`egg-info` 只负责保存这份登记信息。真正创建可执行命令的是安装器。

## 6. 命令启动脚本的原理

安装项目后，`pip` 会在当前 Python 环境的可执行目录中创建启动脚本。

如果项目安装在虚拟环境 `.venv` 中，macOS 或 Linux 下通常会生成：

```text
.venv/bin/feed-card-collect
.venv/bin/feed-card-capture
.venv/bin/feed-card-label
```

Windows 下通常会生成到：

```text
.venv\Scripts\
```

以 `feed-card-collect` 为例，启动脚本在概念上相当于：

```python
import sys
from feed_card_dataset.collector import main

sys.exit(main())
```

因此，在终端执行：

```bash
feed-card-collect
```

本质上是：

1. 启动安装该项目时使用的 Python 解释器；
2. 导入 `feed_card_dataset.collector`；
3. 找到其中的 `main` 函数；
4. 执行 `main()`；
5. 将 `main()` 的返回值作为程序退出状态。

命令行参数仍然保存在 `sys.argv` 中。项目中的 `main()` 可以使用 `argparse` 等方式读取参数。

## 7. `python -m pip install -e .` 的含义

推荐安装命令为：

```bash
python -m pip install -e .
```

每个部分的含义如下：

| 部分 | 含义 |
|---|---|
| `python -m pip` | 使用当前 Python 解释器对应的 `pip` |
| `install` | 安装一个 Python 项目或依赖 |
| `-e` | 使用 editable，即可编辑安装 |
| `.` | 安装当前目录中的项目 |

推荐使用 `python -m pip`，而不是直接使用 `pip`，原因是系统中可能同时存在多个 Python 和 `pip`。前一种写法能够明确要求当前 `python` 执行它对应的 `pip` 模块。

### 7.1 什么是可编辑安装

普通安装通常将项目代码复制或构建到 Python 环境中。可编辑安装则让 Python 环境引用当前工作目录中的源码。

因此，修改：

```text
src/feed_card_dataset/collector.py
```

通常不需要重新安装。下一次执行：

```bash
feed-card-collect
```

就会使用修改后的源码。

如果修改了以下内容，则应重新执行安装：

- `pyproject.toml` 中的项目依赖；
- `[project.scripts]` 中的命令入口；
- Python 包目录结构；
- 构建工具配置；
- 需要随包安装的非 Python 文件。

## 8. 为什么不直接执行 `.py` 文件

可以直接运行源码文件：

```bash
python src/feed_card_dataset/collector.py
```

但这种方式存在一些限制：

- 需要知道源码文件的具体位置；
- 从其他目录执行不方便；
- 某些包内导入可能因为运行方式不同而失败；
- 命令名称会和源码目录结构绑定；
- 使用者必须了解项目内部代码组织。

注册命令后，可以在虚拟环境激活期间从任意目录执行：

```bash
feed-card-collect --help
```

使用者不需要知道命令对应哪个 `.py` 文件。

## 9. `python -m` 是另一种标准执行方式

Python 还支持按照模块名执行代码：

```bash
python -m feed_card_dataset.collector
```

这种方式要求模块中存在类似代码：

```python
if __name__ == "__main__":
    raise SystemExit(main())
```

当前项目的三个模块都包含 `main()` 函数和 `if __name__ == "__main__"` 入口，因此既可以通过安装后的命令执行，也可以通过模块方式执行：

```bash
python -m feed_card_dataset.collector
python -m feed_card_dataset.capture
python -m feed_card_dataset.yolo_labels
```

两种方式的主要区别是：

| 方式 | 特点 |
|---|---|
| `feed-card-collect` | 面向日常使用，命令短，不暴露内部模块名 |
| `python -m feed_card_dataset.collector` | 面向 Python 模块执行，不依赖额外的命令名 |
| `python src/feed_card_dataset/collector.py` | 直接执行文件，容易受到工作目录和包导入方式影响 |

## 10. 推荐的实际操作

### 10.1 创建虚拟环境

```bash
python -m venv .venv
```

虚拟环境用于隔离当前项目的 Python 解释器、依赖和命令，避免影响系统 Python 或其他项目。

### 10.2 激活虚拟环境

macOS 或 Linux：

```bash
source .venv/bin/activate
```

Windows PowerShell：

```powershell
.venv\Scripts\Activate.ps1
```

### 10.3 以可编辑模式安装项目

```bash
python -m pip install -e .
```

这一步会：

1. 读取 `pyproject.toml`；
2. 准备 `setuptools` 构建环境；
3. 读取项目元数据；
4. 安装 `Pillow>=9.1` 等依赖；
5. 让当前 Python 环境能够导入 `feed_card_dataset`；
6. 创建三个命令启动脚本。

### 10.4 验证项目是否已安装

```bash
python -m pip show feed-card-dataset
```

### 10.5 查看命令位置

```bash
command -v feed-card-collect
command -v feed-card-capture
command -v feed-card-label
```

在已激活的虚拟环境中，结果通常指向：

```text
项目目录/.venv/bin/feed-card-collect
```

### 10.6 查看命令帮助

```bash
feed-card-collect --help
feed-card-capture --help
feed-card-label --help
```

当前三个命令的用途是：

| 命令 | 用途 |
|---|---|
| `feed-card-collect` | 按 URL 清单完成导航、滚动、截图、标签转换和审核图生成 |
| `feed-card-capture` | 调试单个 Chrome 窗口的同步截图和 DOM 提取 |
| `feed-card-label` | 将已有截图和 DOM 元数据转换为 YOLO 标签 |

### 10.7 退出虚拟环境

```bash
deactivate
```

## 11. 为什么可能出现「找不到命令」

如果执行：

```bash
feed-card-collect
```

出现 `command not found`，通常有以下原因：

1. 尚未执行 `python -m pip install -e .`；
2. 项目安装在虚拟环境中，但虚拟环境尚未激活；
3. 安装项目和执行命令时使用了不同的 Python 环境；
4. 修改了 `[project.scripts]`，但没有重新安装；
5. Python 环境的可执行目录没有加入 `PATH`。

本次讨论期间检查当前终端环境时，`command -v feed-card-collect` 和 `python -m pip show feed-card-dataset` 均未返回结果，说明该项目当时尚未安装到当前终端正在使用的 Python 环境中。

可以按以下顺序排查：

```bash
which python
python -m pip --version
python -m pip show feed-card-dataset
command -v feed-card-collect
```

如果使用项目虚拟环境，则先执行：

```bash
source .venv/bin/activate
python -m pip install -e .
```

## 12. `egg-info` 能否删除

可以删除。`egg-info` 是安装或构建过程生成的元数据，不是业务源码。

删除：

```text
src/feed_card_dataset.egg-info/
```

通常不会导致源码丢失。下次执行安装或构建命令时会重新生成：

```bash
python -m pip install -e .
```

因为它属于生成物，通常应加入 `.gitignore`：

```gitignore
*.egg-info/
```

删除后，在重新安装前可能缺少部分项目登记信息。因此，如果当前虚拟环境依赖这次可编辑安装，删除后建议重新执行安装命令。

## 13. `.egg-info` 与 `.dist-info` 的区别

两者都用于保存项目元数据，但常见位置和产生方式不同：

| 目录 | 常见情况 |
|---|---|
| `.egg-info` | `setuptools` 在源码、开发安装或旧式安装流程中生成 |
| `.dist-info` | wheel 按现代安装规范安装后生成在 `site-packages` 中 |

例如，正式安装 wheel 后，Python 环境中可能出现：

```text
feed_card_dataset-0.1.0.dist-info/
```

`egg-info` 的名称来自 Python 早期的 Egg 打包格式。虽然现代项目通常使用 wheel，`setuptools` 的部分源码分析和可编辑安装流程仍会生成 `.egg-info`。

## 14. 核心理解

这套机制并不是让 `egg-info` 直接执行命令，而是按以下职责分工工作：

1. `pyproject.toml` 声明项目是什么、依赖什么、源码在哪里，以及提供哪些命令；
2. `setuptools` 读取配置，识别 Python 包并生成项目元数据；
3. `egg-info` 保存项目名称、版本、依赖和命令入口等登记信息；
4. `pip` 安装项目，并根据 `[project.scripts]` 创建命令启动脚本；
5. 命令启动脚本导入指定 Python 模块并调用指定函数；
6. 可编辑安装让这些命令直接使用工作目录中的最新源码。

因此：

```bash
feed-card-collect
```

并不是在执行 `feed_card_dataset.egg-info`，而是在执行 `pip` 安装时生成的启动脚本。这个启动脚本最终调用：

```python
feed_card_dataset.collector.main()
```
