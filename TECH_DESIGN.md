# macOS 剪贴板管理器 · 技术方案

- 版本：v0.1（草案，待评审）
- 日期：2026-11-29
- 状态：待确认产品名与 MVP 范围后进入开发

---

## 1. 项目定位与合规边界

### 1.1 定位
一款原生 macOS 剪贴板管理器，目标体验对标 Paste：全局快捷键唤起底部面板、卡片式历史、全文搜索、收藏夹、顺序粘贴队列、iCloud 同步、面向 AI 客户端的 MCP 接口。

### 1.2 合规边界（硬性约束）
- **干净室实现**：前期逆向仅产出功能规格与架构理解，不复制任何反编译代码；实现阶段不打开反编译产物。
- **UI 自主设计**：采用"底部唤起面板 + 卡片流"这一通用交互范式，但配色、布局、图标、动效全部原创。
- **不蹭品牌**：产品名、图标、bundle id 与 Paste 无关；上架前做商标与 App Store 4.1（Copycats）自查。
- 参考开源实现（如 EcoPaste 等）时遵守其许可证；优先选用 MIT/Apache-2.0 依赖。

---

## 2. 功能规划（分期）

### 2.1 MVP（第一阶段）
| 功能 | 说明 |
|---|---|
| 剪贴板监听 | 文本 / 富文本 / 图片 / 文件 URL / 颜色 / 链接；去重；敏感内容排除 |
| 历史存储 | 本地持久化，容量上限可配（默认 10 万条 / 可设条数或时间） |
| 全文搜索 | 毫秒级，支持按类型 / 来源应用过滤 |
| 全局唤起面板 | 可配置快捷键（默认 ⌘⇧V），屏幕底部居中，不抢占焦点 |
| 卡片式历史 UI | 横向卡片流，键盘全操作（方向键 / 回车粘贴 / ⌘ 数字直选） |
| 粘贴到前序应用 | 回车或双击将选中项写入剪贴板并模拟 ⌘V |
| 收藏夹（Pinboard 同类） | 命名分组、钉选、取消钉选；删除分组两段式确认 |
| 顺序粘贴队列（Stack 同类） | 多项入队，连续 ⌘V 按序粘贴，可反序、可撤销 |
| 基础设置 | 开机启动、快捷键、历史容量、排除应用列表、音效开关 |

### 2.2 V1.1（第二阶段）
- iCloud 多设备同步（CloudKit 私有库）
- 来源应用图标与按应用过滤
- 图片 OCR 入索引（Vision 框架），截图可搜
- 快速预览（Quick Look）、拖拽导出
- Siri 快捷指令（App Intents）

### 2.3 V2（第三阶段）
- **MCP server**：AI 客户端可搜索 / 读取历史、保存新项、管理收藏夹与粘贴队列
- 智能功能（可选，本地模型优先）：内容自动分类、链接摘要
- 直接分发渠道（Developer ID + 公证）与 MAS 双渠道

---

## 3. 技术选型

| 领域 | 选型 | 理由与备选 |
|---|---|---|
| 语言 / UI | Swift 6 + SwiftUI，关键窗口与事件层用 AppKit | 面板需 NSPanel 精细控制；长列表性能若不足，列表层降级为 NSCollectionView（Paste 亦采用自定义集合视图，说明该处是性能关键路径） |
| 最低系统 | macOS 14（Sonoma） | 与主流竞品一致；SwiftUI 成熟度够用 |
| 主存储 | CoreData（SQLite / WAL） | 配套 NSPersistentCloudKitContainer 可低成本获得 CloudKit 同步 |
| 全文索引 | SQLite FTS5 镜像表（独立连接维护） | CoreData 自身无 FTS；CoreSpotlight 查询灵活性差，仅作系统级补充 |
| 大内容存储 | 元数据入库，图片 / 大文本 payload 以文件外置（App Group 容器），库内仅存路径 + 哈希 | 避免 SQLite 膨胀；与主流剪贴板管理器的"元数据 / 数据分离"实践一致 |
| 剪贴板监听 | NSPasteboard.changeCount 轮询（默认 300ms，前台时缩短） | macOS 无变更通知 API，轮询是唯一可靠手段；配合内容哈希去重降功耗 |
| 全局快捷键 | KeyboardShortcuts（MIT，sindresorhus） | 封装 Carbon HotKey，省去手工维护 |
| 模拟粘贴 | CGEvent 注入 ⌘V | 需辅助功能权限；提供"仅复制不粘贴"降级模式 |
| 同步 | CloudKit 私有库 + NSPersistentCloudKitContainer | 无需自建后端；冲突按"内容哈希同则合并、否则以最新修改为准" |
| MCP | MCP Swift SDK + Hummingbird（HTTP）或纯 swift-nio | 官方 SDK 提供协议与 OAuth 构件；server 仅绑 127.0.0.1 |
| 崩溃 / 分析 | 首版不接第三方 SDK；如需则 Sentry（自托管或云） | 隐私优先，减少审核与合规负担 |
| 依赖管理 | SPM | 无 CocoaPods / Carthage |

---

## 4. 系统架构

```
┌────────────────────────────── App (SwiftUI 生命周期) ──────────────────────────────┐
│                                                                                    │
│  AppUI                 AppCore                   AppStorage            AppSync     │
│  ├─ PanelController    ├─ ClipboardMonitor       ├─ CoreDataStack      ├─ CloudKit │
│  │   (NSPanel 唤起)    │   (changeCount 轮询)    │   (PersistentCont.) │   镜像同步 │
│  ├─ HistoryView        ├─ PasteService           ├─ PayloadStore       └────────────┘
│  │   (卡片流/搜索)     │   (CGEvent ⌘V 注入)     │   (外置文件+哈希)                │
│  ├─ StackView          ├─ StackEngine            ├─ SearchIndex(FTS5)    AppMCP      │
│  ├─ PinboardsView      │   (顺序/反序/撤销)      └─────────────────────  ├─ HTTPServer│
│  └─ SettingsView       ├─ ExclusionRules                                │  (127.0.0.1)│
│                        └─ ThumbnailService                              ├─ TokenAuth  │
│                                                                         └─ Tools      │
│  LoginItem Helper：仅负责登录时拉起主程序（SMAppService）                            │
└──────────────────────────────────────────────────────────────────────────────────────┘
```

模块以 SPM local packages 划分，单向依赖：`AppUI / AppMCP → AppCore → AppStorage`，`AppSync` 仅依赖 `AppStorage`。

---

## 5. 数据模型（CoreData）

| 实体 | 关键字段 | 说明 |
|---|---|---|
| `ClipItem` | id(UUID)、contentHash(唯一索引)、type(枚举)、plainText、previewText、createdAt、lastUsedAt、useCount、isPinned、sourceAppID(关系) | 元数据主表；contentHash 兼作同步去重键 |
| `ClipPayload` | id、item(关系 1:1)、filePath、byteSize、uti、sha256 | 外置内容描述；小文本可直接内联 plainText |
| `Collection` | id、name、sortIndex、createdAt | 收藏夹 |
| `CollectionItem` | collection(关系)、item(关系)、pinnedAt | 多对多关联，级联策略：删收藏夹不删历史项 |
| `SourceApp` | bundleID(唯一)、displayName、iconPath | 来源应用 |
| `DeviceInfo` | id、name、lastSyncAt | 同步设备管理 |
| `SyncMapping` | localID、ckRecordID、pendingOp | CloudKit 映射与离线待同步队列 |

队列（Stack）状态不入库：`StackState`（有序 itemID 数组 + 方向 + 指针）存内存，持久化到 App Group 的 JSON，崩溃可恢复。

索引：`ClipItem` 的 `plainText / previewText / sourceApp` 同步写入 FTS5 虚拟表 `item_fts(item_id, text, app)`；写入与主库同事务，删除同步清理。

---

## 6. 关键流程

### 6.1 监听与入库
轮询检测 changeCount 变化 → 按排除规则过滤（排除列表应用、`*TransientType` / `*ConcealedType` 等系统约定类型、密码管理器惯例类型）→ 计算内容哈希去重（已存在则仅提升 lastUsedAt / useCount）→ 写 CoreData + FTS（同事务）→ 大内容落盘 → 异步生成缩略图 / OCR（V1.1）。

### 6.2 唤起与粘贴
快捷键 → 记录当前前台应用 → 显示 NSPanel（`.nonactivatingPanel`，底部居中，动画 <150ms）→ 用户选择 → 写回 NSPasteboard → 面板隐藏 → 向前序应用注入 ⌘V（CGEvent，50ms 内完成）。无辅助功能权限时降级为"仅复制"并一次性引导授权。

### 6.3 顺序粘贴队列
多项入队（保持选择顺序）→ 每次粘贴后指针前移并自动装载下一项到剪贴板 → 支持反序切换与整体撤销（恢复入队前剪贴板内容）→ 队空自动关闭。此状态机是产品差异化体验的核心，需独立单元测试覆盖。

### 6.4 MCP 接口（V2）
- 传输：HTTP（Hummingbird），仅绑 127.0.0.1，端口可配（默认自动分配 + 固定可选）；另附 stdio 桥接小工具供仅支持 stdio 的客户端使用（独立 target，读 `APP_MCP_URL` / `APP_MCP_TOKEN` 环境变量）。
- 鉴权：本地 token（Keychain 存储）+ 每会话 `MCP-Session-Id`；默认关闭，设置页显式开启并展示连接片段。
- 工具面（最小集）：`search_items`、`read_item`、`save_item`、`copy_to_clipboard`、`list_collections`、`add_to_collection`、`remove_from_collection`、队列三件套（`stack_add / stack_list / stack_remove`）。
- 安全约束：读操作默认放行；写操作逐项授权开关；删除收藏夹等破坏性操作两段式确认（先预览、`confirm: true` 才执行）；全部操作写审计日志。

---

## 7. 权限、沙盒与分发

| 项 | 方案 |
|---|---|
| App Sandbox | 开启；entitlements：network.client、network.server（MCP）、iCloud CloudKit、App Group、user-selected 只读文件 |
| 辅助功能权限 | 仅"模拟粘贴"需要；首次使用时引导，提供降级模式 |
| 登录启动 | SMAppService 登录项 Helper，系统设置可管理 |
| 分发 | 先 Developer ID + 公证直接分发（迭代快、权限灵活）；MAS 版作为后续渠道评估（沙盒对全局事件注入无额外限制，但需复核） |
| 隐私 | 全部数据本地优先；无账号体系；设置页提供"一键清空历史"与数据目录直达 |

---

## 8. 性能与质量目标

- 10 万条历史下：面板打开 <100ms、搜索 P95 <50ms、滚动 60fps（缩略图惰性加载 + 异步解码）。
- 常驻内存 <150MB；轮询 CPU 占用可忽略（后台降频）。
- 单测覆盖：去重 / 哈希、FTS 一致性、Stack 状态机、同步冲突合并、MCP 工具鉴权与两段式删除。
- 压力测试：连续复制 1 万条混合内容不丢不错序。

---

## 9. 里程碑

| 阶段 | 交付物 | 验收标准 |
|---|---|---|
| M1 骨架 | Xcode 工程 + SPM 模块 + 监听入库 + 最简面板 | 复制内容可见可搜可回贴 |
| M2 MVP 完整 | 收藏夹、Stack、设置、快捷键、排除规则 | 第 2.1 节功能全部可用，性能达标 |
| M3 打磨 | UI 定稿、动画、音效、空态 / 错误态 | 内部试用版（TestFlight / 直接分发） |
| M4 V1.1 | iCloud 同步、OCR、App Intents | 双 Mac 同步一致，截图可搜 |
| M5 V2 | MCP server + stdio 桥 + 审计日志 | AI 客户端完成只读与受控写操作 |

---

## 10. 风险与对策

| 风险 | 对策 |
|---|---|
| 无官方剪贴板变更通知，轮询耗电 / 漏检 | changeCount 轻量轮询 + 前后台动态频率；漏检率纳入压测 |
| 长列表 / 大量图片性能 | 元数据与 payload 分离、缩略图缓存、必要时列表层降级 AppKit |
| 同步冲突与重复 | 内容哈希天然幂等；冲突合并规则单测覆盖 |
| App Store 4.1 仿冒审核 | 自主 UI + 自主品牌 + 功能差异化（MCP / 隐私优先） |
| MCP 写操作被滥用 | 默认关闭、回环绑定、token、逐项授权、两段式删除、审计日志 |

---

## 11. 待确认事项

1. **产品名 / bundle id 前缀**（决定工程命名与品牌）。——暂用占位名 ClipDeck。
2. **MVP 范围**：按 2.1 节全量，或裁剪（如 Stack 延后到 V1.1）。
3. **首发分发渠道**：直接分发（推荐）或 MAS 优先。
4. UI 风格方向：深 / 浅色、卡片信息密度、是否提供迷你模式。

---

## 12. 实现进度（2026-11-29）

工程：`clipboard-manager/`，SPM + 纯 AppKit 外壳（本机仅有 Command Line Tools，无完整 Xcode，SwiftUI 场景宏不可用）。构建：`Scripts/build-app.sh [debug|release]`。

| 功能 | 状态 |
|---|---|
| 剪贴板监听、分类（文本/富文本/链接/图片/文件/颜色）、去重 | ✅ |
| 全屏面板、自适应卡片网格、方向键二维导航、全文搜索 | ✅ |
| 按类型 / 来源应用 / 收藏夹筛选，三种排序 | ✅ |
| 回车粘贴、⌥↵ 纯文本粘贴、空格多选合并粘贴、⌘A 全选 | ✅ |
| 编辑项目（⌘E）、新建文本项（⌘N） | ✅ |
| 收藏夹建 / 改名 / 删除（设置页），⌘B 收藏 | ✅ |
| 顺序粘贴队列：⇧↵ 入队、反序、清空 | ✅ |
| 暂停记录（菜单 / ⌘M）、历史条数上限与保留时长 | ✅ |
| 忽略应用 / 机密内容 / 临时内容 | ✅ |
| 自定义全局快捷键（录制）、面板高度设置 | ✅ |
| Quick Look 预览、链接预览、图片编辑（旋转 / 去背景） | 待做 |
| iCloud 同步、共享收藏夹 | 待做 |
| MCP server + stdio 桥 | 待做 |
| 智能建议、小组件、Siri 捷径、音效、新手引导 | 待做 |

> 功能范围参考同类产品的公开功能清单；所有代码为自主实现（干净室原则）。
