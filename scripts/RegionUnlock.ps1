<#
.SYNOPSIS
    Pure PowerShell x86-64 PE Region Unlock for Antigravity language_server.exe.
.DESCRIPTION
    Zero-dependency PowerShell port of the adaptive Go .gopclntab + x86-64
    authclient.ValidateAndOnboardAccount "free-tier" branch patcher
    (adapted from MIT-licensed cli117/antigravity-hakimi).

    Pure ASCII for 100% compatibility with Windows PowerShell 5.1 and PowerShell 7+.
#>

[CmdletBinding()]
param(
    [string]$BinaryPath = "",
    [switch]$DryRun,
    [switch]$Status,
    [switch]$Restore
)

function Get-BytesSha256Hex {
    param([byte[]]$Bytes)
    $Sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $Hash = $Sha.ComputeHash($Bytes)
        return ([System.BitConverter]::ToString($Hash) -replace "-", "").ToLowerInvariant()
    } finally {
        $Sha.Dispose()
    }
}

function Find-BytePattern {
    param(
        [byte[]]$Buffer,
        [byte[]]$Pattern,
        [int]$StartIndex,
        [int]$EndIndex
    )
    $PatLen = $Pattern.Length
    if ($PatLen -eq 0 -or $StartIndex -lt 0) { return -1 }
    $Limit = [Math]::Min($EndIndex, $Buffer.Length) - $PatLen
    if ($StartIndex -gt $Limit) { return -1 }

    $First = $Pattern[0]
    $Pos = $StartIndex
    while ($Pos -le $Limit) {
        $Hit = [System.Array]::IndexOf($Buffer, $First, $Pos, ($Limit - $Pos + 1))
        if ($Hit -lt 0) { return -1 }
        $Matched = $true
        for ($j = 1; $j -lt $PatLen; $j++) {
            if ($Buffer[$Hit + $j] -ne $Pattern[$j]) {
                $Matched = $false
                break
            }
        }
        if ($Matched) { return $Hit }
        $Pos = $Hit + 1
    }
    return -1
}

function Read-AsciiCString {
    param(
        [byte[]]$Buffer,
        [int]$Offset,
        [int]$MaxLen = 512
    )
    if ($Offset -lt 0 -or $Offset -ge $Buffer.Length) { return "" }
    $Limit = [Math]::Min($Buffer.Length, $Offset + $MaxLen)
    $End = $Offset
    while ($End -lt $Limit -and $Buffer[$End] -ne 0) {
        $End++
    }
    if ($End -le $Offset) { return "" }
    return [System.Text.Encoding]::UTF8.GetString($Buffer, $Offset, $End - $Offset)
}

function Get-PeTextSection {
    param([byte[]]$Buffer)
    if ($null -eq $Buffer -or $Buffer.Length -lt 64) {
        throw "Target file is too small to be a valid PE executable."
    }
    # Check "MZ"
    if ($Buffer[0] -ne 0x4D -or $Buffer[1] -ne 0x5A) {
        throw "Not a valid PE file (missing MZ header)."
    }
    $PeOffset = [System.BitConverter]::ToInt32($Buffer, 0x3C)
    if ($PeOffset -lt 0 -or $PeOffset + 24 -gt $Buffer.Length) {
        throw "Invalid PE header offset."
    }
    # Check "PE\0\0"
    if ($Buffer[$PeOffset] -ne 0x50 -or $Buffer[$PeOffset + 1] -ne 0x45 -or $Buffer[$PeOffset + 2] -ne 0x00 -or $Buffer[$PeOffset + 3] -ne 0x00) {
        throw "Invalid PE signature."
    }
    $Machine = [System.BitConverter]::ToUInt16($Buffer, $PeOffset + 4)
    if ($Machine -ne 0x8664) {
        throw ("Unsupported PE machine architecture: 0x{0:X4} (expected x86-64 0x8664)." -f $Machine)
    }
    $NumSections = [System.BitConverter]::ToUInt16($Buffer, $PeOffset + 6)
    $OptHeaderSize = [System.BitConverter]::ToUInt16($Buffer, $PeOffset + 20)
    $OptOffset = $PeOffset + 24
    if ($OptOffset + $OptHeaderSize -gt $Buffer.Length) {
        throw "PE optional header extends beyond file length."
    }
    $ImageBase = [System.BitConverter]::ToUInt64($Buffer, $OptOffset + 24)
    $SectionOffset = $OptOffset + $OptHeaderSize

    for ($s = 0; $s -lt $NumSections; $s++) {
        if ($SectionOffset + 40 -gt $Buffer.Length) { break }
        $NameBytes = New-Object byte[] 8
        [System.Array]::Copy($Buffer, $SectionOffset, $NameBytes, 0, 8)
        $SecName = ([System.Text.Encoding]::ASCII.GetString($NameBytes)).TrimEnd([char]0)
        if ($SecName -eq ".text") {
            $VirtualSize = [System.BitConverter]::ToUInt32($Buffer, $SectionOffset + 8)
            $VirtualAddr = [System.BitConverter]::ToUInt32($Buffer, $SectionOffset + 12)
            $RawPtr = [System.BitConverter]::ToUInt32($Buffer, $SectionOffset + 20)
            return [PSCustomObject]@{
                Format   = "PE"
                Arch     = "x86-64"
                TextVa   = [uint64]($ImageBase + [uint64]$VirtualAddr)
                TextOff  = [int]$RawPtr
                TextSize = [int]$VirtualSize
            }
        }
        $SectionOffset += 40
    }
    throw "PE .text section not found."
}

function Find-GoValidateOnboardFunction {
    param(
        [byte[]]$Buffer,
        [PSCustomObject]$Container
    )
    $TargetFunc = "authclient.ValidateAndOnboardAccount"
    # Go 1.20+ (0xFFFFFFF1) and Go 1.18+ (0xFFFFFFF0) with ptrSize=8, minLC=1 (x86-64)
    $Magics = @(
        [byte[]]@(0xF1, 0xFF, 0xFF, 0xFF, 0x00, 0x00, 0x01, 0x08),
        [byte[]]@(0xF0, 0xFF, 0xFF, 0xFF, 0x00, 0x00, 0x01, 0x08)
    )

    foreach ($MagicPat in $Magics) {
        $Pos = 0
        while ($Pos -lt $Buffer.Length) {
            $Base = Find-BytePattern -Buffer $Buffer -Pattern $MagicPat -StartIndex $Pos -EndIndex $Buffer.Length
            if ($Base -lt 0) { break }
            $Pos = $Base + 4
            if ($Base + 72 -gt $Buffer.Length) { continue }

            $NfuncU64 = [System.BitConverter]::ToUInt64($Buffer, $Base + 8)
            $FnOffU64 = [System.BitConverter]::ToUInt64($Buffer, $Base + 32)
            $PclnOffU64 = [System.BitConverter]::ToUInt64($Buffer, $Base + 64)

            if ($NfuncU64 -lt 1 -or $NfuncU64 -ge 5000000) { continue }
            if ($PclnOffU64 -le 0 -or $FnOffU64 -le 0) { continue }

            $Nfunc = [int]$NfuncU64
            $Ft = [long]$Base + [long]$PclnOffU64
            $Fnm = [long]$Base + [long]$FnOffU64
            if ($Ft + ($Nfunc + 1) * 8 -gt $Buffer.Length -or $Fnm -ge $Buffer.Length) { continue }

            $GoTva = $Container.TextVa
            $GoToff = $Container.TextOff

            # Pre-locate matching name offsets in the function name table to avoid decoding 200k+ strings
            $TargetPattern = [System.Text.Encoding]::ASCII.GetBytes($TargetFunc + "`0")
            $TargetNameOffsets = New-Object System.Collections.Generic.HashSet[int]
            $NameSearchEnd = if ([int]$Fnm -lt [int]$Ft) { [Math]::Min($Buffer.Length, [int]$Ft) } else { $Buffer.Length }
            $NamePos = [int]$Fnm
            while ($NamePos -lt $NameSearchEnd) {
                $NameHit = Find-BytePattern -Buffer $Buffer -Pattern $TargetPattern -StartIndex $NamePos -EndIndex $NameSearchEnd
                if ($NameHit -lt 0) { break }
                $IsBoundary = ($NameHit -eq [int]$Fnm) -or ($Buffer[$NameHit - 1] -eq 0x00) -or ($Buffer[$NameHit - 1] -eq 0x2F) -or ($Buffer[$NameHit - 1] -eq 0x2E)
                if ($IsBoundary) {
                    $CstrStart = $NameHit
                    while ($CstrStart -gt [int]$Fnm -and $Buffer[$CstrStart - 1] -ne 0x00) {
                        $CstrStart--
                    }
                    [void]$TargetNameOffsets.Add([int]($CstrStart - [int]$Fnm))
                }
                $NamePos = $NameHit + 1
            }

            if ($TargetNameOffsets.Count -gt 0) {
                for ($k = 0; $k -lt $Nfunc; $k++) {
                    $EntryPos = [int]($Ft + $k * 8)
                    $Fo = [System.BitConverter]::ToUInt32($Buffer, $EntryPos + 4)
                    $Frec = [long]$Ft + [long]$Fo
                    if ($Frec + 8 -gt $Buffer.Length) { continue }

                    $NameOff = [System.BitConverter]::ToInt32($Buffer, [int]$Frec + 4)
                    if ($TargetNameOffsets.Contains($NameOff)) {
                        $Eo = [System.BitConverter]::ToUInt32($Buffer, $EntryPos)
                        $NextEo = [System.BitConverter]::ToUInt32($Buffer, [int]($Ft + ($k + 1) * 8))
                        $Name = Read-AsciiCString -Buffer $Buffer -Offset ([int]($Fnm + $NameOff)) -MaxLen 512
                        $FnStart = [int]($GoToff + $Eo)
                        $FnEnd = [Math]::Min($Buffer.Length, [int]($GoToff + $NextEo))
                        if ($FnStart -lt 0 -or $FnStart -ge $FnEnd) {
                            throw "$TargetFunc resolved to invalid file range [$FnStart, $FnEnd)."
                        }
                        return [PSCustomObject]@{
                            Name        = $Name
                            TotalFuncs  = $Nfunc
                            EntryOff    = $Eo
                            NextEntry   = $NextEo
                            FnStart     = $FnStart
                            FnEnd       = $FnEnd
                            FnVa        = [uint64]($GoTva + [uint64]$Eo)
                        }
                    }
                }
            }

            throw "Go .gopclntab found ($Nfunc symbols), but $TargetFunc was not found."
        }
    }

    throw "Go .gopclntab not found in binary."
}

function Find-RegionUnlockSiteX64 {
    param(
        [byte[]]$Buffer,
        [int]$FnStart,
        [int]$FnEnd
    )
    $FreeTieBytes = [byte[]]@(0x66, 0x72, 0x65, 0x65, 0x2D, 0x74, 0x69, 0x65) # "free-tie"
    $Candidates = New-Object System.Collections.ArrayList
    $SeenJo = New-Object System.Collections.Generic.HashSet[int]

    $ScanEnd = $FnEnd - 24
    for ($p = $FnStart; $p -lt $ScanEnd; $p++) {
        $Clen = 0
        $B0 = $Buffer[$p]
        if (($B0 -eq 0x48 -or $B0 -eq 0x49) -and $Buffer[$p + 1] -eq 0x83 -and (($Buffer[$p + 2] -band 0xF8) -eq 0xF8) -and $Buffer[$p + 3] -eq 0x09) {
            $Clen = 4
        } elseif ($B0 -eq 0x83 -and (($Buffer[$p + 1] -band 0xF8) -eq 0xF8) -and $Buffer[$p + 2] -eq 0x09 -and (-not ($p -gt $FnStart -and ($Buffer[$p - 1] -eq 0x48 -or $Buffer[$p - 1] -eq 0x49)))) {
            $Clen = 3
        } else {
            continue
        }

        $Jo = $p + $Clen
        if ($SeenJo.Contains($Jo) -or ($Jo + 2 -gt $FnEnd)) { continue }

        $Jb0 = $Buffer[$Jo]
        $Jb1 = $Buffer[$Jo + 1]
        $Jlen = 0
        $State = ""
        $Target = 0
        [byte[]]$PatchBytes = $null

        if ($Jb0 -eq 0x0F -and $Jb1 -eq 0x85 -and ($Jo + 6 -le $FnEnd)) {
            $R32 = [System.BitConverter]::ToInt32($Buffer, $Jo + 2)
            $Jlen = 6
            $State = "unpatched"
            $Target = $Jo + 6 + $R32
            $PatchBytes = [byte[]]@(0x90, 0xE9, $Buffer[$Jo + 2], $Buffer[$Jo + 3], $Buffer[$Jo + 4], $Buffer[$Jo + 5])
        } elseif ($Jb0 -eq 0x90 -and $Jb1 -eq 0xE9 -and ($Jo + 6 -le $FnEnd)) {
            $R32 = [System.BitConverter]::ToInt32($Buffer, $Jo + 2)
            $Jlen = 6
            $State = "patched"
            $Target = $Jo + 6 + $R32
            $PatchBytes = [byte[]]@($Buffer[$Jo], $Buffer[$Jo + 1], $Buffer[$Jo + 2], $Buffer[$Jo + 3], $Buffer[$Jo + 4], $Buffer[$Jo + 5])
        } elseif ($Jb0 -eq 0xE9 -and ($Jo + 6 -le $FnEnd) -and $Buffer[$Jo + 5] -eq 0x90) {
            $R32 = [System.BitConverter]::ToInt32($Buffer, $Jo + 1)
            $Jlen = 6
            $State = "patched"
            $Target = $Jo + 5 + $R32
            $PatchBytes = [byte[]]@($Buffer[$Jo], $Buffer[$Jo + 1], $Buffer[$Jo + 2], $Buffer[$Jo + 3], $Buffer[$Jo + 4], $Buffer[$Jo + 5])
        } elseif ($Jb0 -eq 0x75) {
            $SignedR8 = if ($Buffer[$Jo + 1] -ge 128) { [int]$Buffer[$Jo + 1] - 256 } else { [int]$Buffer[$Jo + 1] }
            $Jlen = 2
            $State = "unpatched"
            $Target = $Jo + 2 + $SignedR8
            $PatchBytes = [byte[]]@(0xEB, $Buffer[$Jo + 1])
        } elseif ($Jb0 -eq 0xEB) {
            $SignedR8 = if ($Buffer[$Jo + 1] -ge 128) { [int]$Buffer[$Jo + 1] - 256 } else { [int]$Buffer[$Jo + 1] }
            $Jlen = 2
            $State = "patched"
            $Target = $Jo + 2 + $SignedR8
            $PatchBytes = [byte[]]@($Buffer[$Jo], $Buffer[$Jo + 1])
        } else {
            continue
        }

        $FreeIdx = Find-BytePattern -Buffer $Buffer -Pattern $FreeTieBytes -StartIndex ($Jo + $Jlen) -EndIndex ([Math]::Min($FnEnd, $Jo + $Jlen + 24))
        if ($FreeIdx -lt 0) { continue }

        $TailEnd = -1
        $LoopTop = -1
        $QEnd = [Math]::Min($FnEnd - 6, $FreeIdx + 0x30)
        for ($q = $FreeIdx + 8; $q -lt $QEnd; $q++) {
            $Nq = -1
            if ($Buffer[$q] -eq 0x80 -and (($Buffer[$q + 1] -band 0xF8) -eq 0x78) -and $Buffer[$q + 2] -eq 0x08 -and $Buffer[$q + 3] -eq 0x72) {
                $Nq = $q + 4
            } elseif ($Buffer[$q] -eq 0x80 -and $Buffer[$q + 1] -eq 0x7C -and $Buffer[$q + 3] -eq 0x08 -and $Buffer[$q + 4] -eq 0x72) {
                $Nq = $q + 5
            }
            if ($Nq -lt 0 -or ($Nq + 2 -gt $FnEnd)) { continue }

            $Tt = -1
            $Te = -1
            if ($Buffer[$Nq] -eq 0x0F -and $Buffer[$Nq + 1] -eq 0x85 -and ($Nq + 6 -le $FnEnd)) {
                $Tt = $Nq + 6 + [System.BitConverter]::ToInt32($Buffer, $Nq + 2)
                $Te = $Nq + 6
            } elseif ($Buffer[$Nq] -eq 0x75) {
                $SignedNr8 = if ($Buffer[$Nq + 1] -ge 128) { [int]$Buffer[$Nq + 1] - 256 } else { [int]$Buffer[$Nq + 1] }
                $Tt = $Nq + 2 + $SignedNr8
                $Te = $Nq + 2
            }

            if ($Tt -ge $FnStart -and $Tt -lt $p) {
                $LoopTop = $Tt
                $TailEnd = $Te
                break
            }
        }
        if ($TailEnd -lt 0) { continue }

        $Exits = New-Object System.Collections.ArrayList
        $REnd = [Math]::Min($p, $LoopTop + 0x48) - 2
        for ($r = $LoopTop; $r -lt $REnd; $r++) {
            $Dest = $null
            if ($Buffer[$r] -eq 0x0F -and $Buffer[$r + 1] -ge 0x80 -and $Buffer[$r + 1] -le 0x8F -and ($r + 6 -le $FnEnd)) {
                $Dest = $r + 6 + [System.BitConverter]::ToInt32($Buffer, $r + 2)
            } elseif ($Buffer[$r] -ge 0x70 -and $Buffer[$r] -le 0x7F) {
                $SignedRr8 = if ($Buffer[$r + 1] -ge 128) { [int]$Buffer[$r + 1] - 256 } else { [int]$Buffer[$r + 1] }
                $Dest = $r + 2 + $SignedRr8
            }
            if ($null -ne $Dest -and $Dest -ge $TailEnd -and $Dest -lt $FnEnd) {
                [void]$Exits.Add($Dest)
            }
        }
        if ($Exits.Count -eq 0) { continue }

        $ImmBrk = $null
        if (($TailEnd + 2 -le $FnEnd) -and $Buffer[$TailEnd] -eq 0xEB) {
            $SignedBrk8 = if ($Buffer[$TailEnd + 1] -ge 128) { [int]$Buffer[$TailEnd + 1] - 256 } else { [int]$Buffer[$TailEnd + 1] }
            $ImmBrk = $TailEnd + 2 + $SignedBrk8
        } elseif (($TailEnd + 5 -le $FnEnd) -and $Buffer[$TailEnd] -eq 0xE9) {
            $ImmBrk = $TailEnd + 5 + [System.BitConverter]::ToInt32($Buffer, $TailEnd + 1)
        }

        $IsBrk = ($null -ne $ImmBrk) -and ($Exits.Contains($ImmBrk))
        $HasExitPastTail = $false
        foreach ($Ex in $Exits) {
            if ($Ex -gt ($TailEnd + 0x10)) {
                $HasExitPastTail = $true
                break
            }
        }
        $HasBody = (-not $IsBrk) -and ($Target -eq $LoopTop) -and $HasExitPastTail

        [void]$SeenJo.Add($Jo)
        [void]$Candidates.Add([PSCustomObject]@{
            Offset     = $Jo
            State      = $State
            PatchBytes = $PatchBytes
            HasBody    = $HasBody
            IsBrk      = $IsBrk
        })
    }

    $Ineligible = @($Candidates | Where-Object { $_.HasBody })
    $Allowed = @($Candidates | Where-Object { $_.IsBrk -and (-not $_.HasBody) })
    if ($Ineligible.Count -ne 1) { return $null }
    foreach ($Alw in $Allowed) {
        if ($Alw.State -ne "unpatched") { return $null }
    }
    return $Ineligible[0]
}

function Test-FileWriteLocked {
    param([string]$Path)
    try {
        $Fs = [System.IO.File]::Open($Path, [System.IO.FileMode]::Open, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None)
        $Fs.Dispose()
        return $false
    } catch {
        return $true
    }
}

function Resolve-LanguageServerExePath {
    param([string]$HintPath)
    if ([string]::IsNullOrWhiteSpace($HintPath)) { return "" }
    if (Test-Path -LiteralPath $HintPath -PathType Leaf) {
        $LeafName = Split-Path -Leaf $HintPath
        if ($LeafName -ieq "language_server.exe" -or $LeafName -ieq "language_server_windows_x64.exe" -or $LeafName -ieq "agy.exe") {
            return $HintPath
        }
        $HintDir = Split-Path -Parent $HintPath
        return (Resolve-LanguageServerExePath -HintPath $HintDir)
    }
    if (Test-Path -LiteralPath $HintPath -PathType Container) {
        $Candidates = @(
            (Join-Path $HintPath "resources\bin\language_server.exe"),
            (Join-Path $HintPath "resources\app\extensions\antigravity\bin\language_server_windows_x64.exe"),
            (Join-Path $HintPath "resources\app\extensions\antigravity\bin\language_server.exe")
        )
        foreach ($Cand in $Candidates) {
            if (Test-Path -LiteralPath $Cand -PathType Leaf) {
                return $Cand
            }
        }
    }
    return ""
}

function Invoke-AntigravityRegionUnlock {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$TargetPath,
        [switch]$DryRunMode,
        [switch]$RestoreMode
    )

    $Resolved = Resolve-LanguageServerExePath -HintPath $TargetPath
    if ([string]::IsNullOrWhiteSpace($Resolved) -or (-not (Test-Path -LiteralPath $Resolved -PathType Leaf))) {
        return [PSCustomObject]@{
            Status    = "NotFound"
            Path      = $TargetPath
            HasBackup = $false
            Message   = "Target language_server.exe not found."
        }
    }

    $BackupPath = "$Resolved.hakimi.bak"
    $HasBackup = Test-Path -LiteralPath $BackupPath -PathType Leaf

    if ($RestoreMode) {
        if (-not $HasBackup) {
            return [PSCustomObject]@{
                Status    = "NoBackup"
                Path      = $Resolved
                HasBackup = $false
                Message   = "Backup file does not exist: $BackupPath"
            }
        }
        if (Test-FileWriteLocked -Path $Resolved) {
            return [PSCustomObject]@{
                Status    = "SkippedInUse"
                Path      = $Resolved
                HasBackup = $true
                Message   = "Target binary is currently locked by a running process."
            }
        }
        Copy-Item -LiteralPath $BackupPath -Destination $Resolved -Force
        return [PSCustomObject]@{
            Status    = "Restored"
            Path      = $Resolved
            HasBackup = $true
            Message   = "Restored original binary from $BackupPath"
        }
    }

    [byte[]]$Data = [System.IO.File]::ReadAllBytes($Resolved)
    $BeforeSha = Get-BytesSha256Hex -Bytes $Data
    $Container = Get-PeTextSection -Buffer $Data
    $Fn = Find-GoValidateOnboardFunction -Buffer $Data -Container $Container
    $Hit = Find-RegionUnlockSiteX64 -Buffer $Data -FnStart $Fn.FnStart -FnEnd $Fn.FnEnd

    if ($null -eq $Hit) {
        return [PSCustomObject]@{
            Status    = "PatternMismatch"
            Path      = $Resolved
            HasBackup = $HasBackup
            Message   = "$($Fn.Name) found at 0x$($Fn.FnStart.ToString('x')), but free-tier branch pattern could not be matched safely."
        }
    }

    if ($Hit.State -eq "patched") {
        return [PSCustomObject]@{
            Status    = "AlreadyPatched"
            Path      = $Resolved
            HasBackup = $HasBackup
            Offset    = $Hit.Offset
            Sha256    = $BeforeSha
            Message   = "Region unlock already active at file offset 0x$($Hit.Offset.ToString('x')) (sha256=$($BeforeSha.Substring(0, 12)))."
        }
    }

    $PatchHex = (($Hit.PatchBytes | ForEach-Object { $_.ToString("x2") }) -join " ")
    if ($DryRunMode) {
        $Clone = [byte[]]$Data.Clone()
        [System.Array]::Copy($Hit.PatchBytes, 0, $Clone, $Hit.Offset, $Hit.PatchBytes.Length)
        $Verify = Find-RegionUnlockSiteX64 -Buffer $Clone -FnStart $Fn.FnStart -FnEnd $Fn.FnEnd
        if ($null -eq $Verify -or $Verify.Offset -ne $Hit.Offset -or $Verify.State -ne "patched") {
            return [PSCustomObject]@{
                Status    = "VerifyFailed"
                Path      = $Resolved
                HasBackup = $HasBackup
                Message   = "In-memory dry-run verification failed."
            }
        }
        $AfterSha = Get-BytesSha256Hex -Bytes $Clone
        return [PSCustomObject]@{
            Status     = "DryRunReady"
            Path       = $Resolved
            HasBackup  = $HasBackup
            Offset     = $Hit.Offset
            PatchBytes = $PatchHex
            BeforeSha  = $BeforeSha
            AfterSha   = $AfterSha
            Message    = "Ready to unlock: offset 0x$($Hit.Offset.ToString('x')) ($PatchHex), sha256 $($BeforeSha.Substring(0, 12)) -> $($AfterSha.Substring(0, 12))"
        }
    }

    if (Test-FileWriteLocked -Path $Resolved) {
        return [PSCustomObject]@{
            Status    = "SkippedInUse"
            Path      = $Resolved
            HasBackup = $HasBackup
            Offset    = $Hit.Offset
            Message   = "Target binary is currently locked by a running Antigravity/language_server process; skipping patch."
        }
    }

    # Patch in-memory and verify before touching disk
    [System.Array]::Copy($Hit.PatchBytes, 0, $Data, $Hit.Offset, $Hit.PatchBytes.Length)
    $VerifyMem = Find-RegionUnlockSiteX64 -Buffer $Data -FnStart $Fn.FnStart -FnEnd $Fn.FnEnd
    if ($null -eq $VerifyMem -or $VerifyMem.Offset -ne $Hit.Offset -or $VerifyMem.State -ne "patched") {
        return [PSCustomObject]@{
            Status    = "VerifyFailed"
            Path      = $Resolved
            HasBackup = $HasBackup
            Message   = "In-memory verification failed after applying patch bytes."
        }
    }
    $AfterSha = Get-BytesSha256Hex -Bytes $Data

    # Backup fresh unpatched binary atomically (overwrites stale backup from older versions)
    $BackupTmp = "$BackupPath.tmp_$PID"
    Copy-Item -LiteralPath $Resolved -Destination $BackupTmp -Force
    Move-Item -LiteralPath $BackupTmp -Destination $BackupPath -Force

    $TmpPath = "$Resolved.hakimi_tmp_$PID"
    try {
        [System.IO.File]::WriteAllBytes($TmpPath, $Data)
        [byte[]]$DiskVerifyBytes = [System.IO.File]::ReadAllBytes($TmpPath)
        $DiskVerify = Find-RegionUnlockSiteX64 -Buffer $DiskVerifyBytes -FnStart $Fn.FnStart -FnEnd $Fn.FnEnd
        if ($null -eq $DiskVerify -or $DiskVerify.Offset -ne $Hit.Offset -or $DiskVerify.State -ne "patched") {
            throw "On-disk staging verification failed for $TmpPath."
        }
        try {
            [System.IO.File]::Replace($TmpPath, $Resolved, $null, $true)
        } catch {
            Move-Item -LiteralPath $TmpPath -Destination $Resolved -Force
        }
    } finally {
        if (Test-Path -LiteralPath $TmpPath -PathType Leaf) {
            Remove-Item -LiteralPath $TmpPath -Force -ErrorAction SilentlyContinue
        }
    }

    return [PSCustomObject]@{
        Status     = "Patched"
        Path       = $Resolved
        BackupPath = $BackupPath
        HasBackup  = $true
        Offset     = $Hit.Offset
        PatchBytes = $PatchHex
        BeforeSha  = $BeforeSha
        AfterSha   = $AfterSha
        Message    = "Patched free-tier branch at 0x$($Hit.Offset.ToString('x')) ($PatchHex), sha256 $($BeforeSha.Substring(0, 12)) -> $($AfterSha.Substring(0, 12))"
    }
}

# Direct CLI entrypoint when executed standalone
if ($MyInvocation.InvocationName -ne ".") {
    $Target = $BinaryPath
    if ([string]::IsNullOrWhiteSpace($Target)) {
        $CandidateDirs = @(
            (Join-Path $env:LOCALAPPDATA "Programs\Antigravity"),
            (Join-Path $env:LOCALAPPDATA "Programs\Antigravity IDE"),
            (Join-Path $env:ProgramFiles "Antigravity"),
            (Join-Path $env:ProgramFiles "Antigravity IDE")
        )
        foreach ($Dir in $CandidateDirs) {
            $Found = Resolve-LanguageServerExePath -HintPath $Dir
            if (-not [string]::IsNullOrWhiteSpace($Found)) {
                $Target = $Found
                break
            }
        }
    }

    if ([string]::IsNullOrWhiteSpace($Target)) {
        Write-Error "Could not auto-detect language_server.exe. Pass -BinaryPath <path>."
        exit 1
    }

    $Res = Invoke-AntigravityRegionUnlock -TargetPath $Target -DryRunMode:($DryRun -or $Status) -RestoreMode:$Restore
    Write-Output "[$($Res.Status)] $($Res.Path): $($Res.Message)"
    if ($Res.Status -eq "PatternMismatch" -or $Res.Status -eq "VerifyFailed" -or $Res.Status -eq "NotFound" -or $Res.Status -eq "NoBackup") {
        exit 1
    }
}
