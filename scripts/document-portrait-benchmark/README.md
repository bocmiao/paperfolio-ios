# 中文证件实拍滤镜对照

用 macOS 上的 FlatlyCore 对照固定基线 `8a2602c7af6a375a3d6b48574c2a12f203fd3cfb` 与本次选定的提交。两端都调用正式的 `PageRenderer.render`，选择标准采集质量、原图和增强并锐化。关闭额外调整、裁边、展平和签名，保留同一套局部测量坐标。全程不运行 OCR。

## 准备样本

在本目录放置 UTF-8 的 `cn.tsv`。每行按制表符依次填写样本名、原文件 SHA-256、HTTPS 直链、可选顺时针角度。首行可写 `name`、`sha256`、`url`、`clockwiseDegrees`，空行及 `#` 开头的行会跳过。

- 样本名限 1 至 80 位 ASCII 字母、数字、下划线和连字符，以字母或数字开头，忽略大小写后不可重复。
- 仅使用获准处理且可公开列出来源的样本。公开仓库中不要放个人证件、未公开的原始照片、带访问凭证的地址或解密密钥。用同目录的 `SOURCES.md` 记录出处和许可。
- 先校正 EXIF 方向，再按清单顺时针转 0、90、180 或 270 度，默认 0。对缺少方向标签或拍摄时证件本身横放的图片，应人工核对文字方向并补填角度。
- 下载前可在仓库根目录执行 `python3 scripts/document-portrait-benchmark/samples.py check`。工作流按顺序下载并核验原文件字节，连续 Wikimedia 请求之间留出 3 秒，对 429 和部分暂时性错误进行有限重试。

## 运行与核对

手动运行 `.github/workflows/document-portrait-quality.yml`。需有项目的公开接收证书变量 `PAPERFOLIO_ARTIFACT_CERT`。两个版本复用同一份工具源码，Swift 以 Release 模式编译。

1. 基线执行 `prepare`，仅在此阶段用 ImageIO 和 FlatlyCore 转正、按比例缩小至最长边不超过 2300 像素。小图不放大。统一为白底、不透明 sRGB，再用无损 PNG 固定输入。
2. 两端分别执行 `render`，逐张检查原图模式是否保持准备好的像素，再输出增强并锐化结果。工作流的 `compare` 会检查文件集合、源文件摘要、方向信息、画幅、PNG 字节摘要及两端原图像素摘要。方向和尺寸相符仍须目视确认文字朝向，特别是 180 度旋转。
3. 仅上传加密的 `portrait-comparison-<run_id>/portraits.zip.cms`，保留 3 天。沿用之前的项目接收证书和 CMS 解密方式。解密后有 `revisions.txt`、`SOURCES.md` 和 `base`、`current` 两个目录。每个目录下的 `<样本名>/` 均含 `original.png`、`enhanced.png` 和 `measurements.json`。不打包下载的原文件。

`original.png` 表示已转正并统一尺寸和色彩空间的参考图。两端的这个文件逐字节相同。JSON 的 `decodedSRGBPixelSHA256` 对应 sRGB RGBA8 像素，`pngSHA256` 对应编码后的文件。可复用相同矩形区域对比文字、人像、印章和纸面。哈希校验保障输入一致，成像质量仍需另行评估。
