> [!IMPORTANT]
> **本仓库已归档并停止更新。**
>
> Yomihime 已彻底放弃“桌面前端 + 独立 `Suwayomi-Server` 后端”的前后端分离架构，重构为**完全一体化的纯原生 Windows 桌面应用**并迁移至新仓库：
>
> 👉 **请前往新仓库：[https://github.com/bainiao0706/Yomihime-native](https://github.com/bainiao0706/Yomihime-native)**

<div align="center">

<img src="docs/images/icon.png" width="128" alt="Yomihime icon">

# Yomihime

**面向 Windows 桌面端的现代化开源漫画阅读器与个人漫画库管理工作台**

在电脑大屏上，获得接近 Komikku / Mihon 的一站式追漫体验：
多图源聚合搜索、书架与更新管理、双页对开与条漫阅读、离线下载、隐私保护，一应俱全。

[![Platform](https://img.shields.io/badge/platform-Windows%20x64-blue)](#系统要求)
[![Flutter](https://img.shields.io/badge/Flutter-3.50.4-02569B?logo=flutter)](#技术架构)
[![Backend](https://img.shields.io/badge/backend-Suwayomi--Server-orange)](#技术架构)
[![Release](https://img.shields.io/github/v/release/bainiao0706/Yomihime)](https://github.com/bainiao0706/Yomihime/releases)

[下载](#下载与安装) · [功能](#核心功能) · [截图](#截图) · [构建](#从源码构建) · [致谢](#致谢)

</div>

---

## 简介

Yomihime 解决桌面端看漫画的三个痛点：

1. **桌面端缺少体验接近移动端 Komikku / Mihon 的原生阅读器**；
2. **多站点看漫要频繁切换网站**，或为单个图源单独写适配代码；
3. **大屏、宽屏、竖屏分屏以及键鼠 / 手柄操作**缺少针对性优化。

它采用「前后端分离、通用扩展驱动」的架构：Flutter 前端负责高帧率 UI 与原生阅读器体验，定制的 Suwayomi-Server 后端负责通用扩展运行、图源抓取与数据管理。安装通用 Tachiyomi / Mihon / Komikku 生态扩展后，即可跨源聚合搜索、统一管理书架与阅读进度。

## 截图

| 书架 | 漫画详情 |
| --- | --- |
| ![书架](docs/images/library.png) | ![详情](docs/images/detail.png) |

| 双页对开阅读 | 单页阅读 |
| --- | --- |
| ![双页](docs/images/reader-double.jpg) | ![单页](docs/images/reader-single.png) |

| 全局搜索 | 外观设置 |
| --- | --- |
| ![搜索](docs/images/search.png) | ![设置](docs/images/settings.png) |

## 核心功能

### 书架与追更

- **书架**：分类标签页、网格 / 列表视图、可调列数与卡片尺寸；四栏筛选浮层（筛选 / 排序 / 显示 / 分组），支持已下载、未读、已加书签、已完结、自定义更新频率、隐藏分类等记忆化高速筛选；顶部「继续阅读」横条；更新书架、随机打开、同步书架等快捷操作。
- **更新**：按已下载 / 未读 / 已加书签 / 排除翻译组筛选；内置**更新日历**，根据章节历史间隔估算预计更新日期；后台更新完成触发 **Windows 原生通知**（可配置成功 / 失败与隐藏敏感详情）。
- **历史**：搜索与筛选（未读完漫画 / 章节、不在书架的作品）、多选批量管理、未入库作品一键加入书架。
- **自定义导航**：书架、更新、历史、浏览、更多五大模块支持自定义排序。

### 图源与扩展

- **聚合全局搜索**：按已置顶 / 全部 / 有结果筛选图源，**图源搜索优先级可由用户自定义排序**，结果顺序可控。
- **扩展插件管理**：添加插件仓库、在线安装 / 卸载、检测更新与全部更新；支持本地导入通用 **APK / JAR** 扩展；图源语言筛选、18+ 插件显隐切换。
- 图源独立设置、登录态管理、汉化组筛选、相似 / 相关作品推荐。
- **作品跨源迁移**与重复作品检测。

### 原生桌面阅读器

- **多种阅读模式**：从左至右、从右至左、从上至下分页、条漫连续滚动、双页对开及反向双页；每部作品可保存独立阅读设置。
- **窗口比例自适应**：拖拽改变窗口大小时条漫自动锚定当前阅读位置不跳页；双页模式在窗口变窄为竖屏时自动临时切换单页，拉宽后自动恢复，全程保持页码且不改动用户设置。
- **视觉增强**：背景模式（跟随主题 / 纯黑 / 纯白 / 深灰 / 护眼暖色）、暗度遮罩、色彩滤镜（灰度 / 暖色 / 怀旧 / 反色）、裁剪白边、页间距与侧边留白。
- 宽页自动旋转 / 拆分、长条漫自动识别、自动翻页、自动全屏、空闲隐藏鼠标；双击 / 长按局部放大、保存原图、章节过渡页；跳过已读 / 重复章节；页码与时间电量指示。

### 桌面端效率

- **全局快速切换器（Ctrl+K）**：快速搜索书架作品、图源并执行高频动作。
- **全页面右键菜单**：13 个场景专属适配（书架卡片、继续阅读、更新列表、历史、图源浏览、全局搜索、章节行、更新日历、下载队列等）。
- **键盘快捷键与 Xbox 手柄**：纯 Dart FFI 调用 Windows 原生 XInput，最多 4 个手柄槽位、60Hz 轮询；18 项阅读器与全局导航动作可自由绑定，支持冲突检测、摇杆死区与滚动速度调节。默认左摇杆滚动条漫、右摇杆缩放、RT/LT 切章、Y 呼出工具栏、Menu 打开目录、RB/LB 切换标签。
- **窗口尺寸全适配**：顶栏搜索、弹窗、筛选浮层、设置侧栏、网格列数与详情页头图均随窗口自适应；超宽屏自动居中限宽，极窄窗自动垂直堆叠。
- **双界面风格**：Material 3 与 Fluent UI，浅色 / 深色 / AMOLED 纯黑模式。

### 下载、同步与隐私

- **离线下载**：批量下载章节、下载队列管理（置顶 / 上移 / 下移 / 移出，并发与线程数可调）、导出 CBZ、已下载内容管理。
- **备份与同步**：导出 / 导入通用 `.tachibk` 备份（兼容 Komikku / Mihon / Suwayomi）；WebDAV 自动 / 手动云同步；阅读进度追踪器与 KoSync 跨设备同步。
- **全覆盖隐私保护**：根级应用锁（覆盖所有路由、弹窗与 Ctrl+K，后台自动重锁）；**隐藏锁定分类全链路屏蔽**——同步隐藏书架、继续阅读、更新、日历、历史、已下载、统计、快速切换与后台更新通知详情；无痕模式阅读不写入历史。
- 阅读统计、库更新错误中心与重试、5 步首次启动引导、统一设置中心（支持关键词搜索）。

## 下载与安装

前往 [Releases](https://github.com/bainiao0706/Yomihime/releases) 下载最新 Windows x64 压缩包，解压后运行 `Yomihime.exe` 即可。软件内支持通过 GitHub Releases 检查更新。

首次启动会进入 5 步引导（欢迎、主题外观、后端连接、目录与隐私、完成），之后可在「设置 → 外观」中随时重新打开。

### 系统要求

- Windows 10 / 11（x64）
- 本地托管后端需要 JDK（Yomihime 会自动查找真实的 `java.exe`）；也可连接远程 Suwayomi-Server

## 技术架构

```
┌─────────────────────────────┐        GraphQL / REST        ┌──────────────────────────────┐
│  Flutter 前端（Windows 原生） │  ◄────────────────────────►  │  定制 Suwayomi-Server 后端    │
│  · Material 3 / Fluent UI   │      127.0.0.1:4567          │  · 通用扩展（APK / JAR）运行   │
│  · 原生阅读器引擎            │      （本地托管模式）          │  · 图源抓取 / 书架与历史数据库  │
│  · 键鼠 / Xbox 手柄          │                              │  · 下载队列 / 更新检查 / 备份   │
│  · 隐私保护 / 桌面通知       │                              │  · 追踪器对接                  │
└─────────────────────────────┘                              └──────────────────────────────┘
```

- **前端**（`frontend_flutter/`）：Flutter 3.50.4 / Dart 3.14.4 构建 Windows 原生 Release；核心业务模块位于 `lib/suwayomi/`，与阅读器内核（`lib/pages/reader/`）、设置外壳（`lib/pages/settings/`）解耦。
- **后端**（`backend/`，基于 Suwayomi-Server 定制）：Kotlin / JVM（JDK 25 / Gradle），打包为独立 shadow JAR。本地托管模式默认仅监听 `127.0.0.1:4567`，自动关闭后端自带 WebUI 与托盘；启动 Yomihime 时自动拉起后端、退出时自动终止；数据与日志存放在 `%LOCALAPPDATA%\Yomihime\Suwayomi`，日志超过 5 MB 自动轮转。也支持连接远程服务器。
- **性能优化**：封面按设备像素比计算缓存尺寸、筛选 / 排序 / 计数记忆化、下载进度 80ms 合并刷新、阅读器局部重绘与 256 MiB 桌面缓存等。

## 从源码构建

GitHub Actions（`.github/workflows/build.yml`）会在 main 分支推送、PR、`v*` 标签与手动触发时，并行构建后端 JAR（ubuntu-latest + JDK 25）与前端 Windows Release 压缩包（windows-latest + Flutter 3.50.4）；推送 `v*` 标签时自动汇总产物并发布 GitHub Release。

本地构建：

```powershell
# 后端（需要 JDK 25）
cd backend
./gradlew shadowJar

# 前端（需要 Flutter 3.50.4）
cd frontend_flutter
flutter pub get
flutter build windows --release
```

## 适合谁

- 想在 Windows 上获得类似 Komikku / Mihon 一站式体验的漫画读者；
- 同时管理大量跨图源在线漫画与本地下载章节的重度追更用户；
- 习惯宽屏双页对开、分屏竖窗条漫、右键菜单、键盘快捷键，或躺着用 Xbox 手柄翻页的桌面用户；
- 重视阅读隐私、本地离线备份与多设备进度同步的个人用户。

## 致谢

- [PicaComic](https://github.com/ccbkv/PicaComic) —— 前端阅读器外壳与部分底层代码来源（MIT）
- [Komikku](https://github.com/komikku-app/komikku) —— 功能与交互设计参考（Apache-2.0）
- [Suwayomi-Server](https://github.com/Suwayomi/Suwayomi-Server) —— 通用扩展与后端核心（MPL-2.0，含部分 Apache-2.0 代码）
- Tachiyomi / Mihon 生态与所有扩展作者

## 声明

Yomihime 本身不提供任何漫画内容。所有内容均由用户自行安装的第三方扩展提供，内容的合法性与版权归其各自权利人所有，请在遵守当地法律法规的前提下使用。

## 许可证

Yomihime 自有代码以 **Apache License 2.0** 发布（见根目录 [LICENSE](LICENSE)）。项目同时基于多个开源项目构建，各上游部分遵循其原始许可证，完整归属见 [NOTICE](NOTICE) 与 `THIRD_PARTY_LICENSES/`：

- **前端**（`frontend_flutter/`）：基于 [PicaComic](https://github.com/ccbkv/PicaComic)（MIT）与 [Komikku](https://github.com/komikku-app/komikku)（Apache-2.0）的代码与设计，Yomihime 前端代码以 **Apache License 2.0** 发布，原始版权与许可声明保留在源码中。
- **后端**（`backend/`）：基于 [Suwayomi-Server](https://github.com/Suwayomi/Suwayomi-Server) 定制，以 **Mozilla Public License 2.0** 发布；对上游文件的修改同样以 MPL-2.0 开源，源码随本仓库提供。

完整许可文本见仓库根目录及各子目录的 `LICENSE` 文件。

---

> [!IMPORTANT]
> **本仓库已归档并停止更新。**
>
> Yomihime 已彻底放弃“桌面前端 + 独立 `Suwayomi-Server` 后端”的前后端分离架构，重构为**完全一体化的纯原生 Windows 桌面应用**并迁移至新仓库：
>
> 👉 **请前往新仓库：[https://github.com/bainiao0706/Yomihime-native](https://github.com/bainiao0706/Yomihime-native)**

<div align="center">
<sub>Yomihime —— 在桌面上，好好读漫画。</sub>
</div>
