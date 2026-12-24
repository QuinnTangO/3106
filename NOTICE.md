# 版权与第三方声明

本文件用于满足 GPL-3.0 的版权、来源与许可声明要求，不是推广或致谢内容。

本项目包含或参考了以下第三方代码与技术：

- **3105**，作者 YangJiii，GPL-3.0。3106 基于 3105 2.0 源码修改。
- **worse_query**，作者 Taj C（forcequitOS），GPL-3.0-or-later。iOS 26.7+/27.x 的沙箱逃逸实现。
- **hotd0g**，作者 Simon Münch（lostfnm），GPL-3.0。iOS 15.0–27.3 RC 的沙箱逃逸实现。`ThreeOneOSSix/exploit/hotd0g/Hotd0gShim.h` 与 `Hotd0gShim.m` 以原版（commit `7419636`）为基底修改移植（保留原 GPL-3.0 文件头；本地修改包括真实扩展句柄释放与连接重置导出、XPC 连接状态机与超时唤醒修复、photos 路由 Library 支持及候选相对深度/多 carrier 重试、去除全量缓存 inode 遍历、非探针 bookmark 键裁剪、`hd_read` 上限与路径匹配校验）；`helpers/Hotd0gAccess.swift` 与 `SandboxAccess.swift` 的 `.hotd0g` 后端与多后端回退为封装与接入。
- **GestaltX**，作者 huamidev（仓库现位于 huami1314/GestaltX），GPL-3.0。MobileGestalt 预设键名与机型映射交叉核对来源；硬件身份字段保护、`originallyAbsent` 禁止新增原快照不存在键与写前磁盘字节乐观并发校验思路参考（`GestaltDocument`）。
- **WCMigrate (XChatTransfer)**，作者 yangokok886，GPL-3.0。双应用文件夹迁移（替换/合并/转换）、持久化检查点续传、配置备份包与重命名审计参考；本轮同步参考了其 v1.0.3–v1.0.5 系列在重装后容器路径刷新、续传前校验原始容器一致性（不静默切换已部分写盘任务）、符号链接目标保护、`EPERM` 时内容一致保留（keepIdentical）、中断状态标记与 pending 交换记录等安全处理逻辑（Swift 侧适配实现见 `MigrationEngine.swift` / `MigrationTaskCenter.swift` / `MigrationAppResolver.swift` / `MigrationFileCopy.swift`）。
- **YumEdit**，作者 H4CNPE，GPL-3.0。Siri AI 机型映射与区域修改护栏参考；物理身份恢复与身份伪装导致听写资源错配事故的处置经验参考（仅物理身份救援路径与停用全机身份伪装实验的依据之一）。
- **Erosion-CN**，作者 Kianuni，GPL-3.0。Erosion 简中加固版：防重启反弹规则、类型保真方法与出厂基线发现（Audio Intelligence 真机验证）。v1.0.2–v1.0.7 的开屏广告缓存识别路径表、广告 SDK 标记、AppGroup 扫描、目录 `0555` + `.erosion_adlock` 防重建锁、白名单与自定义路径为移植/参考实现（`AdLockCatalog.swift` / `AdLockPolicy.swift` / `AdLockService.swift`）；v1.0.6 的 iPhone 15+/现代 iPad 电池循环与生产日期机型判定（`BatteryNativeInfoPolicy.swift`）与官方 Bundle ID 名称映射为参考；v1.0.5 的 Wi-Fi HTTP 互传与 chmod 权限编辑为功能参考；v1.0.6 的 MobileGestalt `CacheData` 布局解析与运行中 `libMobileGestalt.dylib` 段扫描（`MGCacheLayout.swift` / `MGImageReader.m`）为移植实现。 另参考其后续版本在零售机上永久禁用开启 `IsSupervised=true`（防 Setup Assistant 403 循环）与收紧 `genuineMDM` 判定的护栏（`SupervisedModeService.swift` / `SupervisedModeView.swift`）、hotd0g shim 的 Library photos 授权与空 App Group/nil 安全处理（commit `0dff103`、`9a81226`）及按路径混合路由思路（`9eb5010`）。
- **Regitela**，作者贡献者列表见上游仓库。A10 + iOS 17 内核链挂死判定、从已加载镜像判断越狱环境的方法、`regionInfo` 双键兼容与 15 项区域表为参考来源；本仓库为独立实现，见 `SupportPolicy.swift` / `JailbreakDetector.swift` / `RegionKeyPolicy.swift` / `RegionTargets.swift`。
- **WQManager**，作者 hseons，GPL-3.0。清理器安全策略与测量预算制设计参考；本轮补充参考其 `SAFETY.md` 与近期版本（至 v0.7.3）清理范围边界（扩展容器只读、系统目录/SpringBoard 缓存/Keychain 不在清理范围）、受保护目录拒绝移动/改名及 SQLite 同族文件不拆散处理。
- **AltGallery**，作者 bebound。软件源默认清单（AltStore 格式，61 个应用的聚合目录）。
- **WQ Files (WQFiles)**，作者 Christoph Kolbicz（kolbicz），GPL-3.0-or-later。LaunchServices `bdsl` CSStore 解析器（`LaunchServicesStore.swift` 为 `WQLaunchServices.m` 的 Swift 移植）、CSStore2 记录布局、授权缓存与 Caches 交换安全、容器标识回退等参考实现。本轮同步参考其 v0.9.91 前后的多项修复：`hotd0g` XPC 连接状态机与错误唤醒（`6155b79`）、photo carrier 多候选与路径映射（`9f54fb9` / `b394d5d` 相关思路）、`worse_query` 非阻塞文件锁与锁忙语义（`df62042` / `c374148`）、NFD 链接比较与恢复失败释放 token（`3ab7cec`）、LiveContainer 替身 group root 解析与 `container_query_*` 交叉校验（`dc17189` / `d9e9f80` / `b87a1ff`）、27.3 已修补 build 判定（`e3b31d8`）、`26.7.3` 与 `26.6.2 (23G90)` 授权范围证据（`e21b5a0`）、ZIP EOCD 多候选核验/数量与深度上限/私有同级 staging 发布（`1c30384`）、LS 多记录存在性过滤（`4c29d9f`）与 iOS 27.2 `com.apple.containermanager.identity` 扩展属性解析（`ad71115`）。
- **AirBeep**，作者 LinkPass888 及贡献者，GPL-3.0。hotd0g 连接启动探针去掉 `getVoiceShortcuts` 控制调用以避免按需拉起连接被提前杀死（`f0726fa`）及多源 photo carrier 回退（`b394d5d`）的实测经验参考。
- **FilzaSlop**，作者 0xjohnnydev 及贡献者。MHA-C2 应用发现与沙盒逃逸基础。
- **Pocket Poster / Nugget**，作者 LeminLimez 及贡献者，GPL-3.0。`.tendies` 壁纸格式与相关实现基础。
- **Dopamine**，作者 opa334 及贡献者。iOS 17/18 内核利用基础。
- **CrazyMind90**。FilzaSlop 沙盒逃逸基础。

本项目的原始部分按 GPL-3.0 发布。上述第三方代码仍受其各自版权与许可证约束；本项目不重新许可这些代码。

二次修改或再分发时，必须保留本文件与 `LICENSE`，并注明修改内容。