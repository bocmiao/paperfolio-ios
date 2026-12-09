# 纸序扫描的授权与对应源码

许可政策第 1 版 · 2026 年 12 月 9 日 · 适用于首次包含本说明的版本及其后续版本

## 社区许可

纸序扫描（Paperfolio）是文档扫描与整理应用。自本次变更起，项目权利人对其有权许可的新增代码及修改，以 GNU Affero General Public License 第 3 版（仅此版本，SPDX 标识 `AGPL-3.0-only`）授予社区使用、研究、修改和再分发等权利。各贡献者保留自己的著作权。分发时请遵守[许可全文](../LICENSE)，保留原有声明，并显著说明修改及修改日期。全文末尾的示例不改变本项目“仅第 3 版”的选择。

社区许可也允许商业使用。项目按许可提供，不作适销性或特定用途适用性等保证，法定例外以许可正文及适用法律为准。许可适用于受保护的程序，用户用它扫描的材料、录入的文字和生成的普通文档不会仅因经过本程序处理而取得该许可。未授予代表官方、使用第三方商标或声称获得背书的权利。

## 官方发行和其他许可

[官方发行许可第 1 版](Official-Distribution.md)是与社区许可并行的独立许可，对明确纳入的自有增量，授予项目权利人及其指定发行方制作和通过 Apple TestFlight、App Store 发行官方构建的权利，允许其在必要范围内授权 Apple 和终端用户。首次纳入范围止于首次包含该条款的提交。后续改动需要相应权利人明确选择并标记范围。该路径不撤销社区已取得的权利，也不构成对所有接收者的商店发行例外。

本说明不证明任何第三方已签署授权或 Apple 已批准发行。仅有 AGPL 许可的第三方贡献不能凭维护者身份改用其他条款。官方构建须逐项核对所需权利，必要时先取得补充授权、替换或移除相关代码。每位发行者均须满足所用许可及发行渠道要求。需要其他条款时，可通过 [GitHub 维护者 bocmiao](https://github.com/bocmiao) 或[项目 Issues](https://github.com/bocmiao/paperfolio-ios/issues) 联系。请勿公开提交隐私信息、凭证或合同原件。贡献规则见 [CONTRIBUTING.md](../CONTRIBUTING.md)。

## 生效范围与既有许可

- 历史边界为 [1139d22f599a7cd53e748af387bc87c9a39e4004](https://github.com/bocmiao/paperfolio-ios/tree/1139d22f599a7cd53e748af387bc87c9a39e4004)。该版本及更早版本中已按 MIT 许可发布的部分保留其 [MIT 原文](MIT.txt) 与原有权利，不追溯改许可。历史中另有许可的组件仍按各自条款使用。
- 纸序扫描基于 Bartosz Piech 的 [Offscan 固定版本](https://github.com/bartoszpiech/offscan/tree/7b8d682aa63b622a8d0865f1db6de7f9e284e5db)。衍生版本修改了扫描、中文界面、文档整理、导出与备份等功能。上游 MIT 通知在本目录以及[应用声明](../FlatlyApp/Resources/ThirdPartyNotices.txt)中保留。含不同来源的文件应按实际贡献区分。可用 `git diff 1139d22f599a7cd53e748af387bc87c9a39e4004..HEAD` 和逐文件历史核对。合并后的社区程序整体按 AGPL 第 3 版分发，原来可以按 MIT 单独使用的代码仍可按原条款使用。
- PDF 处理使用 [pdf-lib 1.17.1](https://github.com/Hopding/pdf-lib/tree/4beebbef7a261ed0be089bb1d63a5b6e28cc488a)。保留 [PDF 组件许可](../FlatlyCore/Sources/FlatlyCore/PDFBindingResources/LICENSES.txt)及[构建来源](../FlatlyCore/Sources/FlatlyCore/PDFBindingResources/SOURCE.txt)。pdf-lib、standard-fonts 和 upng 使用各自的 MIT 条款，pako 保留 MIT 及其 zlib 源文件声明，tslib 1.11.1 保留 Apache-2.0 和版权声明。字体度量资料的 14 个 AFM 文件与 Adobe 提供的 MustRead.html 一同保留，不得拆除相应通知。
- 基于 [ios-ship](https://github.com/bocmiao/ios-ship/tree/33f02aaea8f7a60c364a1aa4698ffe96b267a08f) 的构建流程片段沿用 [Apache-2.0](../scripts/ci/ios-ship-LICENSE) 和[修改声明](../scripts/ci/ios-ship-NOTICE)。这些工具不作为应用运行库装入安装包。独立第三方代码、素材及其声明均不因本目录的说明而改许可。

## 获取某个构建的源码

1. 在应用的「设置 → 开源许可 → 项目源码」查找完整提交号。也可读取构建记录 `build.json` 的 `commit`。缺少提交号时，请向发行者索取构建对应的版本，不要用今天的主分支推断旧构建内容。
2. 打开 `https://github.com/bocmiao/paperfolio-ios/tree/<提交号>` 并下载 ZIP，或用下方命令获取固定版本。完整提交中的应用、Swift 包、界面、工程定义、配置、构建脚本、测试、资源及 PDF 依赖离线源码包应一并提供。
3. 发布社区二进制时，依 AGPL 第 6 条选择并履行适用的对应源码提供方式。以网络下载方式提供时，应在二进制下载位置附近清楚提供相应版本的获取途径，并按许可保持可用。适用时还应提供安装信息。修改版本如支持用户通过网络远程交互，应依第 13 条向这些用户显著提供该版本的对应源码。请勿将一条会移动的分支链接单独当作已完成交付的凭据。

```sh
git clone https://github.com/bocmiao/paperfolio-ios.git
cd paperfolio-ios
# 将下面的变量改成对应版本的完整提交号
REVISION='替换为提交号'
git checkout --detach "$REVISION"
python3 scripts/corresponding-source.py verify
python3 scripts/corresponding-source.py pack --ref "$REVISION" --output "../Paperfolio-$REVISION-source.zip"
```

打包脚本需要 Python 3.10 或更高版本与 Git。它读取指定的已提交版本，检查工程、许可和依赖，输出 ZIP、提交号与摘要。源码交付包不需要原发行人的签名私钥。请使用自己的开发者团队、Bundle ID、iCloud Documents 容器和描述文件。具体配置见 [Config/Paperfolio.entitlements](../Config/Paperfolio.entitlements) 与 [project.yml](../project.yml)。在安装 Xcode 26 和 XcodeGen 的 Mac 上运行以下命令，或按[项目构建说明](../README.md)在模拟器运行。

```sh
BUNDLE_ID_PREFIX=com.example.paperfolio bash scripts/generate-project.sh
xcodebuild -project Paperfolio.xcodeproj -scheme FlatlyApp -configuration Debug \
  -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build
```

## PDF 依赖源码及重新构建

[离线源码包](pdf-lib-1.17.1-source.zip)位于源码仓库中，无需联网即可读取。它含 139 份 pdf-lib 源文件、TypeScript 和 Rollup 配置、Yarn 锁文件、依赖源码及其构建文件和声明。[固定来源与摘要](source-lock.json)列出了 npm 发布包、上游提交、每个输入文件的 SHA-256 和内置 JS 摘要。依赖条目的 integrity 是 Yarn 锁文件中对应 npm 发布包的校验值，其 GitHub 源码归档使用单独的 sha256。

```sh
# 可选。重新下载固定输入并与仓库中的离线包逐字节比对
python3 scripts/corresponding-source.py fetch --cache ../paperfolio-source-cache
unzip LICENSES/pdf-lib-1.17.1-source.zip -d ../paperfolio-pdf-source
cd ../paperfolio-pdf-source/pdf-lib
# 用兼容上游工程的 Node.js 和 Yarn Classic 1.x 环境安装构建工具
yarn install --frozen-lockfile
yarn build:es
yarn build:umd:min
```

项目内置的是 npm 1.17.1 发布包中的 `dist/pdf-lib.min.js`。要使用自行修改的版本，将构建输出替换到 `FlatlyCore/Sources/FlatlyCore/PDFBindingResources/pdf-lib.min.js`，同步更新来源、摘要及声明，再重新编译应用。依赖源码在解压后的 `dependencies/` 中，可按对应项目的 package.json、Makefile 或 Makefile.js 重建并替换依赖。原始 JS 字节按 npm 归档核对，使用不同工具链重新构建时不保证逐字节一致。
