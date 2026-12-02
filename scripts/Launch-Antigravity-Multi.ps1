<#
.SYNOPSIS
    Antigravity Multi-Instance Launcher v3.0 (agy-win-tools)
.DESCRIPTION
    Pragmatic, zero-dependency Windows desktop multi-instance launcher for Antigravity.

    Key Capabilities:
    - Single-instance Mutex lock prevents duplicate launches on rapid double-clicks.
    - Reads runtime settings from ..\config\antigravity-multi.json (editable via
      Open-Settings.bat visual UI or directly). CLI parameters override config values.
    - Supports three Launch Modes:
        * auto     : Prefers detected Proxy Launcher with Fail-Closed guards; falls back
                     cleanly to standard Antigravity executable if no proxy launcher exists.
        * proxy    : Strictly uses configured or detected Proxy Launcher / custom proxied
                     Antigravity app with Fail-Closed DLL & local proxy port verification.
        * standard : Directly launches standard or custom Antigravity executable without
                     proxy launcher or DLL warnings.
    - Isolates secondary instances with dedicated --user-data-dir, virtualized USERPROFILE
      with shell-folder junctions, shared extensions, Git/SSH config passthrough, and
      optional SSH_CONNECTION credential-store isolation.
    - Optional pre-flight PE x86-64 Region Unlock auto-healing via RegionUnlock.ps1.
    - Dot-sourceable: when dot-sourced (`. .\Launch-Antigravity-Multi.ps1`), exports all
      helper functions for SettingsServer.ps1 without triggering launch.
    - Pure ASCII source for 100% compatibility with Windows PowerShell 5.1 and 7+.
#>

[CmdletBinding()]
param(
    [ValidateSet("", "auto", "proxy", "standard")]
    [string]$LaunchMode = "",

    # Number of isolated secondary instances to launch (-1 = use config file or all listed profiles)
    [int]$SecondaryCount = -1,

    # Comma-separated or string array, e.g. -SecondaryProfiles "Account2,Account3"
    [string[]]$SecondaryProfiles = @(),

    # Optional explicit path to config directory or JSON file
    [string]$ConfigPath = "",

    # Root directory for isolated profile data and logs
    [string]$ProfilesRoot = "",

    # Optional explicit path to your proxy launcher or custom proxied app (.lnk, .exe, .bat, .cmd)
    [string]$CustomProxyLauncherPath = "",

    # Optional explicit path to standard/custom Antigravity executable (.exe)
    [string]$CustomExePath = "",

    # Optional explicit proxy port to health-check (0 = auto-detect from proxy config)
    [int]$ExpectedProxyPort = 0,

    # Skip launching Primary Window
    [switch]$SkipPrimary,

    # Disable SSH_CONNECTION credential-store bypass (use if OAuth browser callback fails)
    [switch]$NoCredentialBypass,

    # Skip local proxy port TCP probe
    [switch]$SkipProxyPortCheck,

    # Skip automatic PE x86-64 region unlock for language_server.exe
    [switch]$SkipRegionUnlock,

    # Generate Desktop shortcut for launching multi-instance and exit
    [switch]$CreateShortcut,

    # Generate Desktop shortcut for opening the visual Settings UI and exit
    [switch]$CreateSettingsShortcut
)

$ErrorActionPreference = "Stop"

$script:ScriptDir = if (-not [string]::IsNullOrWhiteSpace($PSScriptRoot)) {
    $PSScriptRoot
} elseif (-not [string]::IsNullOrWhiteSpace($PSCommandPath)) {
    Split-Path -Parent $PSCommandPath
} else {
    (Get-Location).Path
}

# Resolve repository root (supports running from scripts\ or directly from root)
$script:RepoRoot = if ((Split-Path -Leaf $script:ScriptDir) -ieq "scripts") {
    Split-Path -Parent $script:ScriptDir
} else {
    $script:ScriptDir
}

$script:DefaultProfilesRoot = Join-Path $env:LOCALAPPDATA "Antigravity_Profiles"
$script:LogFile = Join-Path $script:DefaultProfilesRoot "launcher.log"
$script:ShortcutName = "Antigravity Multi"
$script:SettingsShortcutName = "Antigravity Settings"
$script:ValidExeNames = @("Antigravity.exe", "Antigravity IDE.exe")
$script:ExcludedNameRegex = "(?i)(proxy|launcher|patch|updater|unins|setup|helper)"
$script:MaxSafeSecondaryWithoutPrompt = 10

# Localized "Proxy" words via Unicode code points (keeps script 100% pure ASCII)
$script:WordProxyCN = ([string][char]0x4EE3) + ([string][char]0x7406)
$script:WordProxyRU = ([string][char]0x041F) + ([string][char]0x0440) + ([string][char]0x043E) + ([string][char]0x043A) + ([string][char]0x0441) + ([string][char]0x0438)

#region Helper Functions

function Write-Log {
    param(
        [string]$Message,
        [ValidateSet("INFO", "WARN", "ERROR")]
        [string]$Level = "INFO"
    )
    try {
        $LogDir = Split-Path -Parent $script:LogFile
        if (-not [string]::IsNullOrWhiteSpace($LogDir) -and (-not (Test-Path -LiteralPath $LogDir))) {
            New-Item -ItemType Directory -Force -Path $LogDir | Out-Null
        }
        if ((Test-Path -LiteralPath $script:LogFile) -and ((Get-Item -LiteralPath $script:LogFile).Length -gt 524288)) {
            Move-Item -LiteralPath $script:LogFile -Destination "$($script:LogFile).old" -Force
        }
        $Timestamp = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
        Add-Content -LiteralPath $script:LogFile -Value "[$Timestamp] [$Level] $Message" -Encoding UTF8
    } catch {
        # Logging failure must not abort execution
    }
}

function Show-TopMostDialog {
    param(
        [string]$Message,
        [string]$Title = "Antigravity Win Tools",
        [ValidateSet("Error", "Warning", "Information")]
        [string]$Icon = "Information",
        [ValidateSet("OK", "YesNo")]
        [string]$Buttons = "OK"
    )
    Add-Type -AssemblyName System.Windows.Forms
    Add-Type -AssemblyName System.Drawing
    try { [System.Windows.Forms.Application]::EnableVisualStyles() } catch {}

    $TopForm = New-Object System.Windows.Forms.Form
    $TopForm.TopMost = $true
    $TopForm.StartPosition = [System.Windows.Forms.FormStartPosition]::CenterScreen
    $TopForm.ShowInTaskbar = $false
    $TopForm.FormBorderStyle = [System.Windows.Forms.FormBorderStyle]::FixedToolWindow
    $TopForm.Opacity = 0
    $TopForm.Size = New-Object System.Drawing.Size(1, 1)
    $TopForm.Show()
    $TopForm.Activate()

    try {
        $MsgButtons = [System.Windows.Forms.MessageBoxButtons]::$Buttons
        $MsgIcon = [System.Windows.Forms.MessageBoxIcon]::$Icon
        return [System.Windows.Forms.MessageBox]::Show($TopForm, $Message, $Title, $MsgButtons, $MsgIcon)
    } finally {
        $TopForm.Close()
        $TopForm.Dispose()
    }
}

function Normalize-ProfileNames {
    param([string[]]$RawNames)
    if ($null -eq $RawNames -or $RawNames.Count -eq 0) { return @() }
    $Result = @(
        $RawNames |
            ForEach-Object { if ($null -ne $_) { $_ -split "," } } |
            ForEach-Object { $_.Trim() } |
            Where-Object { -not [string]::IsNullOrWhiteSpace($_) } |
            Select-Object -Unique
    )
    return $Result
}

function Resolve-ConfigFilePath {
    param(
        [string]$OverrideConfigPath,
        [string]$BaseDir
    )
    if (-not [string]::IsNullOrWhiteSpace($OverrideConfigPath)) {
        if (Test-Path -LiteralPath $OverrideConfigPath -PathType Container) {
            return (Join-Path $OverrideConfigPath "antigravity-multi.json")
        }
        return $OverrideConfigPath
    }
    $DefaultConfigDir = Join-Path $BaseDir "config"
    return (Join-Path $DefaultConfigDir "antigravity-multi.json")
}

function New-DefaultLauncherConfigObject {
    return [ordered]@{
        _guide                  = "Edit via Open-Settings.bat (visual UI) or directly in this file. Total windows = (launchPrimary ? 1 : 0) + secondaryCount."
        uiLanguage              = "zh"
        launchMode              = "auto"
        launchPrimary           = $true
        secondaryCount          = 1
        profilePrefix           = "Account"
        profileStartIndex       = 2
        secondaryProfiles       = @()
        profilesRoot            = ""
        customProxyLauncherPath = ""
        customExePath           = ""
        expectedProxyPort       = 0
        noCredentialBypass      = $false
        skipProxyPortCheck      = $false
        autoRegionUnlock        = $true
    }
}

function Save-LauncherConfigFile {
    param(
        [Parameter(Mandatory = $true)]
        [string]$FilePath,
        [Parameter(Mandatory = $true)]
        [System.Collections.IDictionary]$ConfigObject
    )
    $ParentDir = Split-Path -Parent $FilePath
    if (-not [string]::IsNullOrWhiteSpace($ParentDir) -and (-not (Test-Path -LiteralPath $ParentDir))) {
        New-Item -ItemType Directory -Force -Path $ParentDir | Out-Null
    }
    $JsonText = ($ConfigObject | ConvertTo-Json -Depth 5) + "`r`n"
    $Utf8NoBom = New-Object System.Text.UTF8Encoding($false)
    $TmpPath = "$FilePath.tmp_$PID"
    try {
        [System.IO.File]::WriteAllText($TmpPath, $JsonText, $Utf8NoBom)
        try {
            [System.IO.File]::Replace($TmpPath, $FilePath, $null, $true)
        } catch {
            Move-Item -LiteralPath $TmpPath -Destination $FilePath -Force
        }
    } finally {
        if (Test-Path -LiteralPath $TmpPath -PathType Leaf) {
            Remove-Item -LiteralPath $TmpPath -Force -ErrorAction SilentlyContinue
        }
    }
}

function Initialize-DefaultConfigFile {
    param([string]$FilePath)
    Save-LauncherConfigFile -FilePath $FilePath -ConfigObject (New-DefaultLauncherConfigObject)
}

function Load-LauncherConfig {
    param(
        [string]$OverrideConfigPath,
        [string]$BaseDir
    )
    $CfgPath = Resolve-ConfigFilePath -OverrideConfigPath $OverrideConfigPath -BaseDir $BaseDir
    $HasExplicitOverride = -not [string]::IsNullOrWhiteSpace($OverrideConfigPath)

    if (-not (Test-Path -LiteralPath $CfgPath -PathType Leaf)) {
        if ($HasExplicitOverride) {
            throw "Specified config file does not exist: $CfgPath"
        }
        Initialize-DefaultConfigFile -FilePath $CfgPath
    }

    try {
        $RawJson = Get-Content -LiteralPath $CfgPath -Raw -Encoding UTF8 -ErrorAction Stop
        $Parsed = $RawJson | ConvertFrom-Json -ErrorAction Stop
    } catch {
        throw "Failed to parse config JSON at:`n$CfgPath`n`nError: $($_.Exception.Message)"
    }

    if ($null -eq $Parsed) {
        throw "Config JSON is empty at: $CfgPath"
    }

    $PropNames = @($Parsed.PSObject.Properties | ForEach-Object { $_.Name })

    $UiLanguage = "zh"
    if ($PropNames -contains "uiLanguage" -and (-not [string]::IsNullOrWhiteSpace([string]$Parsed.uiLanguage))) {
        $LangCandidate = ([string]$Parsed.uiLanguage).Trim().ToLowerInvariant()
        if ($LangCandidate -in @("zh", "ru", "en")) {
            $UiLanguage = $LangCandidate
        }
    }

    $CfgLaunchMode = "auto"
    if ($PropNames -contains "launchMode" -and (-not [string]::IsNullOrWhiteSpace([string]$Parsed.launchMode))) {
        $ModeCandidate = ([string]$Parsed.launchMode).Trim().ToLowerInvariant()
        if ($ModeCandidate -in @("auto", "proxy", "standard")) {
            $CfgLaunchMode = $ModeCandidate
        }
    }

    $LaunchPrimary = if ($PropNames -contains "launchPrimary" -and $null -ne $Parsed.launchPrimary) {
        [bool]$Parsed.launchPrimary
    } else {
        $true
    }

    $CfgSecondaryCount = $null
    if ($PropNames -contains "secondaryCount" -and $null -ne $Parsed.secondaryCount) {
        $ParsedCount = 0
        if (-not [int]::TryParse([string]$Parsed.secondaryCount, [ref]$ParsedCount)) {
            throw "Invalid secondaryCount '$($Parsed.secondaryCount)' in $CfgPath (expected integer >= 0 or null)."
        }
        if ($ParsedCount -lt 0) {
            throw "Invalid secondaryCount '$ParsedCount' in $CfgPath (must be >= 0)."
        }
        $CfgSecondaryCount = $ParsedCount
    }

    $ProfilePrefix = if ($PropNames -contains "profilePrefix" -and (-not [string]::IsNullOrWhiteSpace([string]$Parsed.profilePrefix))) {
        ([string]$Parsed.profilePrefix).Trim()
    } else {
        "Account"
    }

    $ProfileStartIndex = 2
    if ($PropNames -contains "profileStartIndex" -and $null -ne $Parsed.profileStartIndex) {
        $ParsedIdx = 2
        if (-not [int]::TryParse([string]$Parsed.profileStartIndex, [ref]$ParsedIdx) -or $ParsedIdx -lt 1) {
            throw "Invalid profileStartIndex '$($Parsed.profileStartIndex)' in $CfgPath (must be integer >= 1)."
        }
        $ProfileStartIndex = $ParsedIdx
    }

    $CfgProfiles = @()
    if ($PropNames -contains "secondaryProfiles" -and $null -ne $Parsed.secondaryProfiles) {
        $CfgProfiles = Normalize-ProfileNames -RawNames @($Parsed.secondaryProfiles | ForEach-Object { [string]$_ })
    }

    $CfgProfilesRoot = if ($PropNames -contains "profilesRoot" -and (-not [string]::IsNullOrWhiteSpace([string]$Parsed.profilesRoot))) {
        ([string]$Parsed.profilesRoot).Trim()
    } else {
        ""
    }

    $CfgProxyLauncher = if ($PropNames -contains "customProxyLauncherPath" -and (-not [string]::IsNullOrWhiteSpace([string]$Parsed.customProxyLauncherPath))) {
        ([string]$Parsed.customProxyLauncherPath).Trim()
    } else {
        ""
    }

    $CfgExePath = if ($PropNames -contains "customExePath" -and (-not [string]::IsNullOrWhiteSpace([string]$Parsed.customExePath))) {
        ([string]$Parsed.customExePath).Trim()
    } else {
        ""
    }

    $CfgPort = 0
    if ($PropNames -contains "expectedProxyPort" -and $null -ne $Parsed.expectedProxyPort) {
        $ParsedPort = 0
        if ([int]::TryParse([string]$Parsed.expectedProxyPort, [ref]$ParsedPort) -and $ParsedPort -ge 0 -and $ParsedPort -le 65535) {
            $CfgPort = $ParsedPort
        } else {
            throw "Invalid expectedProxyPort '$($Parsed.expectedProxyPort)' in $CfgPath."
        }
    }

    $CfgNoCredBypass = if ($PropNames -contains "noCredentialBypass" -and $null -ne $Parsed.noCredentialBypass) {
        [bool]$Parsed.noCredentialBypass
    } else {
        $false
    }

    $CfgSkipPortCheck = if ($PropNames -contains "skipProxyPortCheck" -and $null -ne $Parsed.skipProxyPortCheck) {
        [bool]$Parsed.skipProxyPortCheck
    } else {
        $false
    }

    $CfgAutoRegionUnlock = if ($PropNames -contains "autoRegionUnlock" -and $null -ne $Parsed.autoRegionUnlock) {
        [bool]$Parsed.autoRegionUnlock
    } else {
        $true
    }

    return [PSCustomObject]@{
        ConfigFilePath          = $CfgPath
        UiLanguage              = $UiLanguage
        LaunchMode              = $CfgLaunchMode
        LaunchPrimary           = $LaunchPrimary
        SecondaryCount          = $CfgSecondaryCount
        ProfilePrefix           = $ProfilePrefix
        ProfileStartIndex       = $ProfileStartIndex
        SecondaryProfiles       = $CfgProfiles
        ProfilesRoot            = $CfgProfilesRoot
        CustomProxyLauncherPath = $CfgProxyLauncher
        CustomExePath           = $CfgExePath
        ExpectedProxyPort       = $CfgPort
        NoCredentialBypass      = $CfgNoCredBypass
        SkipProxyPortCheck      = $CfgSkipPortCheck
        AutoRegionUnlock        = $CfgAutoRegionUnlock
    }
}

function Resolve-TargetProfiles {
    param(
        [string[]]$BaseProfiles,
        [object]$DesiredCount,
        [string]$Prefix = "Account",
        [int]$StartIndex = 2
    )

    $NormalizedBase = Normalize-ProfileNames -RawNames $BaseProfiles

    if ($null -eq $DesiredCount) {
        if ($NormalizedBase.Count -gt 0) {
            return $NormalizedBase
        }
        $EffectiveCount = 1
    } else {
        $EffectiveCount = [int]$DesiredCount
    }

    if ($EffectiveCount -le 0) {
        return @()
    }

    $Selected = New-Object System.Collections.Generic.List[string]
    foreach ($Name in $NormalizedBase) {
        if ($Selected.Count -ge $EffectiveCount) { break }
        if (-not $Selected.Contains($Name)) {
            $Selected.Add($Name)
        }
    }

    $Idx = $StartIndex
    while ($Selected.Count -lt $EffectiveCount) {
        $Candidate = "$Prefix$Idx"
        $AlreadyExists = $false
        foreach ($Existing in $Selected) {
            if ($Existing -ieq $Candidate) {
                $AlreadyExists = $true
                break
            }
        }
        if (-not $AlreadyExists) {
            $Selected.Add($Candidate)
        }
        $Idx++
    }

    return @($Selected.ToArray())
}

function Resolve-ShortcutInfo {
    param([string]$LnkPath)
    $Wsh = $null
    $Shortcut = $null
    try {
        $Wsh = New-Object -ComObject WScript.Shell
        $Shortcut = $Wsh.CreateShortcut($LnkPath)
        return [PSCustomObject]@{
            TargetPath       = $Shortcut.TargetPath
            Arguments        = $Shortcut.Arguments
            WorkingDirectory = $Shortcut.WorkingDirectory
            IconLocation     = $Shortcut.IconLocation
        }
    } catch {
        return $null
    } finally {
        if ($null -ne $Shortcut) { [void][System.Runtime.InteropServices.Marshal]::ReleaseComObject($Shortcut) }
        if ($null -ne $Wsh) { [void][System.Runtime.InteropServices.Marshal]::ReleaseComObject($Wsh) }
    }
}

function Test-ValidAntigravityExe {
    param([string]$CandidatePath)
    if ([string]::IsNullOrWhiteSpace($CandidatePath)) { return $false }
    if (-not (Test-Path -LiteralPath $CandidatePath -PathType Leaf)) { return $false }
    $LeafName = Split-Path -Leaf $CandidatePath
    if ($LeafName -match $script:ExcludedNameRegex) { return $false }
    return ($script:ValidExeNames -contains $LeafName)
}

function Get-PreferredStartMenuProxyPath {
    $StartMenuPrograms = Join-Path $env:APPDATA "Microsoft\Windows\Start Menu\Programs"
    return (Join-Path $StartMenuPrograms "Antigravity ($($script:WordProxyCN)).lnk")
}

function Find-AllProxyLaunchers {
    $Found = New-Object System.Collections.Generic.List[PSCustomObject]
    $Seen = New-Object System.Collections.Generic.HashSet[string]([System.StringComparer]::OrdinalIgnoreCase)

    $StartMenuRoots = @(
        (Join-Path $env:APPDATA "Microsoft\Windows\Start Menu\Programs"),
        (Join-Path $env:ProgramData "Microsoft\Windows\Start Menu\Programs")
    ) | Where-Object { -not [string]::IsNullOrWhiteSpace($_) -and (Test-Path -LiteralPath $_) } | Select-Object -Unique

    $PreferredNames = @(
        "Antigravity ($($script:WordProxyCN)).lnk",
        "Antigravity (Proxy).lnk",
        "Antigravity ($($script:WordProxyRU)).lnk"
    )

    foreach ($Root in $StartMenuRoots) {
        foreach ($Name in $PreferredNames) {
            $ExactPath = Join-Path $Root $Name
            if ((Test-Path -LiteralPath $ExactPath -PathType Leaf) -and $Seen.Add($ExactPath)) {
                $Info = Resolve-ShortcutInfo -LnkPath $ExactPath
                $Target = if ($null -ne $Info) { $Info.TargetPath } else { "" }
                $Found.Add([PSCustomObject]@{
                    Name   = [System.IO.Path]::GetFileNameWithoutExtension($ExactPath)
                    Path   = $ExactPath
                    Target = $Target
                    Source = "StartMenu"
                    Score  = 200
                })
            }
        }
    }

    foreach ($Dir in $StartMenuRoots) {
        $Files = Get-ChildItem -LiteralPath $Dir -File -Recurse -Depth 2 -ErrorAction SilentlyContinue |
            Where-Object { $_.Extension -eq ".lnk" }
        foreach ($File in $Files) {
            if ($File.BaseName -like "*$($script:ShortcutName)*" -or $File.BaseName -like "*$($script:SettingsShortcutName)*") { continue }
            if ($File.Name -notmatch "(?i)(antigravity|ag[-_\s]?proxy)") { continue }
            if (-not ($File.BaseName -like "*$($script:WordProxyCN)*" -or $File.BaseName -like "*$($script:WordProxyRU)*" -or $File.BaseName -match "(?i)proxy")) { continue }
            if (-not $Seen.Add($File.FullName)) { continue }

            $Info = Resolve-ShortcutInfo -LnkPath $File.FullName
            if ($null -eq $Info -or [string]::IsNullOrWhiteSpace($Info.TargetPath)) { continue }
            if ($Info.TargetPath -match "(?i)(powershell|pwsh)\.exe$") { continue }
            if (-not (Test-Path -LiteralPath $Info.TargetPath -PathType Leaf)) { continue }

            $Score = 100
            if ($Info.TargetPath -match "(?i)AntigravityLauncher\.exe$") { $Score += 50 }
            if ($Dir -eq $StartMenuRoots[0]) { $Score += 20 }
            $Found.Add([PSCustomObject]@{
                Name   = $File.BaseName
                Path   = $File.FullName
                Target = $Info.TargetPath
                Source = "StartMenu"
                Score  = $Score
            })
        }
    }

    $DesktopDirs = @(
        [Environment]::GetFolderPath("Desktop"),
        [Environment]::GetFolderPath("CommonDesktopDirectory")
    ) | Where-Object { -not [string]::IsNullOrWhiteSpace($_) -and (Test-Path -LiteralPath $_) } | Select-Object -Unique

    foreach ($Dir in $DesktopDirs) {
        $Files = Get-ChildItem -LiteralPath $Dir -File -ErrorAction SilentlyContinue |
            Where-Object { $_.Extension -in @(".lnk", ".exe", ".bat", ".cmd") }
        foreach ($File in $Files) {
            if ($File.BaseName -like "*$($script:ShortcutName)*" -or $File.BaseName -like "*$($script:SettingsShortcutName)*") { continue }
            if ($File.Name -notmatch "(?i)(antigravity|ag[-_\s]?proxy)") { continue }
            if (-not ($File.BaseName -like "*$($script:WordProxyCN)*" -or $File.BaseName -like "*$($script:WordProxyRU)*" -or $File.BaseName -match "(?i)proxy")) { continue }
            if (-not $Seen.Add($File.FullName)) { continue }

            $Score = 50
            $Target = $File.FullName
            if ($File.Extension -ieq ".lnk") {
                $Info = Resolve-ShortcutInfo -LnkPath $File.FullName
                if ($null -eq $Info -or [string]::IsNullOrWhiteSpace($Info.TargetPath)) { continue }
                if ($Info.TargetPath -match "(?i)(powershell|pwsh)\.exe$") { continue }
                if (-not (Test-Path -LiteralPath $Info.TargetPath -PathType Leaf)) { continue }
                $Target = $Info.TargetPath
                if ($Info.TargetPath -match "(?i)AntigravityLauncher\.exe$") { $Score += 40 }
            }
            $Found.Add([PSCustomObject]@{
                Name   = $File.BaseName
                Path   = $File.FullName
                Target = $Target
                Source = "Desktop"
                Score  = $Score
            })
        }
    }

    return @($Found | Sort-Object -Property Score -Descending)
}

function Find-ProxyLauncher {
    param([string]$OverridePath)

    if (-not [string]::IsNullOrWhiteSpace($OverridePath)) {
        $OverrideCandidates = @($OverridePath)
        if ($OverridePath -notmatch "(?i)\.(lnk|exe|bat|cmd)$") {
            $OverrideCandidates += "$OverridePath.lnk"
        }
        foreach ($Cand in $OverrideCandidates) {
            if (Test-Path -LiteralPath $Cand -PathType Leaf) {
                return $Cand
            }
        }
        Write-Log "CustomProxyLauncherPath does not exist: $OverridePath" "WARN"
    }

    $All = Find-AllProxyLaunchers
    if ($All.Count -gt 0) {
        return $All[0].Path
    }
    return $null
}

function Resolve-LauncherSpec {
    param([string]$LauncherPath)

    if ([string]::IsNullOrWhiteSpace($LauncherPath) -or (-not (Test-Path -LiteralPath $LauncherPath -PathType Leaf))) {
        return $null
    }

    $ShortcutPath = ""
    $TargetPath = $LauncherPath
    $Arguments = ""
    $WorkingDirectory = Split-Path -Parent $LauncherPath
    $IconLocation = ""

    if ($LauncherPath -match "(?i)\.lnk$") {
        $ShortcutPath = $LauncherPath
        $Info = Resolve-ShortcutInfo -LnkPath $LauncherPath
        if ($null -eq $Info -or [string]::IsNullOrWhiteSpace($Info.TargetPath)) {
            return $null
        }
        $TargetPath = $Info.TargetPath
        $Arguments = if ($null -ne $Info.Arguments) { $Info.Arguments.Trim() } else { "" }
        $WorkingDirectory = if (-not [string]::IsNullOrWhiteSpace($Info.WorkingDirectory)) {
            $Info.WorkingDirectory
        } else {
            Split-Path -Parent $TargetPath
        }
        $IconLocation = if ($null -ne $Info.IconLocation) { $Info.IconLocation } else { "" }
    }

    $IsValidTarget = (-not [string]::IsNullOrWhiteSpace($TargetPath)) -and (Test-Path -LiteralPath $TargetPath -PathType Leaf)
    $TargetLeaf = if ($TargetPath) { Split-Path -Leaf $TargetPath } else { "" }
    $IsAntigravityLauncher = $IsValidTarget -and ($TargetLeaf -ieq "AntigravityLauncher.exe")
    $SupportsDirectArgs = $IsValidTarget -and ($TargetPath -match "(?i)\.exe$")

    # Resolve proxy package root directory (contains ide\, app_path.txt, etc.)
    $ProxyRootDir = $WorkingDirectory
    $TargetParent = if ($TargetPath) { Split-Path -Parent $TargetPath } else { "" }
    if (-not [string]::IsNullOrWhiteSpace($TargetParent)) {
        $ParentLeaf = Split-Path -Leaf $TargetParent
        if ($ParentLeaf -match "^(?i)(launcher|scripts)$") {
            $GrandParent = Split-Path -Parent $TargetParent
            if (-not [string]::IsNullOrWhiteSpace($GrandParent) -and (Test-Path -LiteralPath $GrandParent -PathType Container)) {
                $ProxyRootDir = $GrandParent
            }
        } elseif ([string]::IsNullOrWhiteSpace($ProxyRootDir)) {
            $ProxyRootDir = $TargetParent
        }
    }

    return [PSCustomObject]@{
        EntryPath             = $LauncherPath
        ShortcutPath          = $ShortcutPath
        TargetPath            = $TargetPath
        Arguments             = $Arguments
        WorkingDirectory      = $WorkingDirectory
        IconLocation          = $IconLocation
        ProxyRootDir          = $ProxyRootDir
        IsValidTarget         = $IsValidTarget
        IsAntigravityLauncher = $IsAntigravityLauncher
        SupportsDirectArgs    = $SupportsDirectArgs
    }
}

function Find-AllAntigravityExes {
    param([PSCustomObject]$LauncherSpec = $null)

    $CandidateList = New-Object System.Collections.Generic.List[string]

    if ($null -ne $LauncherSpec) {
        $AppPathDirs = @(
            $LauncherSpec.ProxyRootDir,
            $LauncherSpec.WorkingDirectory,
            $(if ($LauncherSpec.TargetPath) { Split-Path -Parent $LauncherSpec.TargetPath })
        ) | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | Select-Object -Unique

        foreach ($Dir in $AppPathDirs) {
            $AppPathFile = Join-Path $Dir "app_path.txt"
            if (Test-Path -LiteralPath $AppPathFile -PathType Leaf) {
                try {
                    $SavedAppDir = (Get-Content -LiteralPath $AppPathFile -Raw -Encoding UTF8 -ErrorAction Stop).Trim()
                    if (-not [string]::IsNullOrWhiteSpace($SavedAppDir)) {
                        foreach ($ExeName in $script:ValidExeNames) {
                            $CandidateList.Add((Join-Path $SavedAppDir $ExeName))
                        }
                    }
                } catch {}
            }
        }

        if (-not [string]::IsNullOrWhiteSpace($LauncherSpec.IconLocation)) {
            $IconExe = ($LauncherSpec.IconLocation -split ",")[0].Trim().Trim('"')
            if (Test-ValidAntigravityExe -CandidatePath $IconExe) {
                $CandidateList.Add($IconExe)
            }
        }

        if ($LauncherSpec.TargetPath -and (Test-ValidAntigravityExe -CandidatePath $LauncherSpec.TargetPath)) {
            $CandidateList.Add($LauncherSpec.TargetPath)
        }

        foreach ($Dir in $AppPathDirs) {
            if (Test-Path -LiteralPath $Dir -PathType Container) {
                foreach ($ExeName in $script:ValidExeNames) {
                    $CandidateList.Add((Join-Path $Dir $ExeName))
                }
            }
        }
    }

    $StandardDirs = @(
        (Join-Path $env:LOCALAPPDATA "Programs\Antigravity"),
        (Join-Path $env:LOCALAPPDATA "Programs\Antigravity IDE"),
        (Join-Path $env:ProgramFiles "Antigravity"),
        (Join-Path $env:ProgramFiles "Antigravity IDE")
    )
    foreach ($Dir in $StandardDirs) {
        foreach ($ExeName in $script:ValidExeNames) {
            $CandidateList.Add((Join-Path $Dir $ExeName))
        }
    }

    $RegPaths = @(
        "HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*",
        "HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*",
        "HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*"
    )
    foreach ($RegPath in $RegPaths) {
        $Entries = Get-ItemProperty -Path $RegPath -ErrorAction SilentlyContinue |
            Where-Object { $_.DisplayName -match "(?i)Antigravity" -and $_.DisplayName -notmatch $script:ExcludedNameRegex }
        foreach ($Entry in $Entries) {
            if ($Entry.InstallLocation) {
                foreach ($ExeName in $script:ValidExeNames) {
                    $CandidateList.Add((Join-Path $Entry.InstallLocation $ExeName))
                }
            }
            if ($Entry.DisplayIcon) {
                $IconExe = ($Entry.DisplayIcon -split ",")[0].Trim('"')
                $CandidateList.Add($IconExe)
            }
        }
    }

    $Verified = New-Object System.Collections.Generic.List[string]
    $Seen = New-Object System.Collections.Generic.HashSet[string]([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($Path in $CandidateList) {
        if ((Test-ValidAntigravityExe -CandidatePath $Path) -and $Seen.Add($Path)) {
            $Verified.Add($Path)
        }
    }
    return @($Verified.ToArray())
}

function Find-AntigravityExe {
    param(
        [string]$OverridePath,
        [PSCustomObject]$LauncherSpec
    )

    if (-not [string]::IsNullOrWhiteSpace($OverridePath)) {
        if (Test-Path -LiteralPath $OverridePath -PathType Leaf) {
            return $OverridePath
        }
        Write-Log "CustomExePath does not exist: $OverridePath" "WARN"
    }

    $All = Find-AllAntigravityExes -LauncherSpec $LauncherSpec
    if ($All.Count -gt 0) {
        return $All[0]
    }
    return $null
}

function Find-ProxyDllInDir {
    param([string]$ExeDir)
    if ([string]::IsNullOrWhiteSpace($ExeDir) -or (-not (Test-Path -LiteralPath $ExeDir -PathType Container))) {
        return $null
    }
    $DllNames = @("version.dll", "winmm.dll", "dbghelp.dll", "winhttp.dll", "dxgi.dll")
    foreach ($Dll in $DllNames) {
        $FullPath = Join-Path $ExeDir $Dll
        if (Test-Path -LiteralPath $FullPath -PathType Leaf) {
            return $Dll
        }
    }
    return $null
}

function Get-ProxyConfigInfo {
    param(
        [string]$ExeDir,
        [PSCustomObject]$LauncherSpec,
        [int]$OverridePort
    )
    if ($OverridePort -gt 0) {
        return [PSCustomObject]@{
            Host   = "127.0.0.1"
            Port   = $OverridePort
            Type   = "override"
            Source = "CLI/Config override"
        }
    }

    $SearchDirs = @($ExeDir)
    if ($null -ne $LauncherSpec -and -not [string]::IsNullOrWhiteSpace($LauncherSpec.ProxyRootDir)) {
        $SearchDirs += (Join-Path $LauncherSpec.ProxyRootDir "ide")
        $SearchDirs += (Join-Path $LauncherSpec.ProxyRootDir "Patch")
        $SearchDirs += $LauncherSpec.ProxyRootDir
    }
    $SearchDirs = $SearchDirs | Where-Object { -not [string]::IsNullOrWhiteSpace($_) -and (Test-Path -LiteralPath $_) } | Select-Object -Unique

    $ConfigCandidates = @(
        "config.json",
        "proxy.json",
        "antigravity-proxy.json",
        "proxy_config.json",
        "config.toml",
        "proxy.ini"
    )

    foreach ($Dir in $SearchDirs) {
        foreach ($Cfg in $ConfigCandidates) {
            $CfgPath = Join-Path $Dir $Cfg
            if (-not (Test-Path -LiteralPath $CfgPath -PathType Leaf)) { continue }
            try {
                $Raw = Get-Content -LiteralPath $CfgPath -Raw -Encoding UTF8 -ErrorAction Stop
                if ($Cfg -match "(?i)\.json$") {
                    $Parsed = $Raw | ConvertFrom-Json -ErrorAction Stop
                    if ($null -ne $Parsed -and $null -ne $Parsed.proxy -and $Parsed.proxy.port) {
                        $CfgPort = [int]$Parsed.proxy.port
                        if ($CfgPort -gt 0 -and $CfgPort -le 65535) {
                            $CfgHost = if (-not [string]::IsNullOrWhiteSpace($Parsed.proxy.host)) { $Parsed.proxy.host.Trim() } else { "127.0.0.1" }
                            $CfgType = if (-not [string]::IsNullOrWhiteSpace($Parsed.proxy.type)) { $Parsed.proxy.type.Trim() } else { "socks5" }
                            return [PSCustomObject]@{
                                Host   = $CfgHost
                                Port   = $CfgPort
                                Type   = $CfgType
                                Source = $CfgPath
                            }
                        }
                    }
                }
                if ($Raw -match "(?:127\.0\.0\.1|localhost):(\d{2,5})") {
                    $RxPort = [int]$Matches[1]
                    if ($RxPort -gt 0 -and $RxPort -le 65535) {
                        return [PSCustomObject]@{
                            Host   = "127.0.0.1"
                            Port   = $RxPort
                            Type   = "proxy"
                            Source = $CfgPath
                        }
                    }
                }
            } catch {}
        }
    }
    return $null
}

function Test-LocalTcpPort {
    param(
        [string]$TargetHost = "127.0.0.1",
        [int]$Port,
        [int]$TimeoutMs = 800
    )
    $Client = $null
    try {
        $Client = New-Object System.Net.Sockets.TcpClient
        $Async = $Client.BeginConnect($TargetHost, $Port, $null, $null)
        $Connected = $Async.AsyncWaitHandle.WaitOne($TimeoutMs, $false)
        if (-not $Connected) { return $false }
        $Client.EndConnect($Async)
        return $true
    } catch {
        return $false
    } finally {
        if ($null -ne $Client) { $Client.Dispose() }
    }
}

function Get-AntigravityProcesses {
    param([string]$ExtraExeName = "")
    $FilterParts = @("Name = 'Antigravity.exe'", "Name = 'Antigravity IDE.exe'")
    if (-not [string]::IsNullOrWhiteSpace($ExtraExeName)) {
        $SafeExtra = $ExtraExeName -replace "'", ""
        if ($SafeExtra -notin @("Antigravity.exe", "Antigravity IDE.exe")) {
            $FilterParts += "Name = '$SafeExtra'"
        }
    }
    $FilterExpr = $FilterParts -join " OR "
    try {
        $Procs = Get-CimInstance -ClassName Win32_Process -Filter $FilterExpr -ErrorAction Stop |
            ForEach-Object {
                [PSCustomObject]@{
                    ProcessId   = $_.ProcessId
                    CommandLine = $_.CommandLine
                    CimFailed   = $false
                }
            }
        return @($Procs)
    } catch {
        Write-Log "CIM process query failed, falling back to Get-Process: $($_.Exception.Message)" "WARN"
        $Fallback = Get-Process -ErrorAction SilentlyContinue |
            Where-Object { $_.ProcessName -match "^(?i)Antigravity( IDE)?$" } |
            ForEach-Object {
                [PSCustomObject]@{
                    ProcessId   = $_.Id
                    CommandLine = ""
                    CimFailed   = $true
                }
            }
        return @($Fallback)
    }
}

function Test-IsElectronHelperOrNodeProcess {
    param([string]$CommandLine)
    if ([string]::IsNullOrWhiteSpace($CommandLine)) { return $false }
    if ($CommandLine -match "(?i)(?:^|\s)--type=") { return $true }
    if ($CommandLine -match "(?i)(?:^|\s)--import=") { return $true }
    if ($CommandLine -match "(?i)sidecar_sdk") { return $true }
    return $false
}

function Test-PrimaryInstanceRunning {
    param([string]$ExtraExeName = "")
    $Procs = Get-AntigravityProcesses -ExtraExeName $ExtraExeName
    $DefaultUserData = (Join-Path $env:APPDATA "Antigravity").TrimEnd('\')
    $EscapedDefault = [regex]::Escape($DefaultUserData)

    foreach ($P in $Procs) {
        if ($P.CimFailed) { return $true }
        if ([string]::IsNullOrWhiteSpace($P.CommandLine)) { continue }
        if (Test-IsElectronHelperOrNodeProcess -CommandLine $P.CommandLine) { continue }

        if ($P.CommandLine -notmatch "(?i)(?:^|\s)--user-data-dir(?:=|\s)") {
            return $true
        }
        if ($P.CommandLine -match "(?i)--user-data-dir(?:=|\s+)[`"']?$EscapedDefault(?:[`"']|\s|$)") {
            return $true
        }
    }
    return $false
}

function Get-ProfileMainProcess {
    param(
        [string]$UserDataDir,
        [string]$ExtraExeName = ""
    )
    $Procs = Get-AntigravityProcesses -ExtraExeName $ExtraExeName
    $CleanDir = $UserDataDir.TrimEnd('\')
    $EscapedDir = [regex]::Escape($CleanDir)
    foreach ($P in $Procs) {
        if ($P.CimFailed -or [string]::IsNullOrWhiteSpace($P.CommandLine)) { continue }
        if (Test-IsElectronHelperOrNodeProcess -CommandLine $P.CommandLine) { continue }
        if ($P.CommandLine -match "(?i)--user-data-dir(?:=|\s+)[`"']?$EscapedDir(?:[`"']|\s|$)") {
            return $P
        }
    }
    return $null
}

function Find-SharedExtensionsDir {
    param([string]$OrigHome)
    $Candidates = @(
        (Join-Path $OrigHome ".antigravity\extensions"),
        (Join-Path $OrigHome ".antigravity-ide\extensions")
    )
    foreach ($Dir in $Candidates) {
        if (Test-Path -LiteralPath $Dir -PathType Container) {
            return $Dir
        }
    }
    return $null
}

function Initialize-VirtualUserHome {
    param(
        [string]$VirtualHome,
        [string]$OrigHome
    )

    $EnsureDirs = @(
        $VirtualHome,
        (Join-Path $VirtualHome "AppData"),
        (Join-Path $VirtualHome "AppData\Local"),
        (Join-Path $VirtualHome "AppData\Roaming")
    )
    foreach ($Dir in $EnsureDirs) {
        if (-not (Test-Path -LiteralPath $Dir)) {
            New-Item -ItemType Directory -Force -Path $Dir | Out-Null
        }
    }

    $ShellFolderNames = @(
        "Desktop",
        "Documents",
        "Downloads",
        "Favorites",
        "Links",
        "Music",
        "OneDrive",
        "Pictures",
        "Videos"
    )

    foreach ($Name in $ShellFolderNames) {
        $LinkPath = Join-Path $VirtualHome $Name
        if (Test-Path -LiteralPath $LinkPath) {
            continue
        }
        $TargetPath = Join-Path $OrigHome $Name
        if (Test-Path -LiteralPath $TargetPath -PathType Container) {
            try {
                New-Item -ItemType Junction -Path $LinkPath -Target $TargetPath -ErrorAction Stop | Out-Null
            } catch {
                New-Item -ItemType Directory -Force -Path $LinkPath | Out-Null
            }
        } else {
            New-Item -ItemType Directory -Force -Path $LinkPath | Out-Null
        }
    }
}

function Start-IsolatedInstance {
    param(
        [string]$ExePath,
        [PSCustomObject]$LauncherSpec,
        [string]$ProfileName,
        [string]$RootDir,
        [bool]$UseCredentialBypass,
        [bool]$UseProxyLauncher = $false
    )

    $SafeName = $ProfileName -replace '[\\/:*?"<>|]', '_'
    $ProfileDir = Join-Path $RootDir $SafeName
    $VirtualHome = Join-Path $ProfileDir "UserHome"
    $UserDataDir = (Join-Path $ProfileDir "UserData").TrimEnd('\')
    $ExeLeaf = if ($ExePath) { Split-Path -Leaf $ExePath } else { "" }

    $ExistingProc = Get-ProfileMainProcess -UserDataDir $UserDataDir -ExtraExeName $ExeLeaf
    if ($null -ne $ExistingProc) {
        Write-Log "Profile [$SafeName] is already running (PID $($ExistingProc.ProcessId)). Skipping duplicate launch." "INFO"
        return
    }

    New-Item -ItemType Directory -Force -Path $VirtualHome, $UserDataDir | Out-Null

    $OrigHome = [Environment]::GetFolderPath("UserProfile")
    Initialize-VirtualUserHome -VirtualHome $VirtualHome -OrigHome $OrigHome
    $SharedExtDir = Find-SharedExtensionsDir -OrigHome $OrigHome
    $OrigGitConfig = Join-Path $OrigHome ".gitconfig"
    $OrigSshConfig = Join-Path $OrigHome ".ssh\config"
    $ExeDir = Split-Path -Parent $ExePath

    $UseCustomLauncherExe = $UseProxyLauncher -and ($null -ne $LauncherSpec) -and $LauncherSpec.SupportsDirectArgs

    $ArgParts = New-Object System.Collections.Generic.List[string]
    if ($UseCustomLauncherExe -and (-not [string]::IsNullOrWhiteSpace($LauncherSpec.Arguments))) {
        $ArgParts.Add($LauncherSpec.Arguments)
    }
    if ($UseCustomLauncherExe -and $LauncherSpec.IsAntigravityLauncher) {
        if ($UserDataDir -match "\s" -or ($SharedExtDir -and $SharedExtDir -match "\s")) {
            Write-Log "Warning: Profile or extensions path contains whitespace; AntigravityLauncher.exe string.Join() may drop quotes around spaces." "WARN"
        }
    }
    $ArgParts.Add("--user-data-dir=`"$UserDataDir`"")
    if ($SharedExtDir) {
        $ArgParts.Add("--extensions-dir=`"$($SharedExtDir.TrimEnd('\'))`"")
    }

    $Psi = New-Object System.Diagnostics.ProcessStartInfo
    if ($UseCustomLauncherExe) {
        $Psi.FileName = $LauncherSpec.TargetPath
        $Psi.WorkingDirectory = if (-not [string]::IsNullOrWhiteSpace($LauncherSpec.WorkingDirectory)) {
            $LauncherSpec.WorkingDirectory
        } else {
            Split-Path -Parent $LauncherSpec.TargetPath
        }
    } else {
        $Psi.FileName = $ExePath
        $Psi.WorkingDirectory = $ExeDir
    }
    $Psi.Arguments = ($ArgParts -join " ")
    $Psi.UseShellExecute = $false

    $Psi.EnvironmentVariables["USERPROFILE"] = $VirtualHome
    $Psi.EnvironmentVariables["HOME"] = $VirtualHome

    if (Test-Path -LiteralPath $OrigGitConfig -PathType Leaf) {
        $Psi.EnvironmentVariables["GIT_CONFIG_GLOBAL"] = $OrigGitConfig
    }
    if ((Test-Path -LiteralPath $OrigSshConfig -PathType Leaf) -and (-not $Psi.EnvironmentVariables.ContainsKey("GIT_SSH_COMMAND"))) {
        $EscSshCfg = $OrigSshConfig -replace "\\", "/"
        $Psi.EnvironmentVariables["GIT_SSH_COMMAND"] = "ssh -F `"$EscSshCfg`""
    }

    if ($UseCredentialBypass) {
        $Psi.EnvironmentVariables["SSH_CONNECTION"] = "127.0.0.1 1234 127.0.0.1 22"
    }

    $LaunchModeTag = if ($UseCustomLauncherExe) { "proxy/custom launcher" } else { "direct exe" }
    Write-Log "Launching isolated instance [$SafeName] via ${LaunchModeTag}: $($Psi.FileName) $($Psi.Arguments)"

    $Proc = [System.Diagnostics.Process]::Start($Psi)
    if ($null -eq $Proc) {
        throw "Process.Start returned null for profile [$SafeName]."
    }

    $LauncherPid = $Proc.Id
    $LauncherExitCode = $null
    try {
        if ($UseCustomLauncherExe -and $LauncherSpec.IsAntigravityLauncher) {
            if ($Proc.WaitForExit(5000)) {
                $LauncherExitCode = $Proc.ExitCode
            }
        }
    } finally {
        $Proc.Dispose()
    }

    if ($null -ne $LauncherExitCode -and $LauncherExitCode -ne 0) {
        throw "Proxy launcher exited with code $LauncherExitCode while starting profile [$SafeName]."
    }

    # Confirm the real Antigravity process appears for this profile
    $SpawnedProc = $null
    $WaitDeadline = (Get-Date).AddSeconds(6)
    do {
        $SpawnedProc = Get-ProfileMainProcess -UserDataDir $UserDataDir -ExtraExeName $ExeLeaf
        if ($null -ne $SpawnedProc) { break }
        Start-Sleep -Milliseconds 250
    } while ((Get-Date) -lt $WaitDeadline)

    if ($null -ne $SpawnedProc) {
        Write-Log "Instance [$SafeName] verified running with Antigravity PID $($SpawnedProc.ProcessId) (launcher PID $LauncherPid)."
    } else {
        Write-Log "Instance [$SafeName] launched (launcher PID $LauncherPid); Antigravity process not yet visible within 6s." "WARN"
    }
}

function New-DesktopLauncherShortcut {
    param(
        [string]$ExePath,
        [hashtable]$BoundParams = @{},
        [switch]$Silent
    )

    $LauncherScript = Join-Path $script:ScriptDir "Launch-Antigravity-Multi.ps1"
    if (-not (Test-Path -LiteralPath $LauncherScript -PathType Leaf)) {
        throw "Launcher script not found at: $LauncherScript"
    }

    $DesktopDir = [Environment]::GetFolderPath("Desktop")
    $LnkPath = Join-Path $DesktopDir "$($script:ShortcutName).lnk"
    $PsExe = Join-Path $env:SystemRoot "System32\WindowsPowerShell\v1.0\powershell.exe"

    $ArgList = @(
        "-NoProfile",
        "-WindowStyle Hidden",
        "-ExecutionPolicy Bypass",
        "-File `"$LauncherScript`""
    )

    if ($BoundParams.ContainsKey("LaunchMode") -and (-not [string]::IsNullOrWhiteSpace($LaunchMode))) {
        $ArgList += "-LaunchMode `"$LaunchMode`""
    }
    if ($BoundParams.ContainsKey("SecondaryCount")) {
        $ArgList += "-SecondaryCount $SecondaryCount"
    }
    if ($BoundParams.ContainsKey("SecondaryProfiles")) {
        $JoinedProfiles = (Normalize-ProfileNames -RawNames $SecondaryProfiles) -join ","
        if (-not [string]::IsNullOrWhiteSpace($JoinedProfiles)) {
            $ArgList += "-SecondaryProfiles `"$JoinedProfiles`""
        }
    }
    if ($BoundParams.ContainsKey("ConfigPath") -and (-not [string]::IsNullOrWhiteSpace($ConfigPath))) {
        $ArgList += "-ConfigPath `"$ConfigPath`""
    }
    if ($BoundParams.ContainsKey("ProfilesRoot") -and (-not [string]::IsNullOrWhiteSpace($ProfilesRoot))) {
        $ArgList += "-ProfilesRoot `"$ProfilesRoot`""
    }
    if ($BoundParams.ContainsKey("CustomProxyLauncherPath") -and (-not [string]::IsNullOrWhiteSpace($CustomProxyLauncherPath))) {
        $ArgList += "-CustomProxyLauncherPath `"$CustomProxyLauncherPath`""
    }
    if ($BoundParams.ContainsKey("CustomExePath") -and (-not [string]::IsNullOrWhiteSpace($CustomExePath))) {
        $ArgList += "-CustomExePath `"$CustomExePath`""
    }
    if ($BoundParams.ContainsKey("ExpectedProxyPort") -and $ExpectedProxyPort -gt 0) {
        $ArgList += "-ExpectedProxyPort $ExpectedProxyPort"
    }
    if ($BoundParams.ContainsKey("SkipPrimary") -and $SkipPrimary) { $ArgList += "-SkipPrimary" }
    if ($BoundParams.ContainsKey("NoCredentialBypass") -and $NoCredentialBypass) { $ArgList += "-NoCredentialBypass" }
    if ($BoundParams.ContainsKey("SkipProxyPortCheck") -and $SkipProxyPortCheck) { $ArgList += "-SkipProxyPortCheck" }
    if ($BoundParams.ContainsKey("SkipRegionUnlock") -and $SkipRegionUnlock) { $ArgList += "-SkipRegionUnlock" }

    $Wsh = $null
    $Shortcut = $null
    try {
        $Wsh = New-Object -ComObject WScript.Shell
        $Shortcut = $Wsh.CreateShortcut($LnkPath)
        $Shortcut.TargetPath = $PsExe
        $Shortcut.Arguments = ($ArgList -join " ")
        $Shortcut.WorkingDirectory = $script:RepoRoot
        $Shortcut.Description = "Launch Antigravity Multi-Instance (agy-win-tools)"
        if (-not [string]::IsNullOrWhiteSpace($ExePath) -and (Test-Path -LiteralPath $ExePath)) {
            $Shortcut.IconLocation = "$ExePath,0"
        }
        $Shortcut.Save()
    } finally {
        if ($null -ne $Shortcut) { [void][System.Runtime.InteropServices.Marshal]::ReleaseComObject($Shortcut) }
        if ($null -ne $Wsh) { [void][System.Runtime.InteropServices.Marshal]::ReleaseComObject($Wsh) }
    }

    Write-Log "Desktop launcher shortcut created at: $LnkPath"
    if (-not $Silent) {
        [void](Show-TopMostDialog -Message "Desktop shortcut created successfully:`n$LnkPath`n`nDouble-click it anytime to launch instances based on:`nconfig\antigravity-multi.json" -Icon "Information")
    }
    return $LnkPath
}

function New-DesktopSettingsShortcut {
    param(
        [string]$ExePath = "",
        [switch]$Silent
    )

    $SettingsScript = Join-Path $script:ScriptDir "SettingsServer.ps1"
    if (-not (Test-Path -LiteralPath $SettingsScript -PathType Leaf)) {
        throw "SettingsServer.ps1 not found at: $SettingsScript"
    }

    $DesktopDir = [Environment]::GetFolderPath("Desktop")
    $LnkPath = Join-Path $DesktopDir "$($script:SettingsShortcutName).lnk"
    $PsExe = Join-Path $env:SystemRoot "System32\WindowsPowerShell\v1.0\powershell.exe"
    $ArgStr = "-STA -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$SettingsScript`""

    $Wsh = $null
    $Shortcut = $null
    try {
        $Wsh = New-Object -ComObject WScript.Shell
        $Shortcut = $Wsh.CreateShortcut($LnkPath)
        $Shortcut.TargetPath = $PsExe
        $Shortcut.Arguments = $ArgStr
        $Shortcut.WorkingDirectory = $script:RepoRoot
        $Shortcut.Description = "Open Antigravity Win Tools Visual Settings"
        if (-not [string]::IsNullOrWhiteSpace($ExePath) -and (Test-Path -LiteralPath $ExePath)) {
            $Shortcut.IconLocation = "$ExePath,0"
        } else {
            $Shortcut.IconLocation = "$env:SystemRoot\System32\shell32.dll,316"
        }
        $Shortcut.Save()
    } finally {
        if ($null -ne $Shortcut) { [void][System.Runtime.InteropServices.Marshal]::ReleaseComObject($Shortcut) }
        if ($null -ne $Wsh) { [void][System.Runtime.InteropServices.Marshal]::ReleaseComObject($Wsh) }
    }

    Write-Log "Desktop settings shortcut created at: $LnkPath"
    if (-not $Silent) {
        [void](Show-TopMostDialog -Message "Settings shortcut created successfully:`n$LnkPath" -Icon "Information")
    }
    return $LnkPath
}

#endregion

#region Main Execution (skipped when dot-sourced)

if ($MyInvocation.InvocationName -ne ".") {
    $MutexName = "Local\AntigravityWinToolsLauncher_v3"
    $Mutex = $null
    $HasMutex = $false

    try {
        $Mutex = New-Object System.Threading.Mutex($false, $MutexName)
        try {
            $HasMutex = $Mutex.WaitOne(0, $false)
        } catch [System.Threading.AbandonedMutexException] {
            $HasMutex = $true
        }

        if (-not $HasMutex) {
            Write-Log "Another launcher instance is already executing. Exiting to prevent duplicate launch." "WARN"
            exit 0
        }

        $Config = Load-LauncherConfig -OverrideConfigPath $ConfigPath -BaseDir $script:RepoRoot

        $EffectiveProfilesRoot = if ($PSBoundParameters.ContainsKey("ProfilesRoot") -and (-not [string]::IsNullOrWhiteSpace($ProfilesRoot))) {
            $ProfilesRoot
        } elseif (-not [string]::IsNullOrWhiteSpace($Config.ProfilesRoot)) {
            $Config.ProfilesRoot
        } else {
            $script:DefaultProfilesRoot
        }
        if (-not (Test-Path -LiteralPath $EffectiveProfilesRoot)) {
            New-Item -ItemType Directory -Force -Path $EffectiveProfilesRoot | Out-Null
        }
        $script:LogFile = Join-Path $EffectiveProfilesRoot "launcher.log"

        $EffectiveLaunchMode = if ($PSBoundParameters.ContainsKey("LaunchMode") -and (-not [string]::IsNullOrWhiteSpace($LaunchMode))) {
            $LaunchMode.ToLowerInvariant()
        } else {
            $Config.LaunchMode
        }

        $EffectiveProxyLauncherOverride = if ($PSBoundParameters.ContainsKey("CustomProxyLauncherPath")) { $CustomProxyLauncherPath } else { $Config.CustomProxyLauncherPath }
        $EffectiveExeOverride = if ($PSBoundParameters.ContainsKey("CustomExePath")) { $CustomExePath } else { $Config.CustomExePath }
        $EffectiveProxyPort = if ($PSBoundParameters.ContainsKey("ExpectedProxyPort")) { $ExpectedProxyPort } else { $Config.ExpectedProxyPort }
        $EffectiveSkipPrimary = if ($PSBoundParameters.ContainsKey("SkipPrimary")) { [bool]$SkipPrimary } else { -not $Config.LaunchPrimary }
        $EffectiveNoCredBypass = if ($PSBoundParameters.ContainsKey("NoCredentialBypass")) { [bool]$NoCredentialBypass } else { $Config.NoCredentialBypass }
        $EffectiveSkipPortCheck = if ($PSBoundParameters.ContainsKey("SkipProxyPortCheck")) { [bool]$SkipProxyPortCheck } else { $Config.SkipProxyPortCheck }
        $EffectiveSkipRegionUnlock = if ($PSBoundParameters.ContainsKey("SkipRegionUnlock")) { [bool]$SkipRegionUnlock } else { -not $Config.AutoRegionUnlock }

        $BaseProfiles = if ($PSBoundParameters.ContainsKey("SecondaryProfiles")) {
            Normalize-ProfileNames -RawNames $SecondaryProfiles
        } else {
            $Config.SecondaryProfiles
        }

        $DesiredCount = if ($PSBoundParameters.ContainsKey("SecondaryCount")) {
            if ($SecondaryCount -lt 0) { $null } else { $SecondaryCount }
        } elseif ($PSBoundParameters.ContainsKey("SecondaryProfiles")) {
            $null
        } else {
            $Config.SecondaryCount
        }

        $TargetProfiles = Resolve-TargetProfiles `
            -BaseProfiles $BaseProfiles `
            -DesiredCount $DesiredCount `
            -Prefix $Config.ProfilePrefix `
            -StartIndex $Config.ProfileStartIndex

        Write-Log "========== Antigravity Win Tools Launcher v3.0 Invoked =========="
        Write-Log "Config: $($Config.ConfigFilePath) | Mode=$EffectiveLaunchMode | LaunchPrimary=$(-not $EffectiveSkipPrimary) | SecondaryCount=$($TargetProfiles.Count) | Profiles=[$($TargetProfiles -join ', ')]"

        $ProxyLauncher = if ($EffectiveLaunchMode -ne "standard") {
            Find-ProxyLauncher -OverridePath $EffectiveProxyLauncherOverride
        } else {
            $null
        }
        $LauncherSpec = Resolve-LauncherSpec -LauncherPath $ProxyLauncher
        $ExePath = Find-AntigravityExe -OverridePath $EffectiveExeOverride -LauncherSpec $LauncherSpec

        if ([string]::IsNullOrWhiteSpace($ExePath)) {
            if ($null -ne $LauncherSpec -and $LauncherSpec.IsValidTarget -and $LauncherSpec.TargetPath -match "(?i)\.exe$") {
                $ExePath = $LauncherSpec.TargetPath
            }
        }

        if ($CreateSettingsShortcut) {
            [void](New-DesktopSettingsShortcut -ExePath $ExePath)
            exit 0
        }

        if ([string]::IsNullOrWhiteSpace($ExePath)) {
            $ErrMsg = "Could not locate Antigravity executable.`nPlease configure the application path via Open-Settings.bat or customExePath in:`n$($Config.ConfigFilePath)"
            Write-Log $ErrMsg "ERROR"
            [void](Show-TopMostDialog -Message $ErrMsg -Icon "Error")
            exit 1
        }

        $ExeDir = Split-Path -Parent $ExePath
        $ExeLeaf = Split-Path -Leaf $ExePath
        Write-Log "Resolved Antigravity Exe: $ExePath"
        if ($null -ne $LauncherSpec) {
            Write-Log "Resolved Proxy/Custom Launcher: $($LauncherSpec.EntryPath) -> $($LauncherSpec.TargetPath) (WorkingDir: $($LauncherSpec.WorkingDirectory), NativeLauncher: $($LauncherSpec.IsAntigravityLauncher))"
        } else {
            Write-Log "Resolved Proxy Launcher: None (Mode=$EffectiveLaunchMode)"
        }

        if ($CreateShortcut) {
            [void](New-DesktopLauncherShortcut -ExePath $ExePath -BoundParams $PSBoundParameters)
            exit 0
        }

        # Determine whether proxy workflow & Fail-Closed guards are active
        $UseProxyWorkflow = ($EffectiveLaunchMode -eq "proxy") -or ($EffectiveLaunchMode -eq "auto" -and $null -ne $LauncherSpec -and $LauncherSpec.IsValidTarget)

        # Safety guard against accidental huge count in config
        if ($TargetProfiles.Count -gt $script:MaxSafeSecondaryWithoutPrompt) {
            $CountConfirm = Show-TopMostDialog `
                -Message "You are about to launch $($TargetProfiles.Count) secondary Antigravity instances:`n$($TargetProfiles -join ', ')`n`nThis may consume substantial memory and CPU. Continue?" `
                -Icon "Warning" `
                -Buttons "YesNo"
            if ($CountConfirm -ne [System.Windows.Forms.DialogResult]::Yes) {
                Write-Log "User aborted launch due to high secondary instance count ($($TargetProfiles.Count))." "WARN"
                exit 0
            }
        }

        if ($EffectiveSkipPrimary -and $TargetProfiles.Count -eq 0) {
            Write-Log "Both LaunchPrimary=false and SecondaryCount=0; nothing to launch." "INFO"
            exit 0
        }

        # Pre-flight 1: Require valid Proxy Launcher when in strict 'proxy' mode (Fail-Closed)
        if ($EffectiveLaunchMode -eq "proxy" -and ($null -eq $LauncherSpec -or (-not $LauncherSpec.IsValidTarget))) {
            $ExpectedStartMenuLnk = Get-PreferredStartMenuProxyPath
            Write-Log "Proxy launcher shortcut or target missing in strict proxy mode. Expected: $ExpectedStartMenuLnk" "WARN"
            $LauncherAnswer = Show-TopMostDialog `
                -Message "Proxy launcher was not found or its target is invalid.`nConfigure it in Open-Settings.bat or switch Launch Mode to Standard.`n`nLaunching without the proxy launcher risks missing proxy injection and IP leaks.`nContinue anyway?" `
                -Icon "Warning" `
                -Buttons "YesNo"
            if ($LauncherAnswer -ne [System.Windows.Forms.DialogResult]::Yes) {
                Write-Log "User aborted launch due to missing/invalid proxy launcher." "WARN"
                exit 0
            }
        }

        # Pre-flight 2: Verify local proxy client port is reachable (when proxy workflow is active or explicit port set)
        if ((-not $EffectiveSkipPortCheck) -and ($UseProxyWorkflow -or $EffectiveProxyPort -gt 0)) {
            $ProxyCfg = Get-ProxyConfigInfo -ExeDir $ExeDir -LauncherSpec $LauncherSpec -OverridePort $EffectiveProxyPort
            if ($null -ne $ProxyCfg -and $ProxyCfg.Port -gt 0) {
                if (Test-LocalTcpPort -TargetHost $ProxyCfg.Host -Port $ProxyCfg.Port) {
                    Write-Log "Verified proxy endpoint $($ProxyCfg.Type)://$($ProxyCfg.Host):$($ProxyCfg.Port) is reachable (from $($ProxyCfg.Source))."
                } else {
                    Write-Log "Configured proxy endpoint $($ProxyCfg.Type)://$($ProxyCfg.Host):$($ProxyCfg.Port) is NOT reachable (from $($ProxyCfg.Source))!" "WARN"
                    $PortAnswer = Show-TopMostDialog `
                        -Message "Local proxy $($ProxyCfg.Type)://$($ProxyCfg.Host):$($ProxyCfg.Port) is NOT listening.`nPlease start your proxy client first.`n`nDo you still want to launch Antigravity anyway?" `
                        -Icon "Warning" `
                        -Buttons "YesNo"
                    if ($PortAnswer -ne [System.Windows.Forms.DialogResult]::Yes) {
                        Write-Log "User aborted launch because local proxy port was offline." "WARN"
                        exit 0
                    }
                }
            } else {
                Write-Log "No proxy port found in config files; skipping TCP port check." "INFO"
            }
        }

        # Pre-flight 3: Auto-heal region unlock on language_server.exe (x86-64 PE)
        if (-not $EffectiveSkipRegionUnlock) {
            $RegionUnlockScript = Join-Path $script:ScriptDir "RegionUnlock.ps1"
            if (Test-Path -LiteralPath $RegionUnlockScript -PathType Leaf) {
                try {
                    . $RegionUnlockScript
                    $UnlockRes = Invoke-AntigravityRegionUnlock -TargetPath $ExeDir
                    Write-Log "RegionUnlock [$($UnlockRes.Status)] $($UnlockRes.Path): $($UnlockRes.Message)"
                    if ($UnlockRes.Status -eq "PatternMismatch" -or $UnlockRes.Status -eq "VerifyFailed") {
                        $UnlockAnswer = Show-TopMostDialog `
                            -Message "Region unlock could not safely patch language_server.exe:`n$($UnlockRes.Message)`n`nContinue launching Antigravity anyway?" `
                            -Icon "Warning" `
                            -Buttons "YesNo"
                        if ($UnlockAnswer -ne [System.Windows.Forms.DialogResult]::Yes) {
                            Write-Log "User aborted launch after region unlock warning." "WARN"
                            exit 0
                        }
                    } elseif ($UnlockRes.Status -eq "SkippedInUse") {
                        $InUseAnswer = Show-TopMostDialog `
                            -Message "WARNING: language_server.exe is NOT region-unlocked yet (for example after an update), and is currently locked by a running Antigravity process.`n`nClose all Antigravity windows and re-run this script to auto-unlock.`nContinue launching anyway?" `
                            -Icon "Warning" `
                            -Buttons "YesNo"
                        if ($InUseAnswer -ne [System.Windows.Forms.DialogResult]::Yes) {
                            Write-Log "User aborted launch so locked language_server.exe can be closed and unlocked." "WARN"
                            exit 0
                        }
                    }
                } catch {
                    Write-Log "RegionUnlock unexpected error: $($_.Exception.Message)" "WARN"
                }
            } else {
                Write-Log "RegionUnlock.ps1 not found in $($script:ScriptDir); skipping region unlock." "WARN"
            }
        }

        # Step 1: Launch Primary Window
        if (-not $EffectiveSkipPrimary) {
            $PrimaryRunning = Test-PrimaryInstanceRunning -ExtraExeName $ExeLeaf
            $ExistingDll = Find-ProxyDllInDir -ExeDir $ExeDir

            if ($PrimaryRunning -and ((-not $UseProxyWorkflow) -or $ExistingDll -or ($null -ne $LauncherSpec -and (-not $LauncherSpec.IsAntigravityLauncher)))) {
                Write-Log "Primary window is already running. Skipping duplicate primary launch."
            } elseif ($PrimaryRunning -and $UseProxyWorkflow -and (-not $ExistingDll)) {
                Write-Log "Primary window is running WITHOUT proxy DLL in $ExeDir!" "WARN"
                $NoDllPrimaryAnswer = Show-TopMostDialog `
                    -Message "WARNING: Primary Antigravity is already running, but NO proxy DLL (version.dll) exists in:`n$ExeDir`n`nYour primary window may be running unproxied (e.g. after an auto-update).`nClose Antigravity and re-run this script to auto-restore proxy.`n`nContinue launching secondary profiles anyway?" `
                    -Icon "Warning" `
                    -Buttons "YesNo"
                if ($NoDllPrimaryAnswer -ne [System.Windows.Forms.DialogResult]::Yes) {
                    Write-Log "User aborted launch so Primary can be restarted with proxy." "WARN"
                    exit 0
                }
            } elseif ($UseProxyWorkflow -and $null -ne $LauncherSpec -and $LauncherSpec.IsValidTarget) {
                Write-Log "Starting Primary Window via proxy/custom launcher: $($LauncherSpec.EntryPath)"
                if (-not [string]::IsNullOrWhiteSpace($LauncherSpec.ShortcutPath)) {
                    Start-Process -FilePath $LauncherSpec.ShortcutPath
                } else {
                    $PrimaryStartParams = @{
                        FilePath         = $LauncherSpec.TargetPath
                        WorkingDirectory = $LauncherSpec.WorkingDirectory
                    }
                    if (-not [string]::IsNullOrWhiteSpace($LauncherSpec.Arguments)) {
                        $PrimaryStartParams["ArgumentList"] = $LauncherSpec.Arguments
                    }
                    Start-Process @PrimaryStartParams
                }

                $Deadline = (Get-Date).AddSeconds(12)
                do {
                    Start-Sleep -Milliseconds 400
                    $ExistingDll = Find-ProxyDllInDir -ExeDir $ExeDir
                    $PrimaryRunning = Test-PrimaryInstanceRunning -ExtraExeName $ExeLeaf
                } while (((-not $PrimaryRunning) -or ($LauncherSpec.IsAntigravityLauncher -and (-not $ExistingDll))) -and ((Get-Date) -lt $Deadline))

                if ($PrimaryRunning) {
                    Start-Sleep -Milliseconds 1200
                }
            } else {
                Write-Log "Starting Primary Window directly: $ExePath"
                Start-Process -FilePath $ExePath -WorkingDirectory $ExeDir
                Start-Sleep -Seconds 2
            }
        }

        if ($TargetProfiles.Count -eq 0) {
            Write-Log "SecondaryCount is 0; skipping secondary instance launches. Done."
            exit 0
        }

        # Step 2: Fail-Closed Proxy DLL Guard before launching secondary instances (only in proxy workflow)
        $FinalDll = Find-ProxyDllInDir -ExeDir $ExeDir
        $WillAutoHealDll = ($null -ne $LauncherSpec -and $LauncherSpec.IsAntigravityLauncher -and (
            (Test-Path -LiteralPath (Join-Path $LauncherSpec.ProxyRootDir "ide\version.dll") -PathType Leaf) -or
            (Test-Path -LiteralPath (Join-Path $LauncherSpec.ProxyRootDir "Patch\version.dll") -PathType Leaf) -or
            (Test-Path -LiteralPath (Join-Path $LauncherSpec.ProxyRootDir "version.dll") -PathType Leaf)
        ))

        if ($UseProxyWorkflow) {
            $IsNonDllCustomLauncher = ($null -ne $LauncherSpec -and $LauncherSpec.IsValidTarget -and (-not $LauncherSpec.IsAntigravityLauncher))
            if ($FinalDll) {
                Write-Log "Fail-Closed Guard PASSED: proxy DLL verified ($FinalDll)."
            } elseif ($WillAutoHealDll) {
                Write-Log "Proxy DLL not yet in $ExeDir, but AntigravityLauncher.exe has patch payload ready for auto-healing." "INFO"
            } elseif ($IsNonDllCustomLauncher) {
                Write-Log "Using custom proxied launcher executable ($($LauncherSpec.TargetPath)); bypassing version.dll-specific guard." "INFO"
            } else {
                Write-Log "Fail-Closed Guard TRIGGERED: no proxy DLL detected in $ExeDir and no auto-heal payload found." "WARN"
                $SecAnswer = Show-TopMostDialog `
                    -Message "WARNING: No proxy DLL (version.dll / winmm.dll / etc.) was detected in:`n$ExeDir`n`nSecondary windows launched directly might bypass your proxy and expose your local IP.`nDo you still want to launch secondary windows?" `
                    -Icon "Warning" `
                    -Buttons "YesNo"
                if ($SecAnswer -ne [System.Windows.Forms.DialogResult]::Yes) {
                    Write-Log "User aborted secondary launches at Fail-Closed DLL Guard." "WARN"
                    exit 0
                }
            }
        }

        # Step 3: Launch Secondary Isolated Instances
        $LaunchedAnySecondary = $false
        foreach ($Profile in $TargetProfiles) {
            Start-IsolatedInstance `
                -ExePath $ExePath `
                -LauncherSpec $LauncherSpec `
                -ProfileName $Profile `
                -RootDir $EffectiveProfilesRoot `
                -UseCredentialBypass (-not $EffectiveNoCredBypass) `
                -UseProxyLauncher:$UseProxyWorkflow
            $LaunchedAnySecondary = $true
            Start-Sleep -Milliseconds 600
        }

        if ($UseProxyWorkflow -and $LaunchedAnySecondary -and (-not $FinalDll) -and $WillAutoHealDll) {
            $PostHealDll = Find-ProxyDllInDir -ExeDir $ExeDir
            if ($PostHealDll) {
                Write-Log "Post-launch verification PASSED: AntigravityLauncher.exe auto-healed $PostHealDll."
            } else {
                Write-Log "Post-launch warning: proxy DLL was not found in $ExeDir after AntigravityLauncher.exe ran." "WARN"
            }
        }

        Write-Log "All requested instances processed cleanly."
    } catch {
        $FatalMsg = "Unexpected error occurred:`n$($_.Exception.Message)`n`nCheck log file:`n$($script:LogFile)"
        Write-Log $FatalMsg "ERROR"
        [void](Show-TopMostDialog -Message $FatalMsg -Icon "Error")
        exit 1
    } finally {
        if ($HasMutex -and $null -ne $Mutex) {
            try { $Mutex.ReleaseMutex() } catch {}
        }
        if ($null -ne $Mutex) {
            $Mutex.Dispose()
        }
    }
}

#endregion
