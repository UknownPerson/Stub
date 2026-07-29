# Stub 架构说明

> 本文只记录稳定架构。新会话的阅读和检查顺序以仓库根目录 `AGENTS.md` 为准。

## 1. 系统概览

Stub 是一组共用收据领域模型和自托管同步核心的原生 Apple 平台应用。iOS 17+ App 用收据风格编辑每日 Todo，并直接连接 Paperang P1（喵喵机）打印；macOS 14+ App 用桌面宽版画布规划当日任务，不承担打印和相册输出。

仓库已经包含阶段 A 的自托管同步服务、阶段 B iPhone 同步客户端和阶段 C 原生 Mac 客户端。生产 HTTPS、正式环境和真机端到端流程均已在阶段 D 验收通过。整体方案与验收清单见 `mac-version-design.md`。

```mermaid
flowchart LR
    UI[SwiftUI 收据编辑器] --> Model[SwiftData 本地模型]
    Model --> Queue[待上传操作 / 同步游标]
    Queue <-->|HTTPS 增量同步| API[FastAPI]
    Model --> Raster[RasterRenderer]
    Raster -->|384 点 1-bit 栅格| Print[P1Printer / CoreBluetooth]
    Raster -->|3 倍重新绘制| Photos[iOS 相册]
    Print --> P1[Paperang P1]
```

主要技术：SwiftUI、SwiftData、CoreBluetooth、Photos、UIKit/Core Graphics。

## 2. 数据与界面

SwiftData 模型定义在 `Stub/Models/ReceiptModels.swift`：

- `ReceiptDocument`：品牌、副标题、日期、口号、时间戳和三个分组。
- `TodoSection`：`mustDo`、`tryTodo`、`routine`，各自保存标题、副标题、顺序和任务。
- `TodoItem`：任务名、时长/次数、完成状态、`0...1` 进度和顺序。
- `PrintHistoryEntry`：只在打印真正完成后记录；保存相册不写打印历史。
- `SyncAccountState`：当前账号、设备、增量游标、客户端序号和已观察字段影子。
- `PendingSyncOperation`：尚未得到服务器确认的字段操作；持久化保存以支持离线和超时重试。

`ContentView` 按收据日期查询全部文档，在横向时间线中默认定位当天；当天不存在时创建一张全新的默认收据。每个时间线页面由 `ReceiptEditorView` 编排，当前页面可编辑，历史页面只读；时间线统一持有打印、相册保存和设备管理状态，并通过固定在底部的 `PrintActionBar` 操作当前停靠的收据。`Views/Receipt/` 负责收据、分组、任务行和进度编辑；`PrinterManagementSheet` 与 `Printing/PrinterManagementCoordinator` 负责设备管理界面和设备操作；`Services/PhotoLibrarySaver` 封装相册权限与保存。

重要行为：

- 每天日期变化后保留旧收据，并创建一张使用默认品牌、副标题、随机口号、默认分组和空任务的新收据。
- 收据时间线按日期从左到右排列；停靠页面始终居中，有相邻收据的一侧会露出一小段，中间页面左右两侧都会露出。
- 历史收据不允许编辑任务或收据文字，但可以保存到相册和重新打印。
- 保存、设备管理和打印操作栏固定在时间线底部，不随收据的横向翻页或纵向滚动移动。
- 默认口号从固定英文列表随机选择。
- 勾选任务会把进度设为 100%；取消勾选只取消完成标记，不回退进度。
- 进度显示为固定宽度的 `[████░░░░░░]  40%`，百分比补齐三位，保证列对齐。
- 屏幕任务行的勾选框、任务信息和进度仍在同一个水平容器内；任务信息使用固定 122pt 的两行列，任务名在上、时长/次数在下并左端对齐，完整进度列固定在右侧。
- `PrintActionBar` 根据空闲、打印中和可取消状态展示相应操作；具体按钮主次和排列属于产品决策，见 `decisions.md`。

## 3. 收据渲染

`Stub/Printing/RasterRenderer.swift` 是打印和相册的共同内容源：

- `renderImage(document:scale:)` 使用 UIKit/Core Graphics 绘制收据。
- `scale = 1` 生成 384 点宽打印源。
- `scale = 3` 在高分辨率画布上重新绘制文字和线条后保存到相册；不是把 384 点图片做最近邻放大。
- `render(document:)` 将 `scale = 1` 的图片阈值化并打包为 P1 使用的每行 48 字节、1-bit 位图。
- 黑色像素为 `1`，每字节 MSB-first；打包时反转整行和行序，以抵消 P1 打印头方向和 Core Graphics 坐标方向。

屏幕预览由 SwiftUI 实现，打印/相册由 Core Graphics 实现，两者不是同一棵视图树。内容边距、勾选列宽、任务信息列宽、两行高度、进度列宽和文字垂直对齐构成两条渲染路径的共享布局契约；共享尺寸集中在 `ReceiptLayout`，具体取值以代码和测试为事实来源，决策原因见 `decisions.md`。

已知技术债：屏幕与输出仍由两套布局代码绘制。以后调整 UI 时，必须同步检查 `RasterRenderer` 并用共享布局常量或快照测试约束。

## 4. Paperang P1 打印链路

`P1Protocol` 负责纯协议编码/解析，`P1Printer` 负责 CoreBluetooth 生命周期和流控，`PrintCoordinator` 负责 UI 状态。

连接流程：

1. 等待蓝牙可用。
2. 扫描所有 BLE 外设并按名称 `Paperang` 过滤；P1 不在 iOS 系统蓝牙列表中配对。
3. 连接后发现 FF00 和辅助服务。
4. 订阅 FF01 协议响应、FF03 credit/块大小和辅助通知。
5. 等待 FF03 报告 100 字节写入块大小。
6. 发送官方 App 抓包得到的认证前导包、注册随机 CRC32 会话密钥并初始化。
7. 将图像协议流切成 100 字节块，通过 FF02 `withoutResponse` 写入；每次写入前等待 FF03 credit。
8. 发送最终走纸并等待响应，然后断开。

协议帧格式：

```text
02 | command | sequence | payloadLength UInt16 LE | payload | CRC32 UInt32 LE | 03
```

CRC32 只覆盖 payload，使用会话 seed；不能替换成普通无 seed CRC32。认证前导包是 P1 协议常量，不包含用户账号、指纹或 Apple 身份信息，换同型号 P1 也应可用。

## 5. 设备管理与取消

- 电量读取：请求 `0x10`，响应 `0x11`。
- 自动关机读取：请求 `0x1F`，响应 `0x20`。
- 自动关机设置：请求 `0x1E`，payload 为秒数的 UInt16 little-endian；部分固件不返回设置响应，因此写入后用 `0x1F` 回读确认。
- 预设：3、10、30、60、180、300、600 分钟及不自动关闭。
- 打印取消会停止扫描、断开连接并恢复所有 continuation；已交给 BLE 控制器的数据无法撤回，可能留下少量残缺内容。

## 6. 构建、测试与发布

- 工程：`Stub.xcodeproj`，scheme：`Stub`。
- 最低系统：iOS 17。
- 单元测试集中在 `StubTests/P1ProtocolTests.swift`，覆盖协议帧、CRC、走纸、关机值、进度行为和关键渲染坐标。
- `scripts/build_ipa.sh` 默认生成未签名 `dist/Stub.ipa`，由 AltStore 重新签名。
- `scripts/build_macos_dmg.sh` 构建当前 Mac 架构的签名 Release App，验证签名后生成并校验 `dist/Stub-macOS.dmg`；镜像内提供拖入“应用程序”的安装结构。
- `.github/workflows/build-ipa-release.yml` 在推送 `v*` 标签时构建 IPA 并创建 GitHub Release。

构建、验收和提交的协作流程以根目录 `AGENTS.md` 为准。

## 7. 自托管同步服务

阶段 A 服务端位于 `server/`，使用 FastAPI、SQLAlchemy、Alembic 和 PostgreSQL。它已经实现，并通过本地自动化验证及 `blog-server` 隔离环境的真实 PostgreSQL 验收。阶段 B iPhone 客户端与阶段 C Mac 客户端接入同一契约；生产公网服务、跨设备同步、离线恢复、设备撤销、退出恢复和 iPhone 输出链路均已在阶段 D 通过用户验收。

```mermaid
flowchart LR
    Client[iPhone / Mac SyncCoordinator] -->|Bearer 会话 + JSON| API[FastAPI]
    API --> Auth[用户与设备会话]
    API --> State[收据当前状态]
    API --> Log[内部变更日志]
    Auth --> DB[(PostgreSQL)]
    State --> DB
    Log --> DB
```

主要边界：

- 所有数据按 `user_id` 隔离；首版只创建一个所有者账号，但不是全局匿名数据。
- 用户名和密码只用于首次登录；密码使用 Argon2 哈希。
- 每次登录签发独立的不透明设备会话，数据库只保存令牌 SHA-256 哈希；设备可以单独撤销。
- 收据以“所有者 + ISO 日期”唯一，操作日期必须等于编辑时间在 `Asia/Shanghai` 对应的日期。
- 客户端以最多 500 项的批次上传字段操作；操作 UUID 保证重试幂等。
- 同一账号的同步事务通过用户行锁串行化，避免并发创建重复日收据或竞争字段版本。
- 不同字段分别合并；同字段按编辑时间、客户端序号和设备 ID 的稳定顺序决胜，不按上传顺序。
- 任务删除是终态，后续编辑不能让任务复活。
- `change_log` 提供增量游标；管理命令清理 90 天前记录并推进完整重同步边界。
- `/v1/snapshot` 返回当前非删除状态，`/v1/sync` 返回操作结果、增量变更、游标、上海日期和是否需要重建副本。

管理入口：

- `stub-sync-admin create-user`
- `stub-sync-admin reset-password`
- `stub-sync-admin prune-changes`

容器基础编排定义在 `server/compose.yml`，生产镜像覆盖定义在 `server/compose.production.yml`。API 只映射到服务器 `127.0.0.1`，PostgreSQL 不映射宿主端口；现有 Caddy 为 `stub.freopen.uno` 提供 HTTPS 并反向代理到正式 API。容器启动时先执行 Alembic 迁移，再启动 API。

`blog-server` 同时保留两个相互隔离的环境：阶段 A 验收环境使用 `stub-sync-stage-a`、`127.0.0.1:18080` 和独立数据卷；正式环境使用 `stub-sync-prod`、`127.0.0.1:18081` 和 `stub-sync-prod_stub_postgres`。正式环境复用显式标记并已验收的 API 镜像，避免部署时因外部包源波动生成不同构件；`server/scripts/acceptance_production.py` 会在公网 HTTPS 上验证双设备同步、撤销和重启持久化，并清理可见测试任务与测试会话。

共享同步客户端位于 `Stub/Sync/`：

- `SyncAPIClient` 固定连接 `https://stub.freopen.uno`，负责登录、设备、同步和快照 API，并使用服务器的 snake_case JSON 契约。
- `SyncTokenStore` 只在 Apple 钥匙串保存不透明设备令牌。
- `SyncCoordinator` 在主线程协调 SwiftData 投影、字段差异、持久化操作队列、增量拉取、冲突结果和快照重建。
- 本地编辑先保存，再以 650ms 防抖上传；前台每四秒拉取，并在启动、回前台和网络恢复时立即同步。
- 服务器变更按字段应用到本地模型；任务删除会同步删除 SwiftData 对象，打印历史不进入同步投影。

原生 Mac 客户端位于 `StubMac/`，由 `StubMac` scheme 和 macOS target 构建：

- `StubMacApp` 建立不含 `PrintHistoryEntry` 的 Mac SwiftData 容器，并复用共享 `SyncCoordinator`。
- `MacRootView` 与 `MacSyncViews` 负责登录、初始数据准备和账号设备管理；固定服务器地址不出现在界面中。
- `MacContentView` 使用日期侧边栏切换今日与历史；只有上海时区的今日收据可编辑。
- `MacReceiptEditorView` 提供宽版收据画布、桌面输入控件、键盘命令和鼠标排序，不依赖 iOS 的 P1、相册或输出模块。
- Mac 和 iPhone 使用不同的钥匙串 service，使两套 App 的设备会话可分别撤销。

## 8. 安全边界

- 所有动态数据库条件均通过 SQLAlchemy 表达式绑定参数；服务端不把外部输入拼接为 SQL。允许动态写入的字段先经过实体/字段允许列表和类型、长度、数值范围校验。
- 登录按可信代理还原的来源地址限流，未知账号同样执行 Argon2；密码重置会撤销全部设备会话，空闲 180 天的会话拒绝访问。
- 同步请求体最多 1 MiB、上传每批最多 500 项、下载每页最多 500 条；客户端时间最多领先服务器五分钟，避免恶意时钟永久占据冲突版本。
- 生产环境关闭 OpenAPI 文档，Caddy 终止 TLS 并统一添加安全响应头；API 仍只绑定宿主机 loopback，PostgreSQL 不发布端口。
- API 容器使用非 root 用户、只读根文件系统、无 Linux capabilities、`no-new-privileges` 和 PID 上限。生产镜像保留明确标签与回滚镜像。
- Mac 使用 App Sandbox，只授予出站网络；iPhone 与 Mac 令牌均为 `WhenUnlockedThisDeviceOnly`。完整审计、验证证据和剩余风险见 `security.md`。
