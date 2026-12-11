# Antigravity 社区插件市场 (Community Plugin Store)

一个直接内置在 **Google Antigravity** 桌面端侧边栏与辅助栏中的 **MCP App 社区插件与技能市场**。无需切换外部浏览器或命令行，即可在软件内部浏览社区目录、检索 GitHub 高星仓库、展开大仓库子技能，并一键安装或卸载本地扩展。

> 零外部运行时依赖：服务端基于 Windows 原生 PowerShell 5.1 实现，前端内联官方 `@modelcontextprotocol/ext-apps` SDK 打包为单文件 HTML。

---

## 界面预览 / Screenshots

| 插件市场主页 | 已安装管理 |
| :---: | :---: |
| ![社区插件市场](assets/preview-store.png) | ![已安装管理](assets/preview-installed.png) |

---

## 中文介绍

### 核心特性
- **软件内置界面**：以 Antigravity MCP App 形式挂载到客户端 **左侧边栏（`global`）** 与 **右侧辅助栏（`aux_pane`）**，支持浅色/深色主题自动适配。
- **多源聚合与实时发现**：
  - 支持一键同步社区目录（如 `wycocoyu/antigravity-plugin-market`）；
  - 内置精选 MCP 服务与 Antigravity 高星仓库池；
  - 支持 **GitHub 实时发现**，按页拉取 Antigravity 插件、MCP 服务与 Agent 技能仓库，并自动将英文简介批量翻译为中文。
- **大仓库子技能展开与单装**：
  - 支持流式读取 GitHub 仓库压缩包索引其中的全部 `SKILL.md` 子技能（无需受限于 GitHub API 速率限制）；
  - 可在「子技能索引」标签页中按关键词搜索并**单独安装某一个技能**，避免整库全量安装。
- **安全预览与本地管理**：
  - 安装前可预览仓库的 `plugin.json`、`SKILL.md`、`README.md`，并在检测到 `mcp_config.json` 时给出安全提示；
  - 支持查看本地已安装的技能与插件，并支持一键卸载。

### 目录结构
```text
community-plugin-store/
├── assets/
│   └── logo.svg          # 插件图标
├── src/
│   ├── server.ps1        # PowerShell stdio MCP 服务端
│   ├── ui.html           # 前端界面模板
│   ├── catalog.json      # 内置精选仓库目录
│   └── ext-apps.mjs      # @modelcontextprotocol/ext-apps SDK 打包文件
├── dist/
│   └── app.html          # build.ps1 生成的单文件 MCP App 前端
├── build.ps1             # 构建并部署到 ~/.gemini/config/plugins/
└── README.md
```

### 安装与使用（Windows）
#### 方式一：下载 Release 一键部署（推荐）
1. 前往本仓库右侧 [**Releases**](https://github.com/JinJinovo/antigravity-community-plugin-store/releases) 下载最新压缩包并解压。
2. 双击运行 **`一键安装.bat`**。
3. 重启或打开 Antigravity，在左侧边栏或右侧辅助栏 `+` 菜单中打开 **「社区插件市场」** 即可使用。

#### 方式二：源码运行
1. 克隆或下载本仓库到本地。
2. 在 PowerShell 中执行构建与部署脚本：
   ```powershell
   powershell -NoProfile -ExecutionPolicy Bypass -File .\build.ps1
   ```

---

## English Introduction

**Antigravity Community Plugin Store** is a native **MCP App** built directly into **Google Antigravity**'s left sidebar and auxiliary pane. Browse curated community directories, discover popular GitHub repositories, index individual sub-skills from large skill packs, and install or uninstall local skills and plugins—all without leaving the app.

> Zero external runtime dependencies: powered by Windows PowerShell 5.1 on the server side and a self-contained single-file HTML frontend bundling `@modelcontextprotocol/ext-apps`.

### Key Features
- **Native Embedded UI**: Registers `global` (left sidebar) and `aux_pane` (side pane) entrypoints with automatic host theme & CSS variable synchronization.
- **Multi-Source Discovery & Localization**:
  - Syncs community directories (such as `wycocoyu/antigravity-plugin-market`);
  - Includes a curated catalog of MCP servers and Antigravity plugins;
  - Live **GitHub Discovery** with pagination and automatic Chinese translation for repository summaries.
- **Skill-Pack Indexing & Single-Skill Install**:
  - Streams repository archives to index all nested `SKILL.md` definitions without hitting GitHub REST API rate limits;
  - Search and install individual sub-skills directly into `~/.gemini/config/skills/`.
- **Security Preview & Local Management**:
  - Inspect `plugin.json`, `SKILL.md`, `mcp_config.json`, and `README.md` before installing, with explicit warnings when `mcp_config.json` is present;
  - View and uninstall locally installed skills and plugins from the **Installed** tab.

### Project Structure
- `src/server.ps1`: Zero-dependency PowerShell stdio MCP server
- `src/ui.html`: Frontend UI template
- `src/catalog.json`: Built-in curated repository catalog
- `src/ext-apps.mjs`: Bundled `@modelcontextprotocol/ext-apps` SDK
- `build.ps1`: Single-file HTML builder and plugin installer

### Installation (Windows)
#### Option 1: One-Click Release Install (Recommended)
1. Download and extract the latest `.zip` from [**Releases**](https://github.com/JinJinovo/antigravity-community-plugin-store/releases).
2. Double-click **`一键安装.bat`**.
3. Restart or open Antigravity, then launch **Community Plugin Store** from the left sidebar or side-pane `+` menu.

#### Option 2: From Source
1. Clone or download this repository.
2. Run the build & install script:
   ```powershell
   powershell -NoProfile -ExecutionPolicy Bypass -File .\build.ps1
   ```
3. Open **Community Plugin Store** from Antigravity's left sidebar or side-pane `+` menu.
