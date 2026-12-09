# 纸序扫描 · Paperfolio

面向 iPhone 和 iPad 的本地扫描应用，支持 iOS 17 及以上系统。默认找到纸张四角、校正透视并保留原彩。可以直接保存为图片或 PDF。文字提取、图像调整、Office 生成和材料装订按需在本机运行。

## 使用

- 「我的文稿」页底部可扫描、导入。点「继续编辑」可进入最近修改文稿的第一页调整界面，点文稿列表可查看整份文档。
- 纸序相机在取景旁直接提供三档清晰度。省空间、标准、高清对应成品最长边 1600、2800、4032 像素，默认标准。小图保持本身的像素大小。同一批连拍可以在结束前更换档位，相册和文件导入也能选。使用 Apple 系统扫描时在打开相机前选择，系统提供已裁边的页面。
- 纸序相机默认手动拍摄。在取景界面可切换为纸张稳定后自动拍摄，也能点开已拍页放大检查。点「完成」进入整批校对，逐页查看、拖动四角，确认后保存。相册导入可在设置中选择是否逐页确认裁边。
- 打开文档，底部「图片」可为每页生成 JPG 或 PNG，「PDF」可把所有页面按顺序装订。默认 PDF 只写入扫描图像，即使原文档已有 OCR。需要文字时点「提取文字」并开始识别，或在此次 PDF 导出时主动打开「可搜索 PDF」。资料库可按标题或已提取的正文搜索，支持文件夹、合并、最近删除和生物识别锁。
- 保存后点开任意页即可放大查看，或进入「调整」。增亮、去阴影、文字对比及锐化各有关、轻、标准、强四档，可叠加。「原彩对照」可核对笔画和印章，「完成编辑」保存效果，「恢复原彩」保留裁切、旋转与签名。在文稿中整理页序时也可以点开某页核对原文，再回到原位继续整理。
- 导出时先选格式和清晰度。PDF 和 JPG 可选择压缩档位，PNG 可保留原尺寸或缩小像素尺寸。生成后可查看文件总大小及逐件大小，再分享或存入「文件」。高级设置可调 PDF 纸型或设置密码。
- 打开文档可调四角、旋转、滤镜、签名和页序。顶部提供「页面处理」「文字与表格」「整理交件」。在「更多」中添加 PDF 自由文本、荧光标记和手写批注，或使用票据核对、朗读、系统翻译以及外部文件目的地。
- 页面处理可对跨页弯曲做手动非线性展平、拆分双页书、批量旋转、清除彩笔、框选擦除，并生成独立成品。遮敏输出只包含重绘后的图像像素。
- 识别结果可与原图对照、逐行修订。导出支持可搜索 PDF、加密码 PDF、JPG、PNG、DOCX、XLSX、PPTX、TXT 和 CSV，具体出件选项在对应工作区显示。表格候选需人工校对，Office 输出针对可编辑文字与单元格。
- 「整理交件」可设置必交项目、调整材料顺序、排证件 A4、套用途水印、生成可点击的目录、应用命名模板，并以文件实际字节检查大小。
- 「PDF 原件装订」直接组合已有 PDF 的指定页，保留其文字与矢量内容。常规扫描素材导入则会将页转换成可处理的图片。备份恢复保存文档图像、OCR、编辑记录及清单。
- WebDAV 支持用户自选 HTTPS 服务器，手动浏览、下载和上传文档。凭据只在当前页面使用。图片和身份证件的像素打码适合对外分享时使用；备份包含原始图片，应选择可信位置。

- 文稿的「导出」支持选页、自定义页序和成品预览，显示 PDF 或图片的实际体积。「导出多页长图」可分别选择 JPG 的宽度和压缩质量。PDF 批注副本可在保存前查看不同压缩方式的实际大小。Office 生成后显示精确字节数，TXT 和 CSV 可选 ZIP 封装。
- 文稿菜单可收藏、编辑标签或按页码跳转。资料库可组合筛选标签、收藏和修改日期；标签和收藏随整库备份恢复。
- 在已提取文字的文稿中点「在原图中查找」，可查看所有命中行。识别二维码或条形码可从文稿菜单主动开始，资料库工具菜单可制作二维码 PNG。
- 系统快捷指令可打开扫描；iOS 17.2 起纸序相机支持音量键拍摄。「保存与 WebDAV」页还支持手动投递图像 PDF 到自建 Paperless-ngx，可用任务编号查询入库结果。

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

## 签名打包与 TestFlight 内部测试

在仓库 Actions 里手动运行 `Package Paperfolio iOS`。同一次运行会生成工程、编译 iPhone Release、测试文档核心和模拟器，再按所选模式处理产物。

| 模式 | 输出 |
|---|---|
| `verify` | 未签名 IPA、测试日志及模拟器证据 |
| `package` | 可下载的 App Store 签名 IPA、SHA-256 和构建信息 |
| `testflight` | 签名 IPA，上传 Apple，并验证指定内部组包含本次构建 |

公开仓库使用标准 GitHub 托管运行器。签名附件使用仓库变量 `PAPERFOLIO_ARTIFACT_CERT` 中的 PEM 公钥证书加密。接收方在持有对应私钥的 Windows 用户账户下运行 `scripts/ci/open-signed-artifact.ps1 -Envelope <下载的CMS文件> -Destination Paperfolio.zip`，即可解压取得 IPA、SHA-256 和构建记录。Apple 按 TestFlight 内测组成员授予安装权限。

签名使用仓库 Secrets `APPLE_TEAM_ID`、`IOS_CERT_P12_BASE64`、`IOS_CERT_PASSWORD`、`IOS_PROFILE_BASE64`。可选 `IOS_PROFILE_NAME` 用于额外核对。TestFlight 另读 `ASC_KEY_ID`、`ASC_ISSUER_ID`、`ASC_KEY_CONTENT`，并要求 Apple 端已有当前 Bundle ID 对应的 App 记录。内部组默认名为 `Paperfolio Internal`。流程仅分配构建，成员由账号管理员管理。运行产物保留 14 天。[发布流程](.github/workflows/ios.yml) · [ios-ship 来源](scripts/ci/ios-ship-NOTICE)

## 开源来源

本项目使用 Bartosz Piech 的 MIT 许可 Offscan 代码，固定上游提交为 `7b8d682aa63b622a8d0865f1db6de7f9e284e5db`。保留了原始许可，发行包内也包含完整声明。纸序扫描的中文界面、应用图标、页面工作区、材料清单、Office 导出、归档和自选目的地属于本项目的扩展。[上游源码](https://github.com/bartoszpiech/offscan) · [许可](LICENSE) · [发行包声明](FlatlyApp/Resources/ThirdPartyNotices.txt)
