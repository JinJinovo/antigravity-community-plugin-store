param(
    [string]$DataDir = ""
)

$ErrorActionPreference = "Stop"
$ProgressPreference = "SilentlyContinue"

# 强制 UTF-8（无 BOM）与 TLS 1.2
$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
[Console]::InputEncoding = $utf8NoBom
[Console]::OutputEncoding = $utf8NoBom
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

Add-Type -AssemblyName System.IO.Compression.FileSystem

$ScriptRoot = Split-Path -Parent $MyInvocation.MyCommand.Path
if ([string]::IsNullOrWhiteSpace($DataDir)) {
    $DataDir = Join-Path $env:USERPROFILE ".gemini\config\plugin_data\community-plugin-store"
}
if (-not (Test-Path -LiteralPath $DataDir)) {
    New-Item -ItemType Directory -Path $DataDir -Force | Out-Null
}

$AppHtmlPath = if ($env:COMMUNITY_STORE_APP_HTML -and (Test-Path -LiteralPath $env:COMMUNITY_STORE_APP_HTML)) {
    $env:COMMUNITY_STORE_APP_HTML
} elseif (Test-Path -LiteralPath (Join-Path $ScriptRoot "dist\app.html")) {
    Join-Path $ScriptRoot "dist\app.html"
} else {
    Join-Path $ScriptRoot "app.html"
}

$BuiltinCatalogPath = if (Test-Path -LiteralPath (Join-Path $ScriptRoot "data\catalog.json")) {
    Join-Path $ScriptRoot "data\catalog.json"
} else {
    Join-Path $ScriptRoot "catalog.json"
}

$RemoteCachePath = Join-Path $DataDir "remote_catalog.json"
$GitHubCachePath = Join-Path $DataDir "github_discover.json"
$SubskillsIndexPath = Join-Path $DataDir "subskills_index.json"
$CustomReposPath = Join-Path $DataDir "custom_repos.json"
$JobsDir = Join-Path $DataDir "jobs"
if (-not (Test-Path -LiteralPath $JobsDir)) {
    New-Item -ItemType Directory -Path $JobsDir -Force | Out-Null
}
$WorkerScriptPath = Join-Path $ScriptRoot "install_worker.ps1"
$InstalledMetaPath = Join-Path $DataDir "installed.json"

$SkillsRoot = Join-Path $env:USERPROFILE ".gemini\config\skills"
$PluginsRoot = Join-Path $env:USERPROFILE ".gemini\config\plugins"

function Write-Log {
    param([string]$Message)
    try {
        [Console]::Error.WriteLine("[community-store] $Message")
    } catch {}
}

function Read-JsonFile {
    param([string]$Path, $Default = $null)
    if (-not (Test-Path -LiteralPath $Path)) { return $Default }
    try {
        $raw = [System.IO.File]::ReadAllText($Path, $utf8NoBom)
        if ([string]::IsNullOrWhiteSpace($raw)) { return $Default }
        return ($raw | ConvertFrom-Json)
    } catch {
        return $Default
    }
}

function Write-JsonFile {
    param([string]$Path, $Object)
    $parent = Split-Path -Parent $Path
    if (-not (Test-Path -LiteralPath $parent)) {
        New-Item -ItemType Directory -Path $parent -Force | Out-Null
    }
    $json = $Object | ConvertTo-Json -Depth 12
    [System.IO.File]::WriteAllText($Path, $json, $utf8NoBom)
}

function Parse-GitHubRepo {
    param([string]$UrlOrSlug)
    if ([string]::IsNullOrWhiteSpace($UrlOrSlug)) { return $null }
    $clean = $UrlOrSlug.Trim() -replace '\.git$', '' -replace '/+$', ''
    if ($clean -match '^https?://github\.com/([^/]+)/([^/]+)') {
        return @{ owner = $Matches[1]; repo = $Matches[2]; url = "https://github.com/$($Matches[1])/$($Matches[2])" }
    }
    if ($clean -match '^([A-Za-z0-9_.-]+)/([A-Za-z0-9_.-]+)$') {
        return @{ owner = $Matches[1]; repo = $Matches[2]; url = "https://github.com/$($Matches[1])/$($Matches[2])" }
    }
    return $null
}

function Get-LocalInstalled {
    $list = New-Object System.Collections.ArrayList

    if (Test-Path -LiteralPath $SkillsRoot) {
        foreach ($dir in (Get-ChildItem -LiteralPath $SkillsRoot -Directory -ErrorAction SilentlyContinue)) {
            $skillMd = Join-Path $dir.FullName "SKILL.md"
            $desc = ""
            if (Test-Path -LiteralPath $skillMd) {
                $lines = Get-Content -LiteralPath $skillMd -TotalCount 12 -Encoding UTF8 -ErrorAction SilentlyContinue
                $desc = ($lines | Where-Object { $_ -match '^description:' } | Select-Object -First 1) -replace '^description:\s*', ''
            }
            [void]$list.Add(@{
                id          = "skill:$($dir.Name)"
                name        = $dir.Name
                type        = "skill"
                path        = $dir.FullName
                description = $desc
                removable   = $true
            })
        }
    }

    if (Test-Path -LiteralPath $PluginsRoot) {
        foreach ($dir in (Get-ChildItem -LiteralPath $PluginsRoot -Directory -ErrorAction SilentlyContinue)) {
            $pJsonPath = Join-Path $dir.FullName "plugin.json"
            $pMeta = Read-JsonFile -Path $pJsonPath -Default $null
            $displayName = if ($pMeta -and $pMeta.displayName) { $pMeta.displayName } elseif ($pMeta -and $pMeta.name) { $pMeta.name } else { $dir.Name }
            $desc = if ($pMeta -and $pMeta.description) { [string]$pMeta.description } else { "" }
            [void]$list.Add(@{
                id          = "plugin:$($dir.Name)"
                name        = $dir.Name
                displayName = $displayName
                type        = "plugin"
                path        = $dir.FullName
                description = $desc
                removable   = ($dir.Name -ne "community-plugin-store")
            })
        }
    }

    return ,$list
}

function Get-MergedCatalog {
    $items = New-Object System.Collections.ArrayList
    $seenRepos = @{}

    # 1. 远程缓存（如 wycocoyu 目录）
    $remote = Read-JsonFile -Path $RemoteCachePath -Default $null
    $updatedAt = "本地内置"
    if ($remote -and $remote.plugins) {
        $updatedAt = if ($remote.updatedAt) { [string]$remote.updatedAt } else { "已同步" }
        foreach ($p in $remote.plugins) {
            $repoUrl = if ($p.repo) { [string]$p.repo } else { "" }
            if ($repoUrl) { $seenRepos[$repoUrl.ToLower()] = $true }
            $summary = ""
            if ($p.summary) { $summary = [string]$p.summary }
            elseif ($p.description) { $summary = [string]$p.description }
            [void]$items.Add(@{
                id             = "remote:$($p.id)"
                name           = [string]$p.name
                category       = if ($p.category) { [string]$p.category } else { "workflow" }
                author         = if ($p.author) { [string]$p.author } else { "" }
                stars          = if ($null -ne $p.stars) { [int]$p.stars } else { 0 }
                repo           = $repoUrl
                installCommand = if ($p.installCommand) { [string]$p.installCommand } else { "" }
                mechanism      = if ($p.mechanism) { [string]$p.mechanism } else { "" }
                summary        = $summary
                source         = "wycocoyu 社区目录"
            })
        }
    }

    # 2. 自定义添加的 GitHub 仓库
    $custom = Read-JsonFile -Path $CustomReposPath -Default $null
    if ($custom -and $custom.items) {
        foreach ($c in $custom.items) {
            $repoUrl = [string]$c.repo
            if ($repoUrl -and -not $seenRepos.ContainsKey($repoUrl.ToLower())) {
                $seenRepos[$repoUrl.ToLower()] = $true
                [void]$items.Add(@{
                    id             = [string]$c.id
                    name           = [string]$c.name
                    category       = if ($c.category) { [string]$c.category } else { "custom" }
                    author         = [string]$c.author
                    stars          = if ($null -ne $c.stars) { [int]$c.stars } else { 0 }
                    repo           = $repoUrl
                    installCommand = ""
                    mechanism      = "自定义 GitHub 仓库"
                    summary        = [string]$c.summary
                    source         = "自定义源"
                })
            }
        }
    }

    # 3. GitHub 实时探索缓存
    $gh = Read-JsonFile -Path $GitHubCachePath -Default $null
    if ($gh -and $gh.items) {
        foreach ($g in $gh.items) {
            $repoUrl = [string]$g.repo
            if ($repoUrl -and -not $seenRepos.ContainsKey($repoUrl.ToLower())) {
                $seenRepos[$repoUrl.ToLower()] = $true
                [void]$items.Add(@{
                    id             = [string]$g.id
                    name           = [string]$g.name
                    category       = if ($g.category) { [string]$g.category } else { "workflow" }
                    author         = [string]$g.author
                    stars          = if ($null -ne $g.stars) { [int]$g.stars } else { 0 }
                    repo           = $repoUrl
                    installCommand = ""
                    mechanism      = "GitHub 实时检索"
                    summary        = [string]$g.summary
                    source         = "GitHub 探索"
                })
            }
        }
    }

    # 4. 内置精选
    $builtin = Read-JsonFile -Path $BuiltinCatalogPath -Default $null
    if ($builtin -and $builtin.items) {
        foreach ($b in $builtin.items) {
            $repoUrl = [string]$b.repo
            if ($repoUrl -and -not $seenRepos.ContainsKey($repoUrl.ToLower())) {
                $seenRepos[$repoUrl.ToLower()] = $true
                [void]$items.Add(@{
                    id             = "builtin:$($b.id)"
                    name           = [string]$b.name
                    category       = if ($b.category) { [string]$b.category } else { "workflow" }
                    author         = [string]$b.author
                    stars          = if ($null -ne $b.stars) { [int]$b.stars } else { 0 }
                    repo           = $repoUrl
                    installCommand = ""
                    mechanism      = "精选技能/目录"
                    summary        = [string]$b.summary
                    source         = "内置精选"
                })
            }
        }
    }

    return @{
        updatedAt = $updatedAt
        items     = $items
    }
}

function Translate-ToChinese {
    param([string]$Text)
    if ([string]::IsNullOrWhiteSpace($Text)) { return "" }
    # 如果已包含足够中文字符（如双语或纯中文介绍），直接保留
    if ($Text -match '[\u4e00-\u9fa5]{4,}') { return $Text }
    try {
        $q = [System.Uri]::EscapeDataString($Text)
        $url = "https://translate.googleapis.com/translate_a/single?client=gtx&sl=auto&tl=zh-CN&dt=t&q=$q"
        $resp = Invoke-RestMethod -Uri $url -TimeoutSec 6
        $zh = ($resp[0] | ForEach-Object { $_[0] }) -join ""
        if (-not [string]::IsNullOrWhiteSpace($zh)) { return $zh }
    } catch {
        Write-Log "Translate fallback: $($_.Exception.Message)"
    }
    return $Text
}

function Translate-BatchToChinese {
    param([string[]]$Texts)
    $results = @($Texts)
    $toTranslateIdx = New-Object System.Collections.ArrayList
    $toTranslateStr = New-Object System.Collections.ArrayList

    for ($i = 0; $i -lt $Texts.Count; $i++) {
        $t = $Texts[$i]
        if (-not [string]::IsNullOrWhiteSpace($t) -and -not ($t -match '[\u4e00-\u9fa5]{4,}')) {
            [void]$toTranslateIdx.Add($i)
            [void]$toTranslateStr.Add(($t -replace "`r?`n", " "))
        }
    }

    if ($toTranslateIdx.Count -eq 0) { return $results }

    # 分批（每批 10 条）合并翻译，大幅减少 HTTP 往返时间
    $batchSize = 10
    for ($start = 0; $start -lt $toTranslateIdx.Count; $start += $batchSize) {
        $end = [Math]::Min($start + $batchSize - 1, $toTranslateIdx.Count - 1)
        $chunk = @()
        for ($k = $start; $k -le $end; $k++) { $chunk += $toTranslateStr[$k] }
        $joined = $chunk -join "`n@@@`n"
        try {
            $q = [System.Uri]::EscapeDataString($joined)
            $url = "https://translate.googleapis.com/translate_a/single?client=gtx&sl=auto&tl=zh-CN&dt=t&q=$q"
            $resp = Invoke-RestMethod -Uri $url -TimeoutSec 10
            $zhAll = ($resp[0] | ForEach-Object { $_[0] }) -join ""
            $parts = $zhAll -split '\s*@@@\s*'
            if ($parts.Count -eq $chunk.Count) {
                for ($k = 0; $k -lt $chunk.Count; $k++) {
                    $idx = $toTranslateIdx[$start + $k]
                    if (-not [string]::IsNullOrWhiteSpace($parts[$k])) {
                        $results[$idx] = $parts[$k].Trim()
                    }
                }
                continue
            }
        } catch {
            Write-Log "Batch translate fallback: $($_.Exception.Message)"
        }
        # 若批分隔符不匹配则逐条兜底
        for ($k = 0; $k -lt $chunk.Count; $k++) {
            $idx = $toTranslateIdx[$start + $k]
            $results[$idx] = Translate-ToChinese -Text $chunk[$k]
        }
    }
    return $results
}

function Invoke-DiscoverGitHub {
    param([string]$SearchQuery = "", [string]$Mode = "all", [int]$Page = 1)
    $headers = @{ "User-Agent" = "Antigravity-Community-Store/1.0"; "Accept" = "application/vnd.github.v3+json" }
    if ($Page -lt 1) { $Page = 1 }

    $queries = @()
    if (-not [string]::IsNullOrWhiteSpace($SearchQuery)) {
        $queries += @{ q = "$SearchQuery (antigravity OR mcp OR skill)"; cat = "" }
    } elseif ($Mode -eq "mcp") {
        $queries += @{ q = "mcp server stars:>200"; cat = "mcp" }
    } elseif ($Mode -eq "skills") {
        $queries += @{ q = "agent skills SKILL.md stars:>50"; cat = "workflow" }
    } elseif ($Mode -eq "antigravity") {
        $queries += @{ q = "antigravity plugin OR antigravity skills"; cat = "" }
    } else {
        $queries += @{ q = "antigravity plugin OR antigravity skills"; cat = "" }
        $queries += @{ q = "mcp server stars:>500"; cat = "mcp" }
        $queries += @{ q = "agent skills SKILL.md stars:>50"; cat = "workflow" }
    }

    $existing = Read-JsonFile -Path $GitHubCachePath -Default @{ items = @() }
    $byRepo = @{}
    $merged = New-Object System.Collections.ArrayList
    if ($existing.items) {
        foreach ($x in $existing.items) {
            if ($x.repo) {
                $byRepo[$x.repo.ToLower()] = $true
                [void]$merged.Add($x)
            }
        }
    }

    $rawNew = New-Object System.Collections.ArrayList
    foreach ($qObj in $queries) {
        $encoded = [System.Uri]::EscapeDataString($qObj.q)
        $url = "https://api.github.com/search/repositories?q=$encoded&sort=stars&per_page=30&page=$Page"
        try {
            $resp = Invoke-RestMethod -Uri $url -Headers $headers -TimeoutSec 15
            if ($resp.items) {
                foreach ($r in $resp.items) {
                    $rUrl = [string]$r.html_url
                    if ($byRepo.ContainsKey($rUrl.ToLower())) { continue }
                    $byRepo[$rUrl.ToLower()] = $true

                    $desc = if ($r.description) { [string]$r.description } else { "GitHub 社区开源仓库" }
                    $cat = if ($qObj.cat) { $qObj.cat } else { "workflow" }
                    $lower = ($r.name + " " + $desc).ToLower()
                    if (-not $qObj.cat) {
                        if ($lower -match 'chinese|zh-cn|i18n|汉化|localiz') { $cat = "i18n" }
                        elseif ($lower -match 'theme|皮肤|美化|ui') { $cat = "theme" }
                        elseif ($lower -match 'context|token|memory|cache|看板|panel') { $cat = "context" }
                        elseif ($lower -match '\bacp\b|bridge|claude code') { $cat = "acp" }
                        elseif ($lower -match '\bmcp\b') { $cat = "mcp" }
                    }
                    [void]$rawNew.Add(@{
                        id       = "gh:$($r.id)"
                        name     = [string]$r.name
                        author   = [string]$r.owner.login
                        stars    = [int]$r.stargazers_count
                        repo     = $rUrl
                        category = $cat
                        summary  = $desc
                    })
                }
            }
        } catch {
            Write-Log "GitHub search failed ($($qObj.q)): $($_.Exception.Message)"
        }
    }

    if ($rawNew.Count -gt 0) {
        $descs = @($rawNew | ForEach-Object { $_.summary })
        $zhDescs = Translate-BatchToChinese -Texts $descs
        for ($i = 0; $i -lt $rawNew.Count; $i++) {
            $rawNew[$i].summary = $zhDescs[$i]
            [void]$merged.Add($rawNew[$i])
        }
    }

    Write-JsonFile -Path $GitHubCachePath -Object @{
        updatedAt = (Get-Date -Format "yyyy-MM-dd")
        items     = $merged
    }
    return @{
        ok       = $true
        added    = $rawNew.Count
        total    = $merged.Count
        page     = $Page
    }
}

function Invoke-IndexSkillPack {
    param([string]$RepoUrl)
    $parsed = Parse-GitHubRepo -UrlOrSlug $RepoUrl
    if (-not $parsed) { throw "无法识别 GitHub 仓库地址: $RepoUrl" }

    $tmpZip = Join-Path ([System.IO.Path]::GetTempPath()) ("agy_tree_" + [Guid]::NewGuid().ToString("N") + ".zip")
    try {
        $downloaded = Download-GitHubRepoZip -Owner $parsed.owner -Repo $parsed.repo -OutFile $tmpZip
        if (-not $downloaded) { throw "拉取仓库压缩包失败，请检查网络或仓库访问权限。" }

        $existing = Read-JsonFile -Path $SubskillsIndexPath -Default @{ items = @() }
        $kept = New-Object System.Collections.ArrayList
        if ($existing.items) {
            foreach ($x in $existing.items) {
                if ($x.repo -ne $parsed.url) { [void]$kept.Add($x) }
            }
        }

        $foundCount = 0
        $zip = [System.IO.Compression.ZipFile]::OpenRead($tmpZip)
        try {
            foreach ($entry in $zip.Entries) {
                if ($entry.FullName -match '^[^/]+/(.+/)?SKILL\.md$') {
                    # 去掉顶层 repo-branch/ 前缀
                    $relPath = $entry.FullName -replace '^[^/]+/', ''
                    $subDir = ($relPath -replace '/?SKILL\.md$', '')
                    if ([string]::IsNullOrWhiteSpace($subDir)) { $subDir = "." }
                    $skillName = if ($subDir -eq ".") { $parsed.repo } else { ($subDir -split '/')[-1] }
                    $parentGroup = if ($subDir -eq "." -or ($subDir -notmatch '/')) { "" } else { ($subDir -replace '/[^/]+$', '') }
                    [void]$kept.Add(@{
                        id       = "$($parsed.owner)/$($parsed.repo)::$subDir"
                        name     = $skillName
                        group    = $parentGroup
                        subpath  = $subDir
                        repo     = $parsed.url
                        author   = $parsed.owner
                        repoName = $parsed.repo
                    })
                    $foundCount++
                }
            }
        } finally {
            $zip.Dispose()
        }

        Write-JsonFile -Path $SubskillsIndexPath -Object @{
            updatedAt = (Get-Date -Format "yyyy-MM-dd")
            items     = $kept
        }

        return @{
            ok    = $true
            repo  = $parsed.url
            found = $foundCount
            total = $kept.Count
        }
    } finally {
        if (Test-Path -LiteralPath $tmpZip) {
            Remove-Item -LiteralPath $tmpZip -Force -ErrorAction SilentlyContinue
        }
    }
}

function Invoke-InstallSubskill {
    param([string]$RepoUrl, [string]$Subpath, [string]$SkillName)
    $parsed = Parse-GitHubRepo -UrlOrSlug $RepoUrl
    if (-not $parsed) { throw "无法识别 GitHub 仓库地址: $RepoUrl" }
    $cleanName = ($SkillName -replace '[^a-zA-Z0-9._-]', '-')
    if ([string]::IsNullOrWhiteSpace($cleanName)) { throw "技能名称无效" }

    $tmpDir = Join-Path ([System.IO.Path]::GetTempPath()) ("agy_subskill_" + [Guid]::NewGuid().ToString("N"))
    New-Item -ItemType Directory -Path $tmpDir -Force | Out-Null

    try {
        $zipPath = Join-Path $tmpDir "repo.zip"
        $downloaded = Download-GitHubRepoZip -Owner $parsed.owner -Repo $parsed.repo -OutFile $zipPath
        if (-not $downloaded) { throw "下载仓库失败。" }

        $extractDir = Join-Path $tmpDir "unzipped"
        [System.IO.Compression.ZipFile]::ExtractToDirectory($zipPath, $extractDir)
        $rootFolder = Get-ChildItem -LiteralPath $extractDir -Directory | Select-Object -First 1
        if (-not $rootFolder) { throw "解压失败。" }

        $srcDir = if ($Subpath -eq "." -or [string]::IsNullOrWhiteSpace($Subpath)) {
            $rootFolder.FullName
        } else {
            Join-Path $rootFolder.FullName ($Subpath -replace '/', '\')
        }
        if (-not (Test-Path -LiteralPath $srcDir)) {
            throw "未在仓库中找到子技能目录: $Subpath"
        }

        if (-not (Test-Path -LiteralPath $SkillsRoot)) { New-Item -ItemType Directory -Path $SkillsRoot -Force | Out-Null }
        $dest = Join-Path $SkillsRoot $cleanName
        if (Test-Path -LiteralPath $dest) { Remove-Item -LiteralPath $dest -Recurse -Force }
        Copy-Item -LiteralPath $srcDir -Destination $dest -Recurse -Force

        return @{
            ok      = $true
            name    = $cleanName
            path    = $dest
            message = "已单独安装技能「$cleanName」到 $dest（下一轮对话即可触发）"
        }
    } finally {
        if (Test-Path -LiteralPath $tmpDir) {
            Remove-Item -LiteralPath $tmpDir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
}

function Invoke-SyncRemoteCatalog {
    $url = "https://wycocoyu.github.io/antigravity-plugin-market/data/plugins.json"
    $resp = Invoke-RestMethod -Uri $url -TimeoutSec 15 -Headers @{ "User-Agent" = "Antigravity-Community-Store/1.0" }
    Write-JsonFile -Path $RemoteCachePath -Object $resp
    $count = if ($resp.plugins) { $resp.plugins.Count } else { 0 }
    return @{
        ok        = $true
        count     = $count
        updatedAt = [string]$resp.updatedAt
    }
}

function Invoke-InspectRepo {
    param([string]$RepoUrl)
    $parsed = Parse-GitHubRepo -UrlOrSlug $RepoUrl
    if (-not $parsed) {
        throw "无法识别的 GitHub 仓库地址: $RepoUrl"
    }
    $headers = @{ "User-Agent" = "Antigravity-Community-Store/1.0"; "Accept" = "application/vnd.github.v3+json" }
    $apiUrl = "https://api.github.com/repos/$($parsed.owner)/$($parsed.repo)"
    $repoInfo = $null
    try {
        $repoInfo = Invoke-RestMethod -Uri $apiUrl -TimeoutSec 12 -Headers $headers
    } catch {
        Write-Log "GitHub API failed: $($_.Exception.Message)"
    }

    $branch = if ($repoInfo -and $repoInfo.default_branch) { [string]$repoInfo.default_branch } else { "main" }
    $filesFound = New-Object System.Collections.ArrayList
    $previewText = ""
    $mcpWarning = $false

    foreach ($fname in @("plugin.json", "SKILL.md", "mcp_config.json", "README.md")) {
        $rawUrl = "https://raw.githubusercontent.com/$($parsed.owner)/$($parsed.repo)/$branch/$fname"
        try {
            $content = Invoke-RestMethod -Uri $rawUrl -TimeoutSec 8 -Headers @{ "User-Agent" = "Antigravity-Community-Store/1.0" }
            if ($content) {
                [void]$filesFound.Add($fname)
                if ($fname -eq "mcp_config.json") { $mcpWarning = $true }
                if (-not $previewText -and ($fname -eq "SKILL.md" -or $fname -eq "README.md" -or $fname -eq "plugin.json")) {
                    $str = if ($content -is [string]) { $content } else { ($content | ConvertTo-Json -Depth 6) }
                    if ($str.Length -gt 2200) { $str = $str.Substring(0, 2200) + "`n... (已截断)" }
                    $previewText = "[$fname]`n$str"
                }
            }
        } catch {}
    }

    return @{
        ok          = $true
        repo        = $parsed.url
        owner       = $parsed.owner
        name        = if ($repoInfo -and $repoInfo.name) { [string]$repoInfo.name } else { $parsed.repo }
        stars       = if ($repoInfo -and $null -ne $repoInfo.stargazers_count) { [int]$repoInfo.stargazers_count } else { 0 }
        description = if ($repoInfo -and $repoInfo.description) { Translate-ToChinese -Text ([string]$repoInfo.description) } else { "" }
        branch      = $branch
        filesFound  = $filesFound
        mcpWarning  = $mcpWarning
        preview     = $previewText
    }
}

function Invoke-AddCustomRepo {
    param([string]$RepoUrl)
    $info = Invoke-InspectRepo -RepoUrl $RepoUrl
    $custom = Read-JsonFile -Path $CustomReposPath -Default @{ items = @() }
    $list = New-Object System.Collections.ArrayList
    if ($custom.items) {
        foreach ($x in $custom.items) { [void]$list.Add($x) }
    }
    $exists = $false
    foreach ($x in $list) {
        if ($x.repo -eq $info.repo) { $exists = $true; break }
    }
    if (-not $exists) {
        [void]$list.Add(@{
            id       = "custom:$($info.owner)-$($info.name)"
            name     = $info.name
            author   = $info.owner
            stars    = $info.stars
            repo     = $info.repo
            category = "custom"
            summary  = if ($info.description) { $info.description } else { "自定义添加的 GitHub 仓库" }
        })
        Write-JsonFile -Path $CustomReposPath -Object @{ items = $list }
    }
    return $info
}

function Download-GitHubRepoZip {
    param([string]$Owner, [string]$Repo, [string]$OutFile)
    $urls = @(
        "https://github.com/$Owner/$Repo/archive/HEAD.zip",
        "https://github.com/$Owner/$Repo/archive/refs/heads/main.zip",
        "https://github.com/$Owner/$Repo/archive/refs/heads/master.zip"
    )
    foreach ($u in $urls) {
        try {
            $wc = New-Object System.Net.WebClient
            $wc.Headers.Add("User-Agent", "Antigravity-Community-Store/1.0")
            $wc.DownloadFile($u, $OutFile)
            if ((Test-Path -LiteralPath $OutFile) -and ((Get-Item -LiteralPath $OutFile).Length -gt 0)) {
                return $true
            }
        } catch {}
    }
    return $false
}

function Invoke-InstallFromGitHub {
    param([string]$RepoUrl, [string]$ItemName = "")
    $parsed = Parse-GitHubRepo -UrlOrSlug $RepoUrl
    if (-not $parsed) {
        throw "无法识别 GitHub 仓库地址: $RepoUrl"
    }

    $tmpDir = Join-Path ([System.IO.Path]::GetTempPath()) ("agy_install_" + [Guid]::NewGuid().ToString("N"))
    New-Item -ItemType Directory -Path $tmpDir -Force | Out-Null

    try {
        $zipPath = Join-Path $tmpDir "repo.zip"
        $downloaded = Download-GitHubRepoZip -Owner $parsed.owner -Repo $parsed.repo -OutFile $zipPath
        if (-not $downloaded) {
            throw "下载仓库压缩包失败，请检查网络或确认仓库可公开访问。"
        }

        $extractDir = Join-Path $tmpDir "unzipped"
        [System.IO.Compression.ZipFile]::ExtractToDirectory($zipPath, $extractDir)
        $rootFolder = Get-ChildItem -LiteralPath $extractDir -Directory | Select-Object -First 1
        if (-not $rootFolder) {
            throw "解压后未找到仓库目录。"
        }

        $hasPluginJson = Test-Path -LiteralPath (Join-Path $rootFolder.FullName "plugin.json")
        $hasSkillMd = Test-Path -LiteralPath (Join-Path $rootFolder.FullName "SKILL.md")

        # 情况 1：标准 Antigravity Plugin
        if ($hasPluginJson) {
            $pMeta = Read-JsonFile -Path (Join-Path $rootFolder.FullName "plugin.json") -Default $null
            $dirName = if ($pMeta -and $pMeta.name) { ($pMeta.name -replace '[^a-zA-Z0-9._-]', '-') } else { $parsed.repo }
            if (-not (Test-Path -LiteralPath $PluginsRoot)) { New-Item -ItemType Directory -Path $PluginsRoot -Force | Out-Null }
            $dest = Join-Path $PluginsRoot $dirName
            if (Test-Path -LiteralPath $dest) { Remove-Item -LiteralPath $dest -Recurse -Force }
            Copy-Item -LiteralPath $rootFolder.FullName -Destination $dest -Recurse -Force
            return @{
                ok      = $true
                type    = "plugin"
                name    = $dirName
                path    = $dest
                message = "已安装为 Antigravity 插件：$dest（可在 Customizations 页面启用或直接生效）"
            }
        }

        # 情况 2：根目录直接是 Skill (SKILL.md)
        if ($hasSkillMd) {
            $dirName = $parsed.repo -replace '[^a-zA-Z0-9._-]', '-'
            if (-not (Test-Path -LiteralPath $SkillsRoot)) { New-Item -ItemType Directory -Path $SkillsRoot -Force | Out-Null }
            $dest = Join-Path $SkillsRoot $dirName
            if (Test-Path -LiteralPath $dest) { Remove-Item -LiteralPath $dest -Recurse -Force }
            Copy-Item -LiteralPath $rootFolder.FullName -Destination $dest -Recurse -Force
            return @{
                ok      = $true
                type    = "skill"
                name    = $dirName
                path    = $dest
                message = "已安装为全局技能：$dest（下一轮对话即可触发）"
            }
        }

        # 情况 3：技能合集仓库（子目录里包含多个 SKILL.md，例如 skills/<name>/SKILL.md）
        $nestedSkills = Get-ChildItem -LiteralPath $rootFolder.FullName -Filter "SKILL.md" -Recurse -ErrorAction SilentlyContinue | Select-Object -First 30
        if ($nestedSkills -and $nestedSkills.Count -gt 0) {
            if (-not (Test-Path -LiteralPath $SkillsRoot)) { New-Item -ItemType Directory -Path $SkillsRoot -Force | Out-Null }
            $installedNames = New-Object System.Collections.ArrayList
            foreach ($sFile in $nestedSkills) {
                $sDir = $sFile.Directory
                $sName = $sDir.Name -replace '[^a-zA-Z0-9._-]', '-'
                if ([string]::IsNullOrWhiteSpace($sName)) { continue }
                $dest = Join-Path $SkillsRoot $sName
                if (Test-Path -LiteralPath $dest) { Remove-Item -LiteralPath $dest -Recurse -Force }
                Copy-Item -LiteralPath $sDir.FullName -Destination $dest -Recurse -Force
                [void]$installedNames.Add($sName)
            }
            return @{
                ok      = $true
                type    = "skill-pack"
                name    = ($installedNames -join ", ")
                path    = $SkillsRoot
                message = "已从该合集仓库批量安装 $($installedNames.Count) 个技能到 $SkillsRoot"
            }
        }

        # 情况 4：非标准插件/技能格式（例如独立桌面工具、客户端补丁/汉化脚本）
        return @{
            ok          = $false
            unsupported = $true
            repo        = $parsed.url
            message     = "该仓库不包含标准 plugin.json 或 SKILL.md（可能是独立软件、主题补丁或汉化工具），为避免破坏客户端文件，请点击「打开 GitHub」按仓库 README 手动执行。"
        }
    } finally {
        if (Test-Path -LiteralPath $tmpDir) {
            Remove-Item -LiteralPath $tmpDir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
}

function Invoke-StartInstallJob {
    param([string]$RepoUrl, [string]$ItemName = "", [string]$Subpath = "")
    if (-not (Test-Path -LiteralPath $WorkerScriptPath)) {
        throw "未找到后台安装脚本: $WorkerScriptPath"
    }
    $jobId = [Guid]::NewGuid().ToString("N")
    $statusFile = Join-Path $JobsDir "$jobId.json"
    Write-JsonFile -Path $statusFile -Object @{
        percent     = 2
        stage       = "正在启动后台安装任务..."
        done        = $false
        ok          = $false
        unsupported = $false
        message     = ""
        path        = ""
    }

    $argList = @(
        "-NoProfile",
        "-ExecutionPolicy", "Bypass",
        "-File", "`"$WorkerScriptPath`"",
        "-RepoUrl", "`"$RepoUrl`"",
        "-StatusFile", "`"$statusFile`""
    )
    if (-not [string]::IsNullOrWhiteSpace($ItemName)) {
        $argList += @("-ItemName", "`"$($ItemName -replace '"', '')`"")
    }
    if (-not [string]::IsNullOrWhiteSpace($Subpath)) {
        $argList += @("-Subpath", "`"$($Subpath -replace '"', '')`"")
    }

    Start-Process -FilePath "powershell.exe" -ArgumentList $argList -WindowStyle Hidden | Out-Null
    return @{ ok = $true; jobId = $jobId }
}

function Invoke-GetInstallStatus {
    param([string]$JobId)
    if ([string]::IsNullOrWhiteSpace($JobId) -or $JobId -notmatch '^[a-fA-F0-9]{32}$') {
        throw "无效的任务 ID"
    }
    $statusFile = Join-Path $JobsDir "$JobId.json"
    $st = Read-JsonFile -Path $statusFile -Default $null
    if (-not $st) {
        return @{ percent = 0; stage = "等待任务初始化..."; done = $false; ok = $false }
    }
    $res = @{
        percent     = [int]$st.percent
        stage       = [string]$st.stage
        done        = [bool]$st.done
        ok          = [bool]$st.ok
        unsupported = [bool]$st.unsupported
        message     = [string]$st.message
        path        = [string]$st.path
    }
    if ($res.done) {
        $res["installed"] = Get-LocalInstalled
    }
    return $res
}

function Invoke-UninstallItem {
    param([string]$ItemType, [string]$Name)
    if ([string]::IsNullOrWhiteSpace($Name) -or $Name -match '[\\/:\*\?"<>\|]') {
        throw "非法名称: $Name"
    }
    if ($ItemType -eq "plugin") {
        if ($Name -eq "community-plugin-store") {
            throw "不能卸载当前正在运行的社区插件市场自身。"
        }
        $target = Join-Path $PluginsRoot $Name
    } elseif ($ItemType -eq "skill") {
        $target = Join-Path $SkillsRoot $Name
    } else {
        throw "未知类型: $ItemType"
    }

    if (-not (Test-Path -LiteralPath $target)) {
        throw "目标目录不存在: $target"
    }
    Remove-Item -LiteralPath $target -Recurse -Force
    return @{ ok = $true; removed = $target }
}

function Get-StoreStatePayload {
    param([string]$Query = "", [string]$Category = "all")
    $catalog = Get-MergedCatalog
    $installed = Get-LocalInstalled
    $subIdx = Read-JsonFile -Path $SubskillsIndexPath -Default @{ items = @() }
    $subList = New-Object System.Collections.ArrayList
    if ($subIdx.items) {
        foreach ($s in $subIdx.items) { [void]$subList.Add($s) }
    }
    return @{
        updatedAt  = $catalog.updatedAt
        items      = $catalog.items
        installed  = $installed
        subskills  = $subList
        skillsDir  = $SkillsRoot
        pluginsDir = $PluginsRoot
        query      = $Query
        category   = $Category
    }
}

function Send-JsonRpcResponse {
    param($Id, $Result, $ErrorObj = $null)
    $resp = @{
        jsonrpc = "2.0"
        id      = $Id
    }
    if ($null -ne $ErrorObj) {
        $resp["error"] = $ErrorObj
    } else {
        $resp["result"] = $Result
    }
    $json = $resp | ConvertTo-Json -Depth 15 -Compress
    [Console]::Out.WriteLine($json)
    [Console]::Out.Flush()
}

$AppUri = "ui://community-store/app.html"

while ($true) {
    $line = [Console]::In.ReadLine()
    if ($null -eq $line) { break }
    $line = $line.TrimStart([char]0xFEFF)
    if ([string]::IsNullOrWhiteSpace($line)) { continue }

    $req = $null
    try {
        $req = $line | ConvertFrom-Json
    } catch {
        Write-Log "Invalid JSON: $line"
        continue
    }

    $id = $req.id
    $method = [string]$req.method
    $params = $req.params

    # Notification（无 id）无需回复
    if ($null -eq $id -and $method -like "notifications/*") {
        continue
    }

    try {
        switch ($method) {
            "initialize" {
                $result = @{
                    protocolVersion = "2024-11-05"
                    capabilities    = @{
                        tools     = @{ listChanged = $false }
                        resources = @{ subscribe = $false; listChanged = $false }
                    }
                    serverInfo      = @{
                        name    = "community-plugin-store"
                        version = "1.0.0"
                    }
                }
                Send-JsonRpcResponse -Id $id -Result $result
            }
            "ping" {
                Send-JsonRpcResponse -Id $id -Result @{}
            }
            "resources/list" {
                $resources = New-Object System.Collections.ArrayList
                [void]$resources.Add(@{
                    uri         = $AppUri
                    name        = "社区插件市场界面"
                    description = "Antigravity 内置社区插件与技能市场 UI"
                    mimeType    = "text/html;profile=mcp-app"
                    _meta       = @{
                        ui = @{
                            prefersBorder = $false
                        }
                    }
                })
                Send-JsonRpcResponse -Id $id -Result @{ resources = $resources }
            }
            "resources/read" {
                $uri = if ($params -and $params.uri) { [string]$params.uri } else { "" }
                if ($uri -ne $AppUri) {
                    Send-JsonRpcResponse -Id $id -ErrorObj @{ code = -32602; message = "Unknown resource: $uri" }
                    break
                }
                $html = [System.IO.File]::ReadAllText($AppHtmlPath, $utf8NoBom)
                $contents = New-Object System.Collections.ArrayList
                [void]$contents.Add(@{
                    uri      = $AppUri
                    mimeType = "text/html;profile=mcp-app"
                    text     = $html
                    _meta    = @{
                        ui = @{
                            prefersBorder = $false
                        }
                    }
                })
                Send-JsonRpcResponse -Id $id -Result @{ contents = $contents }
            }
            "tools/list" {
                $tools = New-Object System.Collections.ArrayList

                [void]$tools.Add(@{
                    name        = "open_store"
                    title       = "社区插件市场"
                    description = "打开内置在 Antigravity 中的社区插件与技能市场，浏览社区目录、检查本地已安装扩展并一键安装。"
                    inputSchema = @{
                        type       = "object"
                        properties = @{
                            query    = @{ type = "string"; description = "可选：初始搜索关键词" }
                            category = @{ type = "string"; description = "可选：初始分类 (all/context/i18n/theme/acp/workflow/installed)" }
                        }
                    }
                    _meta       = @{
                        ui = @{
                            resourceUri = $AppUri
                        }
                        "com.google.antigravity/ui" = @{
                            entrypoints = @(
                                @{ type = "aux_pane"; title = "社区插件市场" },
                                @{ type = "global"; title = "社区插件市场" }
                            )
                        }
                    }
                })

                [void]$tools.Add(@{
                    name        = "app_get_store_state"
                    description = "获取社区插件市场列表与本地已安装技能/插件状态。"
                    inputSchema = @{ type = "object"; properties = @{} }
                    _meta       = @{ ui = @{ visibility = @("app") } }
                })

                [void]$tools.Add(@{
                    name        = "app_sync_remote_catalog"
                    description = "从 wycocoyu 社区目录同步最新插件清单。"
                    inputSchema = @{ type = "object"; properties = @{} }
                    _meta       = @{ ui = @{ visibility = @("app") } }
                })

                [void]$tools.Add(@{
                    name        = "app_discover_github"
                    description = "实时检索 GitHub 上高 Star 的 Antigravity / MCP / Skills 精选仓库并自动汉化。"
                    inputSchema = @{
                        type       = "object"
                        properties = @{
                            query = @{ type = "string" }
                            mode  = @{ type = "string" }
                            page  = @{ type = "integer" }
                        }
                    }
                    _meta       = @{ ui = @{ visibility = @("app") } }
                })

                [void]$tools.Add(@{
                    name        = "app_index_skill_pack"
                    description = "展开并索引技能合集仓库中的所有子技能 (SKILL.md)。"
                    inputSchema = @{
                        type       = "object"
                        required   = @("repo")
                        properties = @{ repo = @{ type = "string" } }
                    }
                    _meta       = @{ ui = @{ visibility = @("app") } }
                })

                [void]$tools.Add(@{
                    name        = "app_install_subskill"
                    description = "从技能合集仓库中单独安装某一个子技能。"
                    inputSchema = @{
                        type       = "object"
                        required   = @("repo", "subpath", "name")
                        properties = @{
                            repo    = @{ type = "string" }
                            subpath = @{ type = "string" }
                            name    = @{ type = "string" }
                        }
                    }
                    _meta       = @{ ui = @{ visibility = @("app") } }
                })

                [void]$tools.Add(@{
                    name        = "app_inspect_repo"
                    description = "预览 GitHub 仓库的 plugin.json / SKILL.md / README 与安全风险提示。"
                    inputSchema = @{
                        type       = "object"
                        required   = @("repo")
                        properties = @{ repo = @{ type = "string" } }
                    }
                    _meta       = @{ ui = @{ visibility = @("app") } }
                })

                [void]$tools.Add(@{
                    name        = "app_add_custom_repo"
                    description = "添加自定义 GitHub 插件/技能仓库到市场列表。"
                    inputSchema = @{
                        type       = "object"
                        required   = @("repo")
                        properties = @{ repo = @{ type = "string" } }
                    }
                    _meta       = @{ ui = @{ visibility = @("app") } }
                })

                [void]$tools.Add(@{
                    name        = "app_install_item"
                    description = "从 GitHub 仓库下载并安装标准 Antigravity 插件或技能。"
                    inputSchema = @{
                        type       = "object"
                        required   = @("repo")
                        properties = @{
                            repo = @{ type = "string" }
                            name = @{ type = "string" }
                        }
                    }
                    _meta       = @{ ui = @{ visibility = @("app") } }
                })

                [void]$tools.Add(@{
                    name        = "app_start_install"
                    description = "启动后台异步下载并安装 GitHub 插件或技能任务（不超时）。"
                    inputSchema = @{
                        type       = "object"
                        required   = @("repo")
                        properties = @{
                            repo    = @{ type = "string" }
                            name    = @{ type = "string" }
                            subpath = @{ type = "string" }
                        }
                    }
                    _meta       = @{ ui = @{ visibility = @("app") } }
                })

                [void]$tools.Add(@{
                    name        = "app_get_install_status"
                    description = "查询后台安装任务实时进度与结果。"
                    inputSchema = @{
                        type       = "object"
                        required   = @("jobId")
                        properties = @{
                            jobId = @{ type = "string" }
                        }
                    }
                    _meta       = @{ ui = @{ visibility = @("app") } }
                })

                [void]$tools.Add(@{
                    name        = "app_uninstall_item"
                    description = "卸载本地已安装的技能或插件。"
                    inputSchema = @{
                        type       = "object"
                        required   = @("type", "name")
                        properties = @{
                            type = @{ type = "string" }
                            name = @{ type = "string" }
                        }
                    }
                    _meta       = @{ ui = @{ visibility = @("app") } }
                })

                Send-JsonRpcResponse -Id $id -Result @{ tools = $tools }
            }
            "tools/call" {
                $tName = [string]$params.name
                $tArgs = if ($params.arguments) { $params.arguments } else { @{} }

                $payload = $null
                $summaryText = ""

                switch ($tName) {
                    "open_store" {
                        $q = if ($tArgs.query) { [string]$tArgs.query } else { "" }
                        $cat = if ($tArgs.category) { [string]$tArgs.category } else { "all" }
                        # 首次打开时如果还没有远程缓存，尝试静默拉取一次（失败也不阻塞）
                        if (-not (Test-Path -LiteralPath $RemoteCachePath)) {
                            try { Invoke-SyncRemoteCatalog | Out-Null } catch { Write-Log "Initial sync skipped: $($_.Exception.Message)" }
                        }
                        $payload = Get-StoreStatePayload -Query $q -Category $cat
                        $summaryText = "已打开社区插件市场（收录 $($payload.items.Count) 个目录项，本地已安装 $($payload.installed.Count) 个扩展）。"
                    }
                    "app_get_store_state" {
                        $payload = Get-StoreStatePayload
                        $summaryText = "已刷新状态。"
                    }
                    "app_sync_remote_catalog" {
                        $syncRes = Invoke-SyncRemoteCatalog
                        $payload = Get-StoreStatePayload
                        $payload["syncResult"] = $syncRes
                        $summaryText = "已同步 $($syncRes.count) 个社区插件（更新日期：$($syncRes.updatedAt)）。"
                    }
                    "app_discover_github" {
                        $q = if ($tArgs.query) { [string]$tArgs.query } else { "" }
                        $mode = if ($tArgs.mode) { [string]$tArgs.mode } else { "all" }
                        $page = if ($tArgs.page) { [int]$tArgs.page } else { 1 }
                        $ghRes = Invoke-DiscoverGitHub -SearchQuery $q -Mode $mode -Page $page
                        $payload = Get-StoreStatePayload
                        $payload["discoverResult"] = $ghRes
                        $summaryText = "GitHub 检索完成：新增 $($ghRes.added) 个仓库（累计 $($ghRes.total) 个）。"
                    }
                    "app_index_skill_pack" {
                        $idxRes = Invoke-IndexSkillPack -RepoUrl ([string]$tArgs.repo)
                        $payload = Get-StoreStatePayload
                        $payload["indexResult"] = $idxRes
                        $summaryText = "已从该仓库展开 $($idxRes.found) 个子技能。"
                    }
                    "app_install_subskill" {
                        $subRes = Invoke-InstallSubskill -RepoUrl ([string]$tArgs.repo) -Subpath ([string]$tArgs.subpath) -SkillName ([string]$tArgs.name)
                        $payload = Get-StoreStatePayload
                        $payload["installResult"] = $subRes
                        $summaryText = [string]$subRes.message
                    }
                    "app_inspect_repo" {
                        $payload = Invoke-InspectRepo -RepoUrl ([string]$tArgs.repo)
                        $summaryText = "已获取仓库预览。"
                    }
                    "app_add_custom_repo" {
                        $added = Invoke-AddCustomRepo -RepoUrl ([string]$tArgs.repo)
                        $payload = Get-StoreStatePayload
                        $payload["addedRepo"] = $added
                        $summaryText = "已添加自定义仓库 $($added.repo)。"
                    }
                    "app_install_item" {
                        $instRes = Invoke-InstallFromGitHub -RepoUrl ([string]$tArgs.repo) -ItemName ([string]$tArgs.name)
                        $payload = Get-StoreStatePayload
                        $payload["installResult"] = $instRes
                        $summaryText = [string]$instRes.message
                    }
                    "app_start_install" {
                        $subp = if ($tArgs.subpath) { [string]$tArgs.subpath } else { "" }
                        $nm = if ($tArgs.name) { [string]$tArgs.name } else { "" }
                        $payload = Invoke-StartInstallJob -RepoUrl ([string]$tArgs.repo) -ItemName $nm -Subpath $subp
                        $summaryText = "已启动后台安装任务 $($payload.jobId)。"
                    }
                    "app_get_install_status" {
                        $payload = Invoke-GetInstallStatus -JobId ([string]$tArgs.jobId)
                        $summaryText = [string]$payload.stage
                    }
                    "app_uninstall_item" {
                        $rmRes = Invoke-UninstallItem -ItemType ([string]$tArgs.type) -Name ([string]$tArgs.name)
                        $payload = Get-StoreStatePayload
                        $payload["uninstallResult"] = $rmRes
                        $summaryText = "已卸载 $($tArgs.name)。"
                    }
                    default {
                        Send-JsonRpcResponse -Id $id -ErrorObj @{ code = -32601; message = "Unknown tool: $tName" }
                        continue
                    }
                }

                $contentList = New-Object System.Collections.ArrayList
                [void]$contentList.Add(@{ type = "text"; text = $summaryText })
                Send-JsonRpcResponse -Id $id -Result @{
                    content           = $contentList
                    structuredContent = $payload
                    isError           = $false
                }
            }
            default {
                if ($null -ne $id) {
                    Send-JsonRpcResponse -Id $id -ErrorObj @{ code = -32601; message = "Method not found: $method" }
                }
            }
        }
    } catch {
        Write-Log "Error handling ${method}: $($_.Exception.Message)"
        if ($null -ne $id) {
            Send-JsonRpcResponse -Id $id -ErrorObj @{ code = -32000; message = $_.Exception.Message }
        }
    }
}
