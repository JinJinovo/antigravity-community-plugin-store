param(
    [Parameter(Mandatory = $true)][string]$RepoUrl,
    [Parameter(Mandatory = $true)][string]$StatusFile,
    [string]$ItemName = "",
    [string]$Subpath = ""
)

$ErrorActionPreference = "Stop"
$ProgressPreference = "SilentlyContinue"
$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
Add-Type -AssemblyName System.IO.Compression.FileSystem

$SkillsRoot = Join-Path $env:USERPROFILE ".gemini\config\skills"
$PluginsRoot = Join-Path $env:USERPROFILE ".gemini\config\plugins"

function Write-Status {
    param(
        [int]$Percent,
        [string]$Stage,
        [bool]$Done = $false,
        [bool]$Ok = $false,
        [bool]$Unsupported = $false,
        [string]$Message = "",
        [string]$Path = ""
    )
    $obj = @{
        percent     = $Percent
        stage       = $Stage
        done        = $Done
        ok          = $Ok
        unsupported = $Unsupported
        message     = $Message
        path        = $Path
    }
    $json = $obj | ConvertTo-Json -Depth 5 -Compress
    $tmp = "$StatusFile.tmp"
    [System.IO.File]::WriteAllText($tmp, $json, $utf8NoBom)
    Move-Item -LiteralPath $tmp -Destination $StatusFile -Force
}

function Parse-GitHubRepo {
    param([string]$UrlOrSlug)
    $clean = $UrlOrSlug.Trim() -replace '\.git$', '' -replace '/+$', ''
    if ($clean -match '^https?://github\.com/([^/]+)/([^/]+)') {
        return @{ owner = $Matches[1]; repo = $Matches[2]; url = "https://github.com/$($Matches[1])/$($Matches[2])" }
    }
    if ($clean -match '^([A-Za-z0-9_.-]+)/([A-Za-z0-9_.-]+)$') {
        return @{ owner = $Matches[1]; repo = $Matches[2]; url = "https://github.com/$($Matches[1])/$($Matches[2])" }
    }
    return $null
}

$tmpDir = Join-Path ([System.IO.Path]::GetTempPath()) ("agy_inst_" + [Guid]::NewGuid().ToString("N"))
New-Item -ItemType Directory -Path $tmpDir -Force | Out-Null

try {
    Write-Status -Percent 5 -Stage "正在解析仓库地址..."
    $parsed = Parse-GitHubRepo -UrlOrSlug $RepoUrl
    if (-not $parsed) {
        throw "无法识别 GitHub 仓库地址: $RepoUrl"
    }

    $zipPath = Join-Path $tmpDir "repo.zip"
    $urls = @(
        "https://github.com/$($parsed.owner)/$($parsed.repo)/archive/HEAD.zip",
        "https://github.com/$($parsed.owner)/$($parsed.repo)/archive/refs/heads/main.zip",
        "https://github.com/$($parsed.owner)/$($parsed.repo)/archive/refs/heads/master.zip"
    )

    $downloaded = $false
    foreach ($u in $urls) {
        try {
            Write-Status -Percent 10 -Stage "正在连接 GitHub 下载压缩包..."
            $req = [System.Net.HttpWebRequest]::Create($u)
            $req.Method = "GET"
            $req.UserAgent = "Antigravity-Community-Store/1.0"
            $req.Timeout = 30000
            $req.ReadWriteTimeout = 30000
            $resp = $req.GetResponse()
            $totalBytes = $resp.ContentLength
            $stream = $resp.GetResponseStream()
            $fs = [System.IO.File]::Create($zipPath)
            try {
                $buffer = New-Object byte[] 65536
                $totalRead = 0L
                $lastTick = [Environment]::TickCount
                while (($read = $stream.Read($buffer, 0, $buffer.Length)) -gt 0) {
                    $fs.Write($buffer, 0, $read)
                    $totalRead += $read
                    $now = [Environment]::TickCount
                    if (($now - $lastTick) -ge 450) {
                        $lastTick = $now
                        $mb = [math]::Round($totalRead / 1MB, 1)
                        if ($totalBytes -gt 0) {
                            $pct = [Math]::Min(68, 10 + [int](($totalRead * 58) / $totalBytes))
                            $totMb = [math]::Round($totalBytes / 1MB, 1)
                            Write-Status -Percent $pct -Stage "正在下载仓库... $mb MB / $totMb MB"
                        } else {
                            $pct = [Math]::Min(65, 15 + [int]([Math]::Min(50, $mb * 2)))
                            Write-Status -Percent $pct -Stage "正在下载仓库... 已下载 $mb MB"
                        }
                    }
                }
            } finally {
                $fs.Close()
                $stream.Close()
                $resp.Close()
            }
            if ((Test-Path -LiteralPath $zipPath) -and ((Get-Item -LiteralPath $zipPath).Length -gt 0)) {
                $downloaded = $true
                break
            }
        } catch {}
    }

    if (-not $downloaded) {
        throw "下载仓库压缩包失败，请检查网络或确认仓库可公开访问。"
    }

    Write-Status -Percent 72 -Stage "正在解压仓库文件..."
    $extractDir = Join-Path $tmpDir "unzipped"
    [System.IO.Compression.ZipFile]::ExtractToDirectory($zipPath, $extractDir)
    $rootFolder = Get-ChildItem -LiteralPath $extractDir -Directory | Select-Object -First 1
    if (-not $rootFolder) {
        throw "解压后未找到仓库目录。"
    }

    # 如果是指定安装单个子技能
    if (-not [string]::IsNullOrWhiteSpace($Subpath)) {
        Write-Status -Percent 85 -Stage "正在安装指定子技能..."
        $srcDir = if ($Subpath -eq ".") { $rootFolder.FullName } else { Join-Path $rootFolder.FullName ($Subpath -replace '/', '\') }
        if (-not (Test-Path -LiteralPath $srcDir)) {
            throw "未在仓库中找到子技能目录: $Subpath"
        }
        $cleanName = if ($ItemName) { ($ItemName -replace '[^a-zA-Z0-9._-]', '-') } else { ($parsed.repo -replace '[^a-zA-Z0-9._-]', '-') }
        if (-not (Test-Path -LiteralPath $SkillsRoot)) { New-Item -ItemType Directory -Path $SkillsRoot -Force | Out-Null }
        $dest = Join-Path $SkillsRoot $cleanName
        if (Test-Path -LiteralPath $dest) { Remove-Item -LiteralPath $dest -Recurse -Force }
        Copy-Item -LiteralPath $srcDir -Destination $dest -Recurse -Force
        Write-Status -Percent 100 -Stage "安装完成" -Done $true -Ok $true -Path $dest -Message "已单独安装技能「$cleanName」到 $dest（下一轮对话即可触发）"
        exit 0
    }

    $hasPluginJson = Test-Path -LiteralPath (Join-Path $rootFolder.FullName "plugin.json")
    $hasSkillMd = Test-Path -LiteralPath (Join-Path $rootFolder.FullName "SKILL.md")

    if ($hasPluginJson) {
        Write-Status -Percent 88 -Stage "正在安装 Antigravity 插件..."
        $pRaw = [System.IO.File]::ReadAllText((Join-Path $rootFolder.FullName "plugin.json"), $utf8NoBom) | ConvertFrom-Json
        $dirName = if ($pRaw -and $pRaw.name) { ($pRaw.name -replace '[^a-zA-Z0-9._-]', '-') } else { $parsed.repo }
        if (-not (Test-Path -LiteralPath $PluginsRoot)) { New-Item -ItemType Directory -Path $PluginsRoot -Force | Out-Null }
        $dest = Join-Path $PluginsRoot $dirName
        if (Test-Path -LiteralPath $dest) { Remove-Item -LiteralPath $dest -Recurse -Force }
        Copy-Item -LiteralPath $rootFolder.FullName -Destination $dest -Recurse -Force
        Write-Status -Percent 100 -Stage "安装完成" -Done $true -Ok $true -Path $dest -Message "已安装为 Antigravity 插件：$dest（可在 Customizations 页面启用或直接生效）"
        exit 0
    }

    if ($hasSkillMd) {
        Write-Status -Percent 88 -Stage "正在安装全局技能..."
        $dirName = $parsed.repo -replace '[^a-zA-Z0-9._-]', '-'
        if (-not (Test-Path -LiteralPath $SkillsRoot)) { New-Item -ItemType Directory -Path $SkillsRoot -Force | Out-Null }
        $dest = Join-Path $SkillsRoot $dirName
        if (Test-Path -LiteralPath $dest) { Remove-Item -LiteralPath $dest -Recurse -Force }
        Copy-Item -LiteralPath $rootFolder.FullName -Destination $dest -Recurse -Force
        Write-Status -Percent 100 -Stage "安装完成" -Done $true -Ok $true -Path $dest -Message "已安装为全局技能：$dest（下一轮对话即可触发）"
        exit 0
    }

    Write-Status -Percent 80 -Stage "正在扫描技能合集目录..."
    $nestedSkills = @(Get-ChildItem -LiteralPath $rootFolder.FullName -Filter "SKILL.md" -Recurse -ErrorAction SilentlyContinue)
    if ($nestedSkills.Count -gt 0) {
        if (-not (Test-Path -LiteralPath $SkillsRoot)) { New-Item -ItemType Directory -Path $SkillsRoot -Force | Out-Null }
        $count = 0
        $total = $nestedSkills.Count
        foreach ($sFile in $nestedSkills) {
            $sDir = $sFile.Directory
            $sName = $sDir.Name -replace '[^a-zA-Z0-9._-]', '-'
            if ([string]::IsNullOrWhiteSpace($sName)) { continue }
            $dest = Join-Path $SkillsRoot $sName
            if (Test-Path -LiteralPath $dest) { Remove-Item -LiteralPath $dest -Recurse -Force }
            Copy-Item -LiteralPath $sDir.FullName -Destination $dest -Recurse -Force
            $count++
            if (($count % 10) -eq 0 -or $count -eq $total) {
                $pct = 82 + [int](($count * 16) / $total)
                Write-Status -Percent $pct -Stage "正在安装技能合集 ($count / $total)..."
            }
        }
        Write-Status -Percent 100 -Stage "安装完成" -Done $true -Ok $true -Path $SkillsRoot -Message "已从该合集仓库批量安装 $count 个技能到 $SkillsRoot"
        exit 0
    }

    Write-Status -Percent 100 -Stage "需要手动处理" -Done $true -Ok $false -Unsupported $true -Path $parsed.url -Message "该仓库不包含标准 plugin.json 或 SKILL.md（可能是独立软件、MCP 服务或客户端补丁），请点击「打开 GitHub 仓库」按 README 说明安装。"
} catch {
    Write-Status -Percent 100 -Stage "安装出错" -Done $true -Ok $false -Message $_.Exception.Message
} finally {
    if (Test-Path -LiteralPath $tmpDir) {
        Remove-Item -LiteralPath $tmpDir -Recurse -Force -ErrorAction SilentlyContinue
    }
}
