$ErrorActionPreference = 'Continue'

$debugEnabled = $env:CLAWD_PRESENCE_DEBUG -eq '1'
$logDir = $null
$logPath = $null

function Initialize-Logging {
    $script:logDir = Join-Path $env:LOCALAPPDATA 'ClawdPresence\logs'
    if (-not (Test-Path $script:logDir)) {
        try {
            New-Item -ItemType Directory -Force -Path $script:logDir | Out-Null
        } catch {
            return
        }
    }
    $script:logPath = Join-Path $script:logDir 'hooks.log'
}

function Write-DebugLog([string]$message) {
    if (-not $debugEnabled) { return }
    if (-not $script:logPath) { return }
    try {
        $timestamp = Get-Date -Format 'yyyy-MM-dd HH:mm:ss'
        Add-Content -Path $script:logPath -Value "$timestamp $message" -ErrorAction SilentlyContinue
    } catch {
    }
}

function Write-ErrorLog([string]$message) {
    if (-not $script:logPath) { return }
    try {
        $timestamp = Get-Date -Format 'yyyy-MM-dd HH:mm:ss'
        Add-Content -Path $script:logPath -Value "$timestamp [ERROR] $message" -ErrorAction SilentlyContinue
    } catch {
    }
}

Initialize-Logging

function Get-DefaultConfig {
    return @{
        discord = @{
            clientId = ''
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
            updateDebounceMs = 100
        }
    }
}

function Merge-Config([hashtable]$base, $override) {
    if (-not $override) { return }
    foreach ($prop in $override.psobject.Properties) {
        $name = $prop.Name
        $value = $prop.Value
        if ($value -is [System.Management.Automation.PSCustomObject]) {
            if (-not $base.ContainsKey($name) -or -not ($base[$name] -is [hashtable])) {
                $base[$name] = @{}
            }
            Merge-Config -base $base[$name] -override $value
        } else {
            $base[$name] = $value
        }
    }
}

function Load-Config([string]$projectRoot) {
    $config = Get-DefaultConfig
    $globalPath = Join-Path $env:APPDATA 'ClawdPresence\config.json'
    if (Test-Path $globalPath) {
        $globalJson = Get-Content -Raw -Path $globalPath | ConvertFrom-Json
        Merge-Config -base $config -override $globalJson
    }
    if ($projectRoot) {
        $projectPath = Join-Path $projectRoot '.claude\presence.json'
        if (Test-Path $projectPath) {
            $projectJson = Get-Content -Raw -Path $projectPath | ConvertFrom-Json
            Merge-Config -base $config -override $projectJson
        }
    }
    return $config
}

function Resolve-HelperPath {
    if ($env:CLAUDE_PLUGIN_ROOT) {
        $candidate = Join-Path $env:CLAUDE_PLUGIN_ROOT 'dist\windows\clawd-presence.exe'
        if (Test-Path $candidate) { return $candidate }
    }
    $fromScript = Join-Path $PSScriptRoot '..\clawd-presence.exe'
    $fromScript = [System.IO.Path]::GetFullPath($fromScript)
    if (Test-Path $fromScript) { return $fromScript }
    return $null
}

function Start-Daemon([string]$helper, [string]$projectRoot) {
    if (-not $helper) {
        Write-ErrorLog "Start-Daemon: helper path is empty"
        return
    }
    $daemonArgs = @('daemon')
    if ($projectRoot) { $daemonArgs += @('--project', $projectRoot) }
    try {
        $proc = Start-Process -FilePath $helper -ArgumentList $daemonArgs -WindowStyle Hidden -PassThru -ErrorAction Stop
        if ($proc) {
            Write-DebugLog "Started daemon with PID $($proc.Id)"
        }
    } catch {
        Write-ErrorLog "Failed to start daemon: $_"
    }
}

function Stop-Daemon([string]$helper) {
    if (-not $helper) {
        Write-ErrorLog "Stop-Daemon: helper path is empty"
        return
    }
    try {
        $output = & $helper 'daemon-stop' 2>&1
        Write-DebugLog "daemon-stop output: $output"
    } catch {
        Write-ErrorLog "Failed to stop daemon: $_"
    }
}

function Get-GitRoot([string]$cwd) {
    if (-not $cwd) { return $null }
    $gitRoot = & git -C $cwd rev-parse --show-toplevel 2>$null
    if ($LASTEXITCODE -ne 0 -or -not $gitRoot) { return $null }
    return $gitRoot.Trim()
}

function Get-GitBranch([string]$projectRoot) {
    if (-not $projectRoot) { return $null }
    $branch = & git -C $projectRoot rev-parse --abbrev-ref HEAD 2>$null
    if ($LASTEXITCODE -ne 0 -or -not $branch) { return $null }
    return $branch.Trim()
}

function Get-HookValue($hook, [string[]]$keys) {
    foreach ($key in $keys) {
        if ($null -ne $hook.$key) { return $hook.$key }
    }
    return $null
}

function Get-ToolName($hook) {
    if ($hook.tool -is [string]) { return $hook.tool }
    if ($hook.tool -and $hook.tool.name) { return $hook.tool.name }
    if ($hook.tool_name) { return $hook.tool_name }
    return $null
}

$raw = [Console]::In.ReadToEnd()
if ([string]::IsNullOrWhiteSpace($raw)) { return }

try {
    $hook = $raw | ConvertFrom-Json
} catch {
    return
}

$event = Get-HookValue $hook @('hook_event_name', 'event', 'hook', 'type', 'name')
if (-not $event) { return }
$event = $event.ToString()
Write-DebugLog \"event=$event\"

$projectRoot = $env:CLAUDE_PROJECT_DIR
$cwd = Get-HookValue $hook @('cwd', 'workingDir', 'workdir')
if (-not $cwd -and $hook.context -and $hook.context.cwd) {
    $cwd = $hook.context.cwd
}
if (-not $projectRoot) {
    $gitRoot = Get-GitRoot $cwd
    if ($gitRoot) {
        $projectRoot = $gitRoot
    } else {
        $projectRoot = $cwd
    }
}

$config = Load-Config $projectRoot
$showRepo = $config.privacy.showRepo
$showBranch = $config.privacy.showBranch
$showToolName = $config.privacy.showToolName
$onSessionEnd = $config.behavior.onSessionEnd

$repoName = $null
$branch = $null
if ($projectRoot) {
    $repoName = Split-Path -Leaf $projectRoot
    $branch = Get-GitBranch $projectRoot
}

$details = 'Claude Code'
if ($showRepo -and $repoName) {
    if ($showBranch -and $branch) {
        $details = "Working on: $repoName ($branch)"
    } else {
        $details = "Working on: $repoName"
    }
}

$state = $null
$toolName = Get-ToolName $hook

switch -Regex ($event) {
    '^SessionStart$' { $state = 'Idle' }
    '^UserPromptSubmit$' { $state = 'Prompting' }
    '^PreToolUse$' {
        if ($toolName -and $showToolName) { $state = "Running tool: $toolName" } else { $state = 'Running tool' }
    }
    '^PostToolUseFailure$' {
        if ($toolName -and $showToolName) { $state = "Tool failed: $toolName" } else { $state = 'Tool failed' }
    }
    '^Stop$' { $state = 'Idle' }
    '^SessionEnd$' { $state = $null }
    default { return }
}

$helper = Resolve-HelperPath
if (-not $helper) { return }
Write-DebugLog \"helper=$helper\"

if ($event -eq 'SessionEnd') {
    if ($onSessionEnd -eq 'idle') {
        $args = @('set', '--details', $details, '--state', 'Idle')
        if ($projectRoot) { $args += @('--project', $projectRoot) }
        & $helper @args | Out-Null
        Write-DebugLog 'sent idle on SessionEnd'
    } else {
        $args = @('clear')
        if ($projectRoot) { $args += @('--project', $projectRoot) }
        & $helper @args | Out-Null
        Write-DebugLog 'sent clear on SessionEnd'
    }
    Stop-Daemon $helper
    Write-DebugLog 'daemon stop requested'
    return
}

Start-Daemon $helper $projectRoot
Write-DebugLog 'daemon start requested'

$cmdArgs = @('set', '--details', $details, '--state', $state)
if ($event -eq 'SessionStart') {
    $startTs = [int64][DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    $cmdArgs += @('--start-ts', $startTs)
}
if ($projectRoot) { $cmdArgs += @('--project', $projectRoot) }

& $helper @cmdArgs | Out-Null
Write-DebugLog \"sent set state=$state\"
