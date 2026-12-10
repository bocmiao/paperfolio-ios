# 人像和混排页面滤镜对照

手动运行 `Compare portrait filter quality`。工作流将固定基线 `e9aad6b571cb376134cafb063c8767ac1076ca9e` 和手动选择的提交检出到两个独立目录。两边都编译本次所选提交中的同一套测试工具，分别链接各自的 FlatlyCore。全过程使用 macOS 和 Apple 图像框架，无需开发者签名。

## 样本

在 `samples.tsv` 中逐行写入样本名、下载文件的 SHA-256 和公开 HTTPS 地址，三列以制表符分隔。样本名以英文字母或数字开头，可包含短横线、下划线，最长 80 个字符，忽略大小写后需唯一。允许空行、以 # 开头的注释和可选表头。请仅使用已核实可作本次对照的成人素材。清单和脚本公开可见，不要写入访问凭据、私人链接或个人文档。

下载在临时目录中仅执行一次。curl 只接受 HTTPS，单文件限制为 50 MiB。下载后校验原始文件的 SHA-256。Swift 通过 ImageCodec 按 EXIF 方向解码，最长边不超过 1100 px，在白底上转换为 sRGB。两版逐一调用 PageRenderer.render，不做自动裁边、额外 JPEG 编码或文字提取。没有运行相机、导出压缩或打印流程。

## 结果

工作流只上传 `portrait-comparison-<运行编号>` 下的 `portraits.zip.cms`，保留 3 天。加密仅使用仓库变量 `PAPERFOLIO_ARTIFACT_CERT` 中交付接收方的公钥证书。原始下载、单张 PNG 和未加密 ZIP 均不作为工作流附件。使用与原扫描对照任务相同的接收方环境解封，保持照片和结果的内部测试用途。

归档顶层 `revisions.txt` 标明实际提交，[SOURCES.md](SOURCES.md) 保留素材来源、作者和许可。两版结果位于 `base/<样本名>/` 与 `current/<样本名>/`。

| 文件 | 处理方式 |
| --- | --- |
| original.png | 标准化后的无滤镜参照 |
| color.png | 智能增强 |
| enhanceAndSharpen.png | 增强并锐化 |
| lightText.png | 浅字增强 |
| shadowsBrightness.png | 原图叠加强去阴影、标准增亮 |
| grayscale.png | 灰度 |
| mixed-original.png | 1100 × 780 模拟资料卡，左上按原比例完整放入照片，右下是红色测试印记 |
| mixed-enhanceAndSharpen.png | 同一张资料卡经过增强并锐化 |
| measurements.json | 输入摘要、尺寸、各文件字节数、PNG 摘要、重开后 sRGB 像素摘要和混排区域坐标 |

`mixedRegions` 的 `photo`、`text`、`fineText`、`stamp`、`paper` 分别指完整照片区域、正文、细字、红印、空白纸面。坐标以左上角为原点，单位为像素，顺序为 [x, y, 宽, 高]。`photo` 可能包含背景和衣物。需要评价面部时请进一步选取对应区域。

每张 PNG 会经 ImageIO 重新打开。两版必须使用相同的样本 SHA-256、未滤镜照片和模拟资料卡像素摘要及版面区域。缺少文件、图像尺寸错误或参照不一致都会停止上传。脚本仅检查输入一致性和输出完整性，图像质量由对照结果另行评估。

## 本地复跑

在 macOS 上从所选提交的根目录运行以下命令。需要两份源码和 Xcode 26，环境变量 BASE 指向固定基线的独立、干净检出目录。结果写入临时目录。务必把输入和明文结果留在仓库外。

```bash
set -euo pipefail
umask 077
export FLATLY_SKIP_PENCILKIT=1
test "$(git -C "$BASE" rev-parse HEAD)" = e9aad6b571cb376134cafb063c8767ac1076ca9e
tool=scripts/portrait-benchmark
tmp=$(mktemp -d)
python3 "$tool/samples.py" check
python3 "$tool/samples.py" fetch "$tmp/inputs"
mkdir -p "$BASE/$tool"
cp "$tool/Package.swift" "$BASE/$tool/"
cp -R "$tool/Sources" "$BASE/$tool/"
swift run -c release --package-path "$BASE/$tool" PortraitBenchmark "$tmp/inputs" "$tmp/results/base"
swift run -c release --package-path "$tool" PortraitBenchmark "$tmp/inputs" "$tmp/results/current"
python3 "$tool/samples.py" compare "$tmp/results"
printf '%s\n' "$tmp/results"
```
