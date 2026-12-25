## 2.5.9

- 最低兼容 HarmonyOS 5.0.2（API 14），目标 API 22，精确依赖 system-actions-native 1.1.5。
- 兼容低版本具名通道脚本顺序、媒体与定位权限检查、清理全应用缓存。新增 clearFromUI，支持无已挂载 Web 实例的页面。

## 2.5.8

- 最低兼容版本调整为 HarmonyOS `6.0.0(20)`，生产 HAR 与独立消费者保持一致；target 保留 `6.0.2(22)`。
- 仅发布新的 HarmonyOS patch；Maven 与 iOS Native 沿用 `2.5.7`，业务实现、公开 API 和厂商 SDK 保持。
- SystemActions Native 精确依赖升级为 `1.1.4`，与消费者使用同一窗口 owner；候选及正式 Registry 字节分别验证。
- 本轮处于发布准备；SDK、实际包内容、Registry 安装与 API 20 真机行为分别留证。

## 2.5.7

状态：私有 OHPM 发布准备，来源 Tag 为 `har-2.5.7`；Registry、实际 HAR、独立消费与设备验收分别确认。

- 新增默认关闭的原生导航诊断，只有新版 Renderer 注册事件并显式订阅后发送；替换 `onEvent` 会撤销订阅。
- 记录现有主文档回调及实际新窗口拒绝；同 URL 后续回调仅候选归属，不用 URL 相等补造精确文档关系。
- 只输出受控字段与安全 scheme/host，敏感页面消隐，并按原生实例限频限量；不调整现有导航、表单和 popup 行为。

## 2.5.3

- 主文档 SSL 失败保留 ArkWeb 确认的证书或握手原因及原始错误码。

## 2.5.2

- 保留可见失败页面的系统 WebView 内容，继续撤销业务原生能力，隐藏后终止内核。

## 2.5.1

- 取消缺少原始请求的新窗口，避免将表单 POST 重发成 GET。当前窗口的 HTTP(S) 导航、表单与重定向继续由 ArkWeb 处理。

## 2.5.0

- ArkWeb 支持开放的 HTTP(S) 导航来源，原生 Bridge 和权限仍按文档来源授权。

## 2.4.0

已发布至私有 OHPM，精确版本为 `@gycrosskit/webview@2.4.0`。实际消费者已从私库重新下载并核对 HAR 摘要。

- 接入与 Android/iOS 相同的用户链接策略，支持当前页打开和交给宿主的外链事件。ArkWeb 新窗口回调只提供目标地址和手势，不传递表单请求体。

## 2.3.3

状态：发布准备；HAR/OHPM 均未发布，完整新源码 SDK、正式消费与真机另验。

- 跟随 Maven/Git Pod 统一使用 `2.3.3` 候选版本，继续复用初始主文档通道的可选原生定位适配；宿主权限流程、真实精度/时间回执、Renderer 范围与 SystemActions Native `1.0.2` 保持。

## 2.3.2

状态：仅私有 HAR 候选冻结，未创建 `har-2.3.2` Tag，也未正式发布 HAR/OHPM；原候选保留。

- 接受 `DOCUMENT_START_REQUIRED` 脚本，复用既有有序 document-start 与初始主文档通道运行可选原生定位适配；宿主提供权限 UI、定位策略与真实结果。未启用时沿用浏览器定位，不新增独立原生定位驱动。

## 2.3.1

状态：GitHub HAR `har-2.3.1` 已发布并通过受管下载消费；私有 OHPM `2.3.1` 未提交。Android、iOS 济世此前源码试包验收与鸿蒙真机、各渠道正式消费分别记录，见[开发与验证](../../docs/开发与验证.md#231-发布与验证)。

- 显式 `pageOwnerActive=true` 时，暂时不可见继续同文档加载、JavaScript、普通 Bridge 与早期页面通道；真正离页、文档替换、导航及销毁仍撤销旧操作。未传归属时保留原可见性行为。
- Android、OHOS 已发出的系统定位授权跨暂时隐藏保留，按原文档与来源交付一次；新用途说明、权限弹窗、文件和媒体 UI 继续要求可见。
- Maven、Git Pod `native-2.3.1` 与 GitHub HAR `har-2.3.1` 已发行同版，私有 OHPM 未提交；Renderer 范围、SystemActions Native `1.0.2` 与旧制品保持。

## 2.3.0

状态：已发布。GitHub HAR 消费通过；既有私库 OHPM 独立安装及 ArkTS/assembleHar 消费为 `PRIVATE_CONSUMERS_CONFIRMED`，不代表官方公共 OHPM 发布或设备行为验收。准确证据见[开发与验证](../../docs/开发与验证.md)。

- 新增 `settings.verifyServerCertificate`，默认 `true`；宿主显式 `false` 时兼容服务端证书错误，旧 render 仍取消。
- 三端 wire 严格校验 Boolean；导航、Bridge、文件与媒体权限合同保持独立。
- Maven／Git Pod／HAR 同版；新增 Kotlin data class 字段后须重编译调用模块，不承诺旧预编译调用方二进制兼容。
- 后端证书治理完成后由宿主统一恢复默认校验；Renderer 范围与 SystemActions Native `1.0.2` 保持。

## 2.2.0

状态：历史已发布版本；原标签、归档及验收范围保持不变。

- 接入 `allowedHttpOrigins`，同步控制主框架与可观察 HTTP 资源请求；缺省兼容，空集合拒绝 HTTP。
- 校验 wire 来源数组；HTTPS、Bridge、权限与原资源规则继续独立执行。内核重定向覆盖与真机业务需单独验收。
- SystemActions Native `1.0.2` 和 Renderer 范围保持，旧 Tag/制品不覆盖。

## 2.1.0

状态：候选，发布与远程消费以各渠道回执为准。

- 新增默认关闭的标准网页定位，由宿主处理说明与授权；按来源、owner 和可见性处理请求与撤销。
- 敏感实例诊断隐藏 URL 和消息内容。HAR/私有 OHPM 候选为 `2.1.0`，SystemActions Native 依赖保持 `1.0.2`；实际发布、精确远程消费和设备验收分别留证。

## 2.0.0

- 不兼容行为变更：三端文件／媒体选择改由宿主注入；旧构造器仍可编译，但未接线时取消请求，不再提供内置选择器。
- Android 注入 `AndroidWebFilePicker`，iOS 注册每 View 独立的 provider 工厂，鸿蒙覆盖 host selector/revoke；来源、权限说明、文档代次、MIME／大小和一次交付门禁仍由 WebView 保留。
- Maven、Git Pod（`native-2.0.0`）与私有 OHPM/HAR（`har-2.0.0`）统一使用 `2.0.0`；Renderer 范围和 SystemActions Native `1.0.2` 保持。迁移见[接入指南](../../docs/接入指南.md#200-文件选择迁移)，各渠道与设备验收分别记录，旧 Tag/checksum 不变。

## Native/HAR 1.2.1

- iOS Git Pod 使用 `native-1.2.1`，HAR/OHPM 使用 `har-1.2.1`；Maven 保留 `1.2.0`，不重发未修改的 KMP 产物。
- Renderer 版本由宿主选择：Pod 声明 `>= 2.29.1, < 3.0`，HAR 声明 `^2.29.1`；范围不代替实际消费验证。
- WebView 与独立 HAR 消费者均精确依赖 SystemActions Native `1.0.2`；导航、PiP、文件 chooser 与权限实现保持不变。
- 旧 Tag/归档/摘要保持不变；发布与精确公开消费状态见对应 Release，设备验收单独记录。

# 1.2.0（待发布）

- 新增可选 HOST 权限说明与请求/撤销事件、单次说明回执；默认 NATIVE 保留原生交互，系统权限和来源/owner 复核仍由 HAR 执行。
- 修复取消后重试、系统设置提示及跨原生实例的回执隔离；保留文件选择、导航与 HTTP/来源边界。
- HAR/OHPM 使用新版本 1.2.0 与独立 har-1.2.0 标签，Renderer 2.29.1、SystemActions Native 1.0.1 保持；构建、公开消费与设备验收分别记录。

# 1.1.0（历史版本，实际发行以不可变标签为准）

- 页面归属与可见性分离，保留系统选择器暂时隐藏期间的有效文件结果，离页与销毁继续撤销旧请求。
- 独立导航支持显式 HTTP(S) 域后缀及任意有效端口，Bridge 与媒体来源仍单独校验。
- 原生网络错误统一映射 TIMEOUT/SSL，保留原始错误码；Renderer 与 SystemActions 依赖版本不变。
- 使用独立 har-1.1.0 标签，不覆盖既有版本。源码、HAR 产物、公开消费和设备验收分别记录。

# 1.0.2（未发布候选）

- SystemActions Native 精确依赖升级到 `1.0.1`，独立消费者使用相同版本，继续共用所属 WindowStage 的 `WindowPolicyController`。新 HAR 须重新编译、冻结及消费验证；不复用旧依赖候选或覆盖已有标签。
- 仅 HAR / OHPM 使用 `1.0.2` 和新标签 `har-1.0.2`；Maven 与 iOS Git Pod 保留 `1.0.1`，Kotlin API 与原生实现不改。

# 1.0.0

## 1.0.1 - 2026-10-25

- 为本轮最新 dev 配套候选使用新版本，保留既有 1.0.0 标签和制品摘要；源码验证、制品生产与公开消费重新执行，当前尚未发布。

- HAR 版本同步为 `1.0.0`，Renderer 保持 `2.29.1`；真实打包、Release 消费与 Registry 安装待本轮收据。

# 0.2.0-rc.15

- 新增可覆写的 `GYWebView.windowPolicyController()`，同一 WindowStage 的网页、Live 与系统动作可共用所属窗口实例，多窗口分别隔离。默认仍返回 shared，兼容旧单 Ability 宿主。
- 仅发布 OHPM HAR；Maven `0.3.0-rc.1`、iOS Git Pod `0.3.0-rc.1` / podspec `0.2.0-rc.18` 保持不变。
- Registry 下载、精确安装、公开 API 编译与宿主设备回归分别留证，不把本地 HAR 消费写成远程消费。

# 0.2.0-rc.14

- 配套 Maven/Git Pod 0.2.0-rc.16，包含 #37 初始页面 URL 规范化修复：scheme/host 大小写、默认端口与空路径采用同一文档身份；path/query/fragment 保留原字节，allowedUrls 仍匹配实际 URL 原字符串。
- pageStarted、导航、原生 bootstrap 与 document-start 脚本使用相同初始页面合同，保留主帧 capability、nonce、owner 和单次回复门禁。
- SystemActions Native 保持 0.2.0-rc.4，Render 保持 2.28.0；源码/实际 HAR/Release 下载/Registry 安装分别核验，真实 ArkWeb/H5/设备未验收。

# 0.2.0-rc.13

- 配套Maven/Git Pod 0.2.0-rc.14；保留具名早期通道v2，补齐fileAccess映射和HTML MIME合同，严格拒绝不能兑现的设置。
- third-party Cookie只有进程级API，不承诺per-view隔离；默认false也不能隔离其他Web更改的全局策略。
- 保留SystemActions Native 0.2.0-rc.4和Render 2.28.0。真实ArkWeb的charset/history/文件权限尚待验收。

# 0.2.0-rc.12

- v2 未发布候选：pageMessageChannels 采用初始主文档私有 capability、文档 nonce 与单次回复；隐藏/导航/停止/销毁撤销，显式 reload 重建物理 owner。64KiB UTF-8 / 128 pending，与 common 合同一致。
- 默认空通道保留 rc.11 的 Bridge、完整 URL 导航、文件、媒体和全屏行为。
- 配套 Maven / iOS Git Pod rc.13；OHOS 不声称实现早期双向页面通道，SystemActions Native 仍精确 rc.4。

# 0.2.0-rc.11

- 业务脚本允许明确 pageBridge 的初始 HTTP(S) 同源主文档，保留 frame、nonce 和文档代次门禁，不授予文件/媒体高权限。
- 增加 navigationPolicy.allowedUrls 完整 URL 原字符串白名单，与 scheme、origin、blockedRules 同步组合，不影响子资源。
- 补齐 CMP/Kuikly iOS 与 OHOS 原生透明背景，保留 rc.10 的 OhosWebViewDataCleaner。
- Maven、Native Git Pod 与 HAR 统一 rc.11；system-actions-native 仍精确 rc.4。

# 0.2.0-rc.10（候选，尚未发布）

- 导出无状态 `OhosWebViewDataCleaner`：资源缓存与网站数据分别清理；等待 Cookie 删除回执，保留系统异常。
- 宿主负责 UI 线程、Web 初始化、清理时机及取消/销毁回执；WebStorage 同步返回不作为持久化或业务退出证明。
- Maven / HAR 候选统一 rc.10；未修改的 iOS Native Pod 保持 rc.9，system-actions-native rc.4 / Kuikly Render 2.28.0 不变。

# 0.2.0-rc.9（候选，尚未发布）

- CMP/Kuikly 的 Bridge、原生回执和弹窗按当前 owner、文档代次与可见性撤销；禁用 JavaScript 不再注入声明式脚本。
- iOS15 常规 Web 可用，18.4+ 使用公开原生文件代理；iOS/HarmonyOS capture 复用系统拍摄，核验权限、MIME/大小与临时文件生命周期。
- Android 拍摄拒绝空/错格式/超限输出；成功文件保留至文档撤销，后续 chooser 取消不会提前删除。
- HostSuffix 支持协议、排除父域与可选 userinfo 拒绝的组合；仅导航策略变化保留当前 Controller/DOM；system-actions-native 精确依赖 rc.4。

# 0.2.0-rc.8（候选）

- 当前文档隐藏时仍执行初始化脚本，隐藏队列拒绝/清空业务消息；显示先同步 JS 可见状态，再恢复活动状态与 Bridge 端口，不重载页面。
- 旧 JS visibility revision、旧 Controller/generation 完成不能恢复隐藏队列；导航撤销等待标记，新文档不会被旧 Promise 锁住。
- DOM_READY 在 document-start 注册真实 DOMContentLoaded，page-visible/page-end 安全兜底；命名脚本每文档执行一次。
- 保留可信主文档、JavaScript 开关、旧 render/generation、隐藏业务消息与权限门禁；Native Pod 保持 0.2.0-rc.7。

# 0.2.0-rc.5

- 精确依赖 system-actions-native 0.2.0-rc.3，使宿主与 Web HAR 使用同一窗口 owner 和 layout-only 方向恢复修复。Web HAR 原生源码与 rc.4 相同；Swift Pod 保持 rc.4。

# 0.2.0-rc.4

- Maven 空资源变体与 POM license 发布修复；HAR/Pod 与 Maven 同版本，运行时代码与 0.2.0-rc.3 相同。

# 0.2.0-rc.3

- 全屏窗口执行迁入 system-actions 0.2.0-rc.2 共用 owner，宿主仅注入方向/系统栏策略。
- 同 render 主动退出确认前拒绝新的全屏，防止旧 exit 回调关闭新 handler。

# 变更记录

## 0.2.0-rc.2（预发布）

- 增加 `GYWebView`，自行封装系统 ArkWeb 与 Kuikly 原生 View。
- 对齐公共 WebViewRequest、导航规则、JSON 方法回调和统一 H5 Bridge 协议。
- 每次 request 重建原生实例，同步首航/导航策略，精确 origin 主文档 MessagePort，默认关闭高风险能力。
- 支持附着后 HTML / baseUrl、history、脚本、系统文件选择与媒体权限、全屏窗口恢复、隐藏/销毁撤销迟到回调。
- 修复首航 loadUrl/loadData 抛错后的 reload：重建 Controller 后重交原请求一次，正常 reload 保留 refresh。
- 增加独立于 JS/Bridge 的 allowedOrigins 主帧精确来源白名单，与 blockedRules 组合。
- capture 明确回报 CapabilityUnsupported(FILE_CAPTURE)，文件结果一次结算并拒绝迟到 URI。
- 提供实际 HAR 打包、ohpm prepublish、独立产物消费者编译和安全/lifecycle 检查；尚未设备验收或发布。
