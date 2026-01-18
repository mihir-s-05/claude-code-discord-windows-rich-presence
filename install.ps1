param(
    [string]$ClientId,
    [string]$PluginDir,
    [ValidateSet('Junction','Copy')] [string]$Mode = 'Junction',
    [switch]$SkipBuild,
    [switch]$Force
)

$ErrorActionPreference = 'Stop'

function Invoke-Claude([string[]]$args) {
    & claude @args
    return ($LASTEXITCODE -eq 0)
}

$repoRoot = Split-Path -Parent $MyInvocation.MyCommand.Path
$pluginManifest = Join-Path $repoRoot '.claude-plugin\plugin.json'
$marketplaceManifest = Join-Path $repoRoot '.claude-plugin\marketplace.json'
if (-not (Test-Path $pluginManifest)) {
    Write-Error "Missing plugin manifest: $pluginManifest"
    exit 1
}
if (-not (Test-Path $marketplaceManifest)) {
    Write-Error "Missing marketplace manifest: $marketplaceManifest"
    exit 1
}

if (-not $SkipBuild) {
    if (Get-Command go -ErrorAction SilentlyContinue) {
        Write-Host 'Building helper...'
        & go build -o (Join-Path $repoRoot 'dist\windows\clawd-presence.exe') (Join-Path $repoRoot 'cmd\clawd-presence')
    } else {
        Write-Warning 'Go not found; skipping build. Ensure dist/windows/clawd-presence.exe exists.'
    }
}

if (-not $ClientId) {
    $ClientId = Read-Host 'Discord Client ID (leave blank to skip config)'
}

if ($ClientId) {
    $configDir = Join-Path $env:APPDATA 'ClawdPresence'
    $configPath = Join-Path $configDir 'config.json'
    if (-not (Test-Path $configDir)) {
        New-Item -ItemType Directory -Force -Path $configDir | Out-Null
    }
    $config = @{
        discord = @{
            clientId = $ClientId
            largeImageKey = 'clawd'
            largeImageText = 'Claude Code'
            smallImageKey = 'terminal'
            smallImageText = 'Windows'
        }
        privacy = @{
            showRepo = $true
            showBranch = $true
            showToolName = $true
        }
        behavior = @{
            onSessionEnd = 'clear'
            updateDebounceMs = 500
        }
    }
    $config | ConvertTo-Json -Depth 4 | Set-Content -Path $configPath
    Write-Host "Wrote config: $configPath"
}

if (Get-Command claude -ErrorAction SilentlyContinue) {
    $marketplace = Get-Content -Raw -Path $marketplaceManifest | ConvertFrom-Json
    $plugin = Get-Content -Raw -Path $pluginManifest | ConvertFrom-Json
    $marketplaceName = $marketplace.name
    $pluginName = $plugin.name

    Write-Host "Installing via Claude Code marketplace: $marketplaceName"
    Push-Location $repoRoot
    $marketplaceAdded = Invoke-Claude @('plugin','marketplace','add','./.claude-plugin/marketplace.json')
    if (-not $marketplaceAdded) {
        Write-Warning 'Marketplace add failed (may already exist).'
    }
    if (-not (Invoke-Claude @('plugin','marketplace','update',$marketplaceName))) {
        Write-Warning 'Marketplace update failed.'
    }
    Invoke-Claude @('plugin','uninstall',"$pluginName@$marketplaceName") | Out-Null

    if (Invoke-Claude @('plugin','install',"$pluginName@$marketplaceName")) {
        Write-Host "Installed plugin: $pluginName@$marketplaceName"
        Write-Host 'Done. Restart Claude Code to load the plugin.'
        Pop-Location
        exit 0
    }

    Write-Warning 'Plugin install via marketplace failed.'
    Write-Warning 'Attempting to clear cached plugin and retry...'
    $cachePath = Join-Path $env:USERPROFILE ".claude\\plugins\\cache\\$marketplaceName"
    $cleared = $false
    for ($i = 0; $i -lt 3; $i++) {
        try {
            if (Test-Path $cachePath) {
                Remove-Item -Recurse -Force -Path $cachePath
            }
            $cleared = $true
            break
        } catch {
            Start-Sleep -Seconds 1
        }
    }
    if (-not $cleared) {
        Write-Warning "Could not remove cache at $cachePath. Close Claude Code and retry."
    } else {
        if (Invoke-Claude @('plugin','install',"$pluginName@$marketplaceName")) {
            Write-Host "Installed plugin: $pluginName@$marketplaceName"
            Write-Host 'Done. Restart Claude Code to load the plugin.'
            Pop-Location
            exit 0
        }
        Write-Warning 'Retry install failed.'
        Write-Warning 'Falling back to manual install...'
    }
    Pop-Location
}

if (-not $PluginDir) {
    $PluginDir = Read-Host 'Claude Code plugins directory (folder that contains plugin folders)'
}
if (-not $PluginDir) {
    Write-Error 'Plugin directory required.'
    exit 1
}
if (-not (Test-Path $PluginDir)) {
    New-Item -ItemType Directory -Force -Path $PluginDir | Out-Null
}

$target = Join-Path $PluginDir 'clawd-presence'
if (Test-Path $target) {
    Write-Host "Removing existing plugin at $target"
    Remove-Item -Recurse -Force $target
}

if ($Mode -eq 'Copy') {
    Copy-Item -Recurse -Force -Path $repoRoot -Destination $target
    Write-Host "Installed plugin by copy: $target"
} else {
    $cmd = "mklink /J `"$target`" `"$repoRoot`""
    cmd /c $cmd | Out-Null
    Write-Host "Installed plugin as junction: $target"
}

Write-Host 'Done. Restart Claude Code to load the plugin.'
