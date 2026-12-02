<#
.SYNOPSIS
    Zero-dependency localhost HTTP server for the Antigravity Win Tools visual settings UI.
.DESCRIPTION
    Binds strictly to 127.0.0.1 on an ephemeral port with a per-session random CSRF token.
    Serves ui\index.html and exposes local-only JSON APIs for reading/writing config,
    auto-detecting Antigravity apps & proxy launchers, invoking native Windows file/folder
    pickers, managing PE region unlock, creating Desktop shortcuts, and launching instances.

    Pure ASCII source for 100% compatibility with Windows PowerShell 5.1 and PowerShell 7+.
#>

[CmdletBinding()]
param(
    [int]$Port = 0,
    [switch]$NoBrowser,
    [int]$IdleTimeoutMinutes = 30
)

$ErrorActionPreference = "Stop"

$script:ServerScriptDir = if (-not [string]::IsNullOrWhiteSpace($PSScriptRoot)) {
    $PSScriptRoot
} elseif (-not [string]::IsNullOrWhiteSpace($PSCommandPath)) {
    Split-Path -Parent $PSCommandPath
} else {
    (Get-Location).Path
}

$script:ServerRepoRoot = if ((Split-Path -Leaf $script:ServerScriptDir) -ieq "scripts") {
    Split-Path -Parent $script:ServerScriptDir
} else {
    $script:ServerScriptDir
}

# Dot-source shared launcher & region-unlock modules (Single Source of Truth)
$LauncherModule = Join-Path $script:ServerScriptDir "Launch-Antigravity-Multi.ps1"
$RegionModule = Join-Path $script:ServerScriptDir "RegionUnlock.ps1"
if (-not (Test-Path -LiteralPath $LauncherModule -PathType Leaf)) {
    throw "Missing required module: $LauncherModule"
}
. $LauncherModule
if (Test-Path -LiteralPath $RegionModule -PathType Leaf) {
    . $RegionModule
}

$script:UiHtmlPath = Join-Path $script:ServerRepoRoot "ui\index.html"
if (-not (Test-Path -LiteralPath $script:UiHtmlPath -PathType Leaf)) {
    throw "Missing UI file: $($script:UiHtmlPath)"
}

function New-RandomHexToken {
    param([int]$ByteLength = 24)
    $Bytes = New-Object byte[] $ByteLength
    $Rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
    try {
        $Rng.GetBytes($Bytes)
    } finally {
        $Rng.Dispose()
    }
    return ([System.BitConverter]::ToString($Bytes) -replace "-", "").ToLowerInvariant()
}

function Get-FreeTcpPort {
    $Tcp = New-Object System.Net.Sockets.TcpListener([System.Net.IPAddress]::Loopback, 0)
    try {
        $Tcp.Start()
        return ([System.Net.IPEndPoint]$Tcp.LocalEndpoint).Port
    } finally {
        $Tcp.Stop()
    }
}

function Send-HttpResponse {
    param(
        [System.Net.HttpListenerResponse]$Response,
        [int]$StatusCode = 200,
        [string]$ContentType = "application/json; charset=utf-8",
        [string]$Body = ""
    )
    $Response.StatusCode = $StatusCode
    $Response.ContentType = $ContentType
    $Response.Headers["Cache-Control"] = "no-store, no-cache, must-revalidate"
    $Response.Headers["X-Content-Type-Options"] = "nosniff"
    $Response.Headers["Referrer-Policy"] = "no-referrer"

    $Buffer = [System.Text.Encoding]::UTF8.GetBytes($Body)
    $Response.ContentLength64 = $Buffer.Length
    $Response.OutputStream.Write($Buffer, 0, $Buffer.Length)
    $Response.OutputStream.Close()
}

function Send-JsonResponse {
    param(
        [System.Net.HttpListenerResponse]$Response,
        [object]$Data,
        [int]$StatusCode = 200
    )
    $Json = $Data | ConvertTo-Json -Depth 8 -Compress
    Send-HttpResponse -Response $Response -StatusCode $StatusCode -ContentType "application/json; charset=utf-8" -Body $Json
}

function Read-JsonBody {
    param([System.Net.HttpListenerRequest]$Request)
    $Reader = New-Object System.IO.StreamReader($Request.InputStream, [System.Text.Encoding]::UTF8)
    try {
        $Raw = $Reader.ReadToEnd()
    } finally {
        $Reader.Dispose()
    }
    if ([string]::IsNullOrWhiteSpace($Raw)) { return $null }
    return ($Raw | ConvertFrom-Json)
}

function Show-NativePathPicker {
    param(
        [ValidateSet("launcher", "exe", "folder")]
        [string]$Kind,
        [string]$InitialPath = ""
    )
    Add-Type -AssemblyName System.Windows.Forms
    Add-Type -AssemblyName System.Drawing
    try { [System.Windows.Forms.Application]::EnableVisualStyles() } catch {}

    $Owner = New-Object System.Windows.Forms.Form
    $Owner.TopMost = $true
    $Owner.StartPosition = [System.Windows.Forms.FormStartPosition]::CenterScreen
    $Owner.ShowInTaskbar = $false
    $Owner.FormBorderStyle = [System.Windows.Forms.FormBorderStyle]::FixedToolWindow
    $Owner.Opacity = 0
    $Owner.Size = New-Object System.Drawing.Size(1, 1)
    $Owner.Show()
    $Owner.Activate()

    try {
        if ($Kind -eq "folder") {
            $Dlg = New-Object System.Windows.Forms.FolderBrowserDialog
            $Dlg.Description = "Select Isolated Profiles Root Folder"
            $Dlg.ShowNewFolderButton = $true
            if (-not [string]::IsNullOrWhiteSpace($InitialPath) -and (Test-Path -LiteralPath $InitialPath -PathType Container)) {
                $Dlg.SelectedPath = $InitialPath
            }
            $Res = $Dlg.ShowDialog($Owner)
            if ($Res -eq [System.Windows.Forms.DialogResult]::OK) {
                return [PSCustomObject]@{ cancelled = $false; path = $Dlg.SelectedPath }
            }
            return [PSCustomObject]@{ cancelled = $true; path = "" }
        } else {
            $Dlg = New-Object System.Windows.Forms.OpenFileDialog
            $Dlg.CheckFileExists = $true
            $Dlg.Multiselect = $false
            if ($Kind -eq "launcher") {
                $Dlg.Title = "Select Proxy Launcher or Custom Proxied App (.lnk / .exe / .bat)"
                $Dlg.Filter = "Launchers & Shortcuts (*.lnk;*.exe;*.bat;*.cmd)|*.lnk;*.exe;*.bat;*.cmd|Shortcuts (*.lnk)|*.lnk|Executables (*.exe)|*.exe|All Files (*.*)|*.*"
                # Keep .lnk path itself instead of dereferencing to target
                $Dlg.DereferenceLinks = $false
            } else {
                $Dlg.Title = "Select Antigravity Executable (.exe)"
                $Dlg.Filter = "Executables (*.exe)|*.exe|All Files (*.*)|*.*"
                $Dlg.DereferenceLinks = $true
            }
            if (-not [string]::IsNullOrWhiteSpace($InitialPath)) {
                $InitDir = if (Test-Path -LiteralPath $InitialPath -PathType Container) {
                    $InitialPath
                } elseif (Test-Path -LiteralPath $InitialPath -PathType Leaf) {
                    Split-Path -Parent $InitialPath
                } else {
                    ""
                }
                if (-not [string]::IsNullOrWhiteSpace($InitDir) -and (Test-Path -LiteralPath $InitDir -PathType Container)) {
                    $Dlg.InitialDirectory = $InitDir
                }
            }
            $Res = $Dlg.ShowDialog($Owner)
            if ($Res -eq [System.Windows.Forms.DialogResult]::OK) {
                return [PSCustomObject]@{ cancelled = $false; path = $Dlg.FileName }
            }
            return [PSCustomObject]@{ cancelled = $true; path = "" }
        }
    } finally {
        $Owner.Close()
        $Owner.Dispose()
    }
}

function Get-FullStateSnapshot {
    $Config = Load-LauncherConfig -OverrideConfigPath "" -BaseDir $script:ServerRepoRoot
    $EffectiveProfilesRoot = if (-not [string]::IsNullOrWhiteSpace($Config.ProfilesRoot)) {
        $Config.ProfilesRoot
    } else {
        $script:DefaultProfilesRoot
    }

    $AllLaunchers = @(Find-AllProxyLaunchers)
    $ProxyLauncher = if ($Config.LaunchMode -ne "standard") {
        Find-ProxyLauncher -OverridePath $Config.CustomProxyLauncherPath
    } else {
        $null
    }
    $LauncherSpec = Resolve-LauncherSpec -LauncherPath $ProxyLauncher
    $AllExes = @(Find-AllAntigravityExes -LauncherSpec $LauncherSpec)
    $ResolvedExe = Find-AntigravityExe -OverridePath $Config.CustomExePath -LauncherSpec $LauncherSpec
    if ([string]::IsNullOrWhiteSpace($ResolvedExe) -and $null -ne $LauncherSpec -and $LauncherSpec.IsValidTarget -and $LauncherSpec.TargetPath -match "(?i)\.exe$") {
        $ResolvedExe = $LauncherSpec.TargetPath
    }

    $ExeDir = if (-not [string]::IsNullOrWhiteSpace($ResolvedExe)) { Split-Path -Parent $ResolvedExe } else { "" }
    $ExeLeaf = if (-not [string]::IsNullOrWhiteSpace($ResolvedExe)) { Split-Path -Leaf $ResolvedExe } else { "" }
    $ProxyDll = if (-not [string]::IsNullOrWhiteSpace($ExeDir)) { Find-ProxyDllInDir -ExeDir $ExeDir } else { $null }

    $ProxyInfo = $null
    $ProxyCfg = Get-ProxyConfigInfo -ExeDir $ExeDir -LauncherSpec $LauncherSpec -OverridePort $Config.ExpectedProxyPort
    if ($null -ne $ProxyCfg -and $ProxyCfg.Port -gt 0) {
        $Reachable = Test-LocalTcpPort -TargetHost $ProxyCfg.Host -Port $ProxyCfg.Port -TimeoutMs 400
        $ProxyInfo = [PSCustomObject]@{
            host      = $ProxyCfg.Host
            port      = $ProxyCfg.Port
            type      = $ProxyCfg.Type
            source    = $ProxyCfg.Source
            reachable = $Reachable
        }
    }

    $LangServerPath = ""
    if (Get-Command Resolve-LanguageServerExePath -ErrorAction SilentlyContinue) {
        if (-not [string]::IsNullOrWhiteSpace($ExeDir)) {
            $LangServerPath = Resolve-LanguageServerExePath -HintPath $ExeDir
        }
    }

    $TargetProfiles = @(Resolve-TargetProfiles `
        -BaseProfiles $Config.SecondaryProfiles `
        -DesiredCount $Config.SecondaryCount `
        -Prefix $Config.ProfilePrefix `
        -StartIndex $Config.ProfileStartIndex)

    $PrimaryRunning = Test-PrimaryInstanceRunning -ExtraExeName $ExeLeaf
    $RunningProfiles = New-Object System.Collections.Generic.List[object]
    foreach ($Prof in $TargetProfiles) {
        $SafeName = $Prof -replace '[\\/:*?"<>|]', '_'
        $UserDataDir = (Join-Path (Join-Path $EffectiveProfilesRoot $SafeName) "UserData").TrimEnd('\')
        $MainP = Get-ProfileMainProcess -UserDataDir $UserDataDir -ExtraExeName $ExeLeaf
        $RunningProfiles.Add([PSCustomObject]@{
            name    = $Prof
            running = ($null -ne $MainP)
            pid     = if ($null -ne $MainP) { $MainP.ProcessId } else { $null }
        })
    }

    return [PSCustomObject]@{
        ok                  = $true
        configPath          = $Config.ConfigFilePath
        defaultProfilesRoot = $script:DefaultProfilesRoot
        effectiveProfilesRoot = $EffectiveProfilesRoot
        config              = [PSCustomObject]@{
            uiLanguage              = $Config.UiLanguage
            launchMode              = $Config.LaunchMode
            launchPrimary           = $Config.LaunchPrimary
            secondaryCount          = $Config.SecondaryCount
            profilePrefix           = $Config.ProfilePrefix
            profileStartIndex       = $Config.ProfileStartIndex
            secondaryProfiles       = @($Config.SecondaryProfiles)
            profilesRoot            = $Config.ProfilesRoot
            customProxyLauncherPath = $Config.CustomProxyLauncherPath
            customExePath           = $Config.CustomExePath
            expectedProxyPort       = $Config.ExpectedProxyPort
            noCredentialBypass      = $Config.NoCredentialBypass
            skipProxyPortCheck      = $Config.SkipProxyPortCheck
            autoRegionUnlock        = $Config.AutoRegionUnlock
        }
        detected            = [PSCustomObject]@{
            proxyLaunchers     = @($AllLaunchers | ForEach-Object {
                [PSCustomObject]@{
                    name   = $_.Name
                    path   = $_.Path
                    target = $_.Target
                    source = $_.Source
                }
            })
            executables        = @($AllExes)
            resolvedLauncher   = if ($null -ne $LauncherSpec) {
                [PSCustomObject]@{
                    entryPath             = $LauncherSpec.EntryPath
                    targetPath            = $LauncherSpec.TargetPath
                    isValidTarget         = $LauncherSpec.IsValidTarget
                    isAntigravityLauncher = $LauncherSpec.IsAntigravityLauncher
                }
            } else { $null }
            resolvedExe        = if ($ResolvedExe) { $ResolvedExe } else { "" }
            proxyDll           = if ($ProxyDll) { $ProxyDll } else { "" }
            proxyEndpoint      = $ProxyInfo
            languageServerPath = $LangServerPath
        }
        runtime             = [PSCustomObject]@{
            primaryRunning  = $PrimaryRunning
            targetProfiles  = @($TargetProfiles)
            runningProfiles = @($RunningProfiles.ToArray())
        }
    }
}

function Save-ConfigFromPayload {
    param([object]$Payload)
    if ($null -eq $Payload) {
        throw "Empty request payload."
    }

    $Lang = if ($Payload.uiLanguage -in @("zh", "ru", "en")) { [string]$Payload.uiLanguage } else { "zh" }
    $Mode = if ($Payload.launchMode -in @("auto", "proxy", "standard")) { [string]$Payload.launchMode } else { "auto" }
    $LaunchPrimary = if ($null -ne $Payload.launchPrimary) { [bool]$Payload.launchPrimary } else { $true }

    $SecCount = $null
    if ($null -ne $Payload.secondaryCount -and ([string]$Payload.secondaryCount) -ne "") {
        $ParsedCount = 0
        if (-not [int]::TryParse([string]$Payload.secondaryCount, [ref]$ParsedCount) -or $ParsedCount -lt 0 -or $ParsedCount -gt 50) {
            throw "secondaryCount must be an integer between 0 and 50 (or null)."
        }
        $SecCount = $ParsedCount
    }

    $Prefix = if (-not [string]::IsNullOrWhiteSpace([string]$Payload.profilePrefix)) {
        ([string]$Payload.profilePrefix).Trim() -replace '[\\/:*?"<>|]', '_'
    } else {
        "Account"
    }

    $StartIdx = 2
    if ($null -ne $Payload.profileStartIndex) {
        $ParsedIdx = 2
        if (-not [int]::TryParse([string]$Payload.profileStartIndex, [ref]$ParsedIdx) -or $ParsedIdx -lt 1 -or $ParsedIdx -gt 999) {
            throw "profileStartIndex must be an integer between 1 and 999."
        }
        $StartIdx = $ParsedIdx
    }

    $SecProfiles = @()
    if ($null -ne $Payload.secondaryProfiles) {
        $RawArr = @($Payload.secondaryProfiles | ForEach-Object { [string]$_ })
        $SecProfiles = @(Normalize-ProfileNames -RawNames $RawArr)
    }

    $ProfRoot = if ($null -ne $Payload.profilesRoot) { ([string]$Payload.profilesRoot).Trim() } else { "" }
    $CustomLauncher = if ($null -ne $Payload.customProxyLauncherPath) { ([string]$Payload.customProxyLauncherPath).Trim() } else { "" }
    $CustomExe = if ($null -ne $Payload.customExePath) { ([string]$Payload.customExePath).Trim() } else { "" }

    $PortNum = 0
    if ($null -ne $Payload.expectedProxyPort -and ([string]$Payload.expectedProxyPort) -ne "") {
        $ParsedPort = 0
        if (-not [int]::TryParse([string]$Payload.expectedProxyPort, [ref]$ParsedPort) -or $ParsedPort -lt 0 -or $ParsedPort -gt 65535) {
            throw "expectedProxyPort must be between 0 and 65535."
        }
        $PortNum = $ParsedPort
    }

    $NoCred = if ($null -ne $Payload.noCredentialBypass) { [bool]$Payload.noCredentialBypass } else { $false }
    $SkipPort = if ($null -ne $Payload.skipProxyPortCheck) { [bool]$Payload.skipProxyPortCheck } else { $false }
    $AutoUnlock = if ($null -ne $Payload.autoRegionUnlock) { [bool]$Payload.autoRegionUnlock } else { $true }

    $CfgObj = [ordered]@{
        _guide                  = "Edit via Open-Settings.bat (visual UI) or directly in this file. Total windows = (launchPrimary ? 1 : 0) + secondaryCount."
        uiLanguage              = $Lang
        launchMode              = $Mode
        launchPrimary           = $LaunchPrimary
        secondaryCount          = $SecCount
        profilePrefix           = $Prefix
        profileStartIndex       = $StartIdx
        secondaryProfiles       = $SecProfiles
        profilesRoot            = $ProfRoot
        customProxyLauncherPath = $CustomLauncher
        customExePath           = $CustomExe
        expectedProxyPort       = $PortNum
        noCredentialBypass      = $NoCred
        skipProxyPortCheck      = $SkipPort
        autoRegionUnlock        = $AutoUnlock
    }

    $CfgPath = Resolve-ConfigFilePath -OverrideConfigPath "" -BaseDir $script:ServerRepoRoot
    Save-LauncherConfigFile -FilePath $CfgPath -ConfigObject $CfgObj
}

# Start localhost-only HTTP listener
$ListenPort = if ($Port -gt 0) { $Port } else { Get-FreeTcpPort }
$SessionToken = New-RandomHexToken -ByteLength 24
$PrefixUrl = "http://127.0.0.1:$ListenPort/"

$Listener = New-Object System.Net.HttpListener
$Listener.Prefixes.Add($PrefixUrl)
$Listener.Start()

$AllowedHosts = @("127.0.0.1:$ListenPort", "localhost:$ListenPort")
$LastActivity = Get-Date
$ShouldStop = $false

Write-Output "READY $PrefixUrl"

if (-not $NoBrowser) {
    Start-Process $PrefixUrl
}

try {
    while ($Listener.IsListening -and (-not $ShouldStop)) {
        $AsyncCtx = $Listener.BeginGetContext($null, $null)
        while (-not $AsyncCtx.AsyncWaitHandle.WaitOne(1000)) {
            if (((Get-Date) - $LastActivity).TotalMinutes -ge $IdleTimeoutMinutes) {
                $ShouldStop = $true
                break
            }
        }
        if ($ShouldStop) { break }

        $Context = $null
        try {
            $Context = $Listener.EndGetContext($AsyncCtx)
        } catch {
            break
        }

        $LastActivity = Get-Date
        $Req = $Context.Request
        $Res = $Context.Response

        try {
            # Strict Host header check (prevents DNS rebinding)
            $ReqHost = $Req.Headers["Host"]
            if ($AllowedHosts -notcontains $ReqHost) {
                Send-JsonResponse -Response $Res -StatusCode 403 -Data @{ ok = $false; error = "Forbidden host." }
                continue
            }

            $Path = $Req.Url.AbsolutePath
            $Method = $Req.HttpMethod.ToUpperInvariant()

            # Serve single-file HTML UI
            if ($Method -eq "GET" -and ($Path -eq "/" -or $Path -eq "/index.html")) {
                $Html = [System.IO.File]::ReadAllText($script:UiHtmlPath, [System.Text.Encoding]::UTF8)
                $Html = $Html.Replace("__AGY_SESSION_TOKEN__", $SessionToken)
                Send-HttpResponse -Response $Res -StatusCode 200 -ContentType "text/html; charset=utf-8" -Body $Html
                continue
            }

            if ($Method -eq "GET" -and $Path -eq "/favicon.ico") {
                $Res.StatusCode = 204
                $Res.OutputStream.Close()
                continue
            }

            # All /api/* endpoints require valid session token
            if ($Path.StartsWith("/api/")) {
                $ProvidedToken = $Req.Headers["X-Agy-Token"]
                if ([string]::IsNullOrEmpty($ProvidedToken) -or ($ProvidedToken -cne $SessionToken)) {
                    Send-JsonResponse -Response $Res -StatusCode 403 -Data @{ ok = $false; error = "Invalid or missing session token." }
                    continue
                }
            }

            switch ("$Method $Path") {
                "GET /api/config" {
                    $Cfg = Load-LauncherConfig -OverrideConfigPath "" -BaseDir $script:ServerRepoRoot
                    Send-JsonResponse -Response $Res -StatusCode 200 -Data @{
                        ok                  = $true
                        defaultProfilesRoot = $script:DefaultProfilesRoot
                        config              = [PSCustomObject]@{
                            uiLanguage              = $Cfg.UiLanguage
                            launchMode              = $Cfg.LaunchMode
                            launchPrimary           = $Cfg.LaunchPrimary
                            secondaryCount          = $Cfg.SecondaryCount
                            profilePrefix           = $Cfg.ProfilePrefix
                            profileStartIndex       = $Cfg.ProfileStartIndex
                            secondaryProfiles       = @($Cfg.SecondaryProfiles)
                            profilesRoot            = $Cfg.ProfilesRoot
                            customProxyLauncherPath = $Cfg.CustomProxyLauncherPath
                            customExePath           = $Cfg.CustomExePath
                            expectedProxyPort       = $Cfg.ExpectedProxyPort
                            noCredentialBypass      = $Cfg.NoCredentialBypass
                            skipProxyPortCheck      = $Cfg.SkipProxyPortCheck
                            autoRegionUnlock        = $Cfg.AutoRegionUnlock
                        }
                    }
                }
                "GET /api/state" {
                    $State = Get-FullStateSnapshot
                    Send-JsonResponse -Response $Res -StatusCode 200 -Data $State
                }
                "POST /api/config" {
                    $Body = Read-JsonBody -Request $Req
                    Save-ConfigFromPayload -Payload $Body
                    $State = Get-FullStateSnapshot
                    Send-JsonResponse -Response $Res -StatusCode 200 -Data $State
                }
                "POST /api/browse" {
                    $Body = Read-JsonBody -Request $Req
                    $Kind = if ($Body -and $Body.kind -in @("launcher", "exe", "folder")) { [string]$Body.kind } else { "exe" }
                    $InitPath = if ($Body -and $Body.initialPath) { [string]$Body.initialPath } else { "" }
                    $Picked = Show-NativePathPicker -Kind $Kind -InitialPath $InitPath
                    Send-JsonResponse -Response $Res -StatusCode 200 -Data @{
                        ok        = $true
                        cancelled = $Picked.cancelled
                        path      = $Picked.path
                    }
                }
                "POST /api/region-unlock" {
                    $Body = Read-JsonBody -Request $Req
                    $Action = if ($Body -and $Body.action -in @("status", "patch", "restore")) { [string]$Body.action } else { "status" }
                    $TargetHint = if ($Body -and (-not [string]::IsNullOrWhiteSpace([string]$Body.targetPath))) { [string]$Body.targetPath } else { "" }

                    $ResolvedLs = ""
                    if (-not [string]::IsNullOrWhiteSpace($TargetHint)) {
                        $ResolvedLs = Resolve-LanguageServerExePath -HintPath $TargetHint
                    }
                    if ([string]::IsNullOrWhiteSpace($ResolvedLs)) {
                        # Fast-check standard Antigravity install directories first
                        $QuickDirs = @(
                            (Join-Path $env:LOCALAPPDATA "Programs\Antigravity"),
                            (Join-Path $env:LOCALAPPDATA "Programs\Antigravity IDE"),
                            (Join-Path $env:ProgramFiles "Antigravity"),
                            (Join-Path $env:ProgramFiles "Antigravity IDE")
                        )
                        foreach ($Dir in $QuickDirs) {
                            $Cand = Resolve-LanguageServerExePath -HintPath $Dir
                            if (-not [string]::IsNullOrWhiteSpace($Cand)) {
                                $ResolvedLs = $Cand
                                break
                            }
                        }
                    }
                    if ([string]::IsNullOrWhiteSpace($ResolvedLs)) {
                        foreach ($Exe in @(Find-AllAntigravityExes)) {
                            $Cand = Resolve-LanguageServerExePath -HintPath $Exe
                            if (-not [string]::IsNullOrWhiteSpace($Cand)) {
                                $ResolvedLs = $Cand
                                break
                            }
                        }
                    }

                    if ([string]::IsNullOrWhiteSpace($ResolvedLs)) {
                        Send-JsonResponse -Response $Res -StatusCode 200 -Data @{
                            ok      = $true
                            status  = "NotFound"
                            path    = $TargetHint
                            message = "language_server.exe not found. Please select Antigravity.exe in Custom application paths."
                        }
                        break
                    }
                    $UnlockResult = Invoke-AntigravityRegionUnlock `
                        -TargetPath $ResolvedLs `
                        -DryRunMode:($Action -eq "status") `
                        -RestoreMode:($Action -eq "restore")
                    Send-JsonResponse -Response $Res -StatusCode 200 -Data @{
                        ok        = $true
                        status    = $UnlockResult.Status
                        path      = $UnlockResult.Path
                        hasBackup = [bool]$UnlockResult.HasBackup
                        message   = $UnlockResult.Message
                    }
                }
                "POST /api/launch" {
                    $PsExe = Join-Path $env:SystemRoot "System32\WindowsPowerShell\v1.0\powershell.exe"
                    $LaunchArgs = "-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$LauncherModule`""
                    Start-Process -FilePath $PsExe -ArgumentList $LaunchArgs -WorkingDirectory $script:ServerRepoRoot
                    Send-JsonResponse -Response $Res -StatusCode 200 -Data @{ ok = $true }
                }
                "POST /api/shortcut" {
                    $Body = Read-JsonBody -Request $Req
                    $Target = if ($Body -and $Body.target -eq "settings") { "settings" } else { "launcher" }
                    $Snap = Get-FullStateSnapshot
                    $IconExe = $Snap.detected.resolvedExe
                    if ($Target -eq "settings") {
                        $Lnk = New-DesktopSettingsShortcut -ExePath $IconExe -Silent
                    } else {
                        $Lnk = New-DesktopLauncherShortcut -ExePath $IconExe -BoundParams @{} -Silent
                    }
                    Send-JsonResponse -Response $Res -StatusCode 200 -Data @{ ok = $true; path = $Lnk }
                }
                "POST /api/open-folder" {
                    $Body = Read-JsonBody -Request $Req
                    $Kind = if ($Body -and $Body.kind) { [string]$Body.kind } else { "profiles" }
                    $Snap = Get-FullStateSnapshot
                    $Folder = switch ($Kind) {
                        "config"   { Split-Path -Parent $Snap.configPath }
                        "exe"      { if ($Snap.detected.resolvedExe) { Split-Path -Parent $Snap.detected.resolvedExe } else { "" } }
                        default    { $Snap.effectiveProfilesRoot }
                    }
                    if (-not [string]::IsNullOrWhiteSpace($Folder)) {
                        if (-not (Test-Path -LiteralPath $Folder)) {
                            New-Item -ItemType Directory -Force -Path $Folder | Out-Null
                        }
                        Start-Process -FilePath "explorer.exe" -ArgumentList "`"$Folder`""
                        Send-JsonResponse -Response $Res -StatusCode 200 -Data @{ ok = $true; path = $Folder }
                    } else {
                        Send-JsonResponse -Response $Res -StatusCode 400 -Data @{ ok = $false; error = "Target folder not available." }
                    }
                }
                "GET /api/logs" {
                    $Snap = Get-FullStateSnapshot
                    $LogPath = Join-Path $Snap.effectiveProfilesRoot "launcher.log"
                    $Lines = @()
                    if (Test-Path -LiteralPath $LogPath -PathType Leaf) {
                        $Lines = @(Get-Content -LiteralPath $LogPath -Tail 120 -Encoding UTF8 -ErrorAction SilentlyContinue)
                    }
                    Send-JsonResponse -Response $Res -StatusCode 200 -Data @{
                        ok      = $true
                        logPath = $LogPath
                        lines   = $Lines
                    }
                }
                "POST /api/ping" {
                    Send-JsonResponse -Response $Res -StatusCode 200 -Data @{ ok = $true }
                }
                "POST /api/shutdown" {
                    Send-JsonResponse -Response $Res -StatusCode 200 -Data @{ ok = $true }
                    $ShouldStop = $true
                }
                default {
                    Send-JsonResponse -Response $Res -StatusCode 404 -Data @{ ok = $false; error = "Not found." }
                }
            }
        } catch {
            try {
                Send-JsonResponse -Response $Res -StatusCode 500 -Data @{
                    ok    = $false
                    error = $_.Exception.Message
                }
            } catch {}
        }
    }
} finally {
    try { $Listener.Stop() } catch {}
    try { $Listener.Close() } catch {}
}
