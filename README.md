# 纸序扫描 · Paperfolio

面向 iPhone 和 iPad 的本地扫描应用，支持 iOS 17 及以上系统。扫描、OCR、原图裁切、Office 生成和材料装订在本机运行。保存到用户自己的网盘或 NAS 由用户发起。软件本身不包含广告、账户系统和订阅。

## 使用

- 首页可连续拍摄、从照片选图，或从「文件」导入扫描素材。资料库可按正文搜索、建文件夹、合并资料、恢复最近删除项，支持系统生物识别锁。
- 打开文档可调四角、旋转、滤镜、签名和页序。顶部提供「页面处理」「文字与表格」「整理交件」。在「更多」中添加 PDF 自由文本、荧光标记和手写批注，或使用票据核对、朗读、系统翻译以及外部文件目的地。
- 页面处理可对跨页弯曲做手动非线性展平、拆分双页书、批量旋转、清除彩笔、框选擦除，并生成独立成品。遮敏输出只包含重绘后的图像像素。
- 识别结果可与原图对照、逐行修订。导出支持可检索 PDF、加密码 PDF、JPG、DOCX、XLSX、PPTX、TXT 和 CSV，具体出件选项在对应工作区显示。表格候选需人工校对，Office 输出针对可编辑文字与单元格。
- 「整理交件」可设置必交项目、调整材料顺序、排证件 A4、套用途水印、生成可点击的目录、应用命名模板，并以文件实际字节检查大小。
- 「PDF 原件装订」直接组合已有 PDF 的指定页，保留其文字与矢量内容。常规扫描素材导入则会将页转换成可处理的图片。备份恢复保存文档图像、OCR、编辑记录及清单。
- WebDAV 支持用户自选 HTTPS 服务器，手动浏览、下载和上传文档。凭据只在当前页面使用。图片和身份证件的像素打码适合对外分享时使用；备份包含原始图片，应选择可信位置。

## 构建

在安装 Xcode 26 和 XcodeGen 的 Mac 上，在项目根目录执行以下命令。可设置环境变量 `BUNDLE_ID_PREFIX` 更换 Bundle ID，默认值为 `app.paperfolio.scanner`。

```sh
bash scripts/generate-project.sh
open Paperfolio.xcodeproj
```

选择 `FlatlyApp` scheme。模拟器支持照片、文件和示例数据，拍摄、真实镜头校边、热机表现及生物认证需要兼容设备。若部署到 iPhone，在 Signing & Capabilities 选择自己的开发者团队。未签名 IPA 需要签名才能安装。

## 测试

```sh
swift test --package-path FlatlyCore
```

Xcode 中可运行应用测试 `PaperfolioTests` 和界面测试 `FlatlyUITests`。资料库和拍摄基础来自 Offscan，内部 Swift 包沿用 `FlatlyCore` 名称以保持模块接口。运行工作流只接受手动触发，项目推送本身不触发构建。

## 开源来源

本项目使用 Bartosz Piech 的 MIT 许可 Offscan 代码，固定上游提交为 `7b8d682aa63b622a8d0865f1db6de7f9e284e5db`。保留了原始许可，发行包内也包含完整声明。纸序扫描的中文界面、应用图标、页面工作区、材料清单、Office 导出、归档和自选目的地属于本项目的扩展。[上游源码](https://github.com/bartoszpiech/offscan) · [许可](LICENSE) · [发行包声明](FlatlyApp/Resources/ThirdPartyNotices.txt)
