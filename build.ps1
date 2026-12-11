$ErrorActionPreference = "Stop"
$utf8NoBom = New-Object System.Text.UTF8Encoding($false)

$ProjectRoot = Split-Path -Parent $MyInvocation.MyCommand.Path
$SrcDir = Join-Path $ProjectRoot "src"
$DistDir = Join-Path $ProjectRoot "dist"
$PluginInstallDir = Join-Path $env:USERPROFILE ".gemini\config\plugins\community-plugin-store"

if (-not (Test-Path -LiteralPath $DistDir)) {
    New-Item -ItemType Directory -Path $DistDir -Force | Out-Null
}

# 1. 内联 @modelcontextprotocol/ext-apps SDK 到单文件 app.html
$sdkRaw = [System.IO.File]::ReadAllText((Join-Path $SrcDir "ext-apps.mjs"), $utf8NoBom)
$m = [regex]::Match($sdkRaw, 'export\{([^}]+)\};?\s*$')
if (-not $m.Success) {
    throw "未能在 ext-apps.mjs 末尾找到 export 语句。"
}

$exportBody = $m.Groups[1].Value
$pairs = @{}
foreach ($part in ($exportBody -split ',')) {
    $p = $part.Trim()
    if ($p -match '^(\S+)\s+as\s+(\S+)$') {
        $pairs[$Matches[2]] = $Matches[1]
    } else {
        $pairs[$p] = $p
    }
}

$appVar = $pairs["App"]
$themeVar = $pairs["applyDocumentTheme"]
$varsVar = $pairs["applyHostStyleVariables"]
if (-not $appVar -or -not $themeVar -or -not $varsVar) {
    throw "未能解析 ext-apps.mjs 导出符号 (App=$appVar, applyDocumentTheme=$themeVar, applyHostStyleVariables=$varsVar)"
}

$sdkPatched = $sdkRaw.Substring(0, $m.Index) + "`nconst App = $appVar, applyDocumentTheme = $themeVar, applyHostStyleVariables = $varsVar;`n"

$uiTemplate = [System.IO.File]::ReadAllText((Join-Path $SrcDir "ui.html"), $utf8NoBom)
$marker = "/* __EXT_APPS_SDK__ */"
if ($uiTemplate.IndexOf($marker) -lt 0) {
    throw "ui.html 中缺少 $marker 占位符"
}
$appHtml = $uiTemplate.Replace($marker, $sdkPatched)
[System.IO.File]::WriteAllText((Join-Path $DistDir "app.html"), $appHtml, $utf8NoBom)
Write-Host "[Build] 已生成单文件 UI: $(Join-Path $DistDir 'app.html') ($([math]::Round($appHtml.Length / 1KB, 1)) KB)"

# 2. 打包安装到 Antigravity 插件目录
New-Item -ItemType Directory -Path $PluginInstallDir -Force | Out-Null
New-Item -ItemType Directory -Path (Join-Path $PluginInstallDir "dist") -Force | Out-Null
New-Item -ItemType Directory -Path (Join-Path $PluginInstallDir "data") -Force | Out-Null
New-Item -ItemType Directory -Path (Join-Path $PluginInstallDir "assets") -Force | Out-Null

$pluginJson = @'
{
  "name": "community-plugin-store",
  "displayName": "社区插件市场",
  "version": "1.0.0",
  "description": "内置于 Antigravity 侧边栏的社区插件与技能市场：聚合社区目录与 GitHub 仓库，支持搜索、预览安全详情及一键安装/卸载本地技能与插件。",
  "logo": "assets/logo.svg",
  "suggestedPrompts": [
    "打开社区插件市场看看有哪些好用的扩展",
    "检查我本地已经安装了哪些社区技能和插件",
    "帮我从社区插件市场搜索汉化或上下文看板插件"
  ]
}
'@

$mcpConfigJson = @'
{
  "mcpServers": {
    "store": {
      "command": "powershell.exe",
      "args": [
        "-NoProfile",
        "-ExecutionPolicy",
        "Bypass",
        "-File",
        "${PLUGIN_ROOT}/server.ps1",
        "-DataDir",
        "${PLUGIN_DATA}"
      ]
    }
  }
}
'@

[System.IO.File]::WriteAllText((Join-Path $PluginInstallDir "plugin.json"), $pluginJson, $utf8NoBom)
[System.IO.File]::WriteAllText((Join-Path $PluginInstallDir "mcp_config.json"), $mcpConfigJson, $utf8NoBom)
Copy-Item -LiteralPath (Join-Path $SrcDir "server.ps1") -Destination (Join-Path $PluginInstallDir "server.ps1") -Force
Copy-Item -LiteralPath (Join-Path $SrcDir "install_worker.ps1") -Destination (Join-Path $PluginInstallDir "install_worker.ps1") -Force
Copy-Item -LiteralPath (Join-Path $DistDir "app.html") -Destination (Join-Path $PluginInstallDir "dist\app.html") -Force
Copy-Item -LiteralPath (Join-Path $SrcDir "catalog.json") -Destination (Join-Path $PluginInstallDir "data\catalog.json") -Force
Copy-Item -LiteralPath (Join-Path $ProjectRoot "assets\logo.svg") -Destination (Join-Path $PluginInstallDir "assets\logo.svg") -Force

Write-Host "[Install] 已部署插件到: $PluginInstallDir" -ForegroundColor Green
