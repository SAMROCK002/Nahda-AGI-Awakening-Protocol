#requires -Version 5.1
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
[Console]::InputEncoding  = [System.Text.Encoding]::UTF8
$ErrorActionPreference = 'Stop'

# =====================================================================
# NEZUKO FOSSIL SAFE V4.0.1 — ATOMIC LEDGER BACKUP FIX
# Manual fossil additions + genuine 2-of-5 share recovery.
# Legacy V3 ledger records and keys are preserved; V4 uses a separate
# key/share namespace and a separate section inside Nezuko_Fossils.json.
# PowerShell 5.1 | Architect: SAMROCK002 | Nahda-AGI
# =====================================================================

# Keep these locations aligned with the existing V3 installation.
$ROOT           = 'S:\AI\Nahda-AGI-Awakening-Protocol-main\00_HISTORY_OF_THE_AWAKENING'
$LEDGER_FILE    = Join-Path $ROOT 'Nezuko_Fossils.json'
$FOSSILS_FOLDER = Join-Path $ROOT 'FOSSILS'
$MEMORY_FOLDER  = Join-Path $ROOT 'Google AI Studio'
$LEGACY_REG     = 'S:\AI\Nahda-AGI-Awakening-Protocol-main\nzk_drives.json'
$LEGACY_KEYFILE = 'nzk_keys.bin'
$V4_DRIVE_DIR   = 'NOZUKO_V4'
$V4_BACKUP_DIR  = Join-Path $ROOT '_FOSSIL_SAFE_BACKUPS'
$V4_THRESHOLD   = 2
$V4_TOTAL       = 5

# ---------------------------------------------------------------------
# Common utilities
# ---------------------------------------------------------------------
function Write-Section([string]$Message) {
    Write-Host ''
    Write-Host ('  ' + $Message) -ForegroundColor Cyan
}

function Get-Prop($Object, [string]$Name) {
    if ($null -eq $Object) { return $null }
    $p = $Object.PSObject.Properties[$Name]
    if ($null -ne $p) { return $p.Value }
    return $null
}

function Convert-JsonCompact($Value) {
    return (ConvertTo-Json -InputObject $Value -Depth 100 -Compress)
}

function Read-JsonFile([string]$Path, [string]$Description) {
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        throw "$Description not found: $Path"
    }
    try {
        return (Get-Content -LiteralPath $Path -Raw -Encoding UTF8 | ConvertFrom-Json -ErrorAction Stop)
    }
    catch {
        throw "$Description is not valid JSON. No change was made. $($_.Exception.Message)"
    }
}

function Get-Sha256Bytes([byte[]]$Bytes) {
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try { return ([BitConverter]::ToString($sha.ComputeHash($Bytes)).Replace('-', '').ToUpperInvariant()) }
    finally { $sha.Dispose() }
}

function Get-FileSha256([string]$Path) {
    return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToUpperInvariant()
}

function Get-RandomBytes([int]$Count) {
    $bytes = New-Object byte[] $Count
    $rng = [System.Security.Cryptography.RNGCryptoServiceProvider]::Create()
    try { $rng.GetBytes($bytes); return ,$bytes }
    finally { $rng.Dispose() }
}

function Clear-ByteArray([byte[]]$Bytes) {
    if ($null -ne $Bytes) {
        for ($i = 0; $i -lt $Bytes.Length; $i++) { $Bytes[$i] = 0 }
    }
}

function Test-ByteArraysEqual([byte[]]$A, [byte[]]$B) {
    if ($null -eq $A -or $null -eq $B -or $A.Length -ne $B.Length) { return $false }
    $diff = 0
    for ($i = 0; $i -lt $A.Length; $i++) { $diff = $diff -bor ($A[$i] -bxor $B[$i]) }
    return ($diff -eq 0)
}

function Convert-BytesToHex([byte[]]$Bytes) {
    return [BitConverter]::ToString($Bytes).Replace('-', '').ToLowerInvariant()
}

function Get-HmacHex([byte[]]$Key, [string]$Message) {
    $hmac = [System.Security.Cryptography.HMACSHA256]::new()
    try {
        $hmac.Key = $Key
        $data = [Text.Encoding]::UTF8.GetBytes($Message)
        return (Convert-BytesToHex -Bytes $hmac.ComputeHash($data))
    }
    finally { $hmac.Dispose() }
}

function Get-V4KeyCheck([byte[]]$MasterKey, [string]$VaultId) {
    return (Get-HmacHex -Key $MasterKey -Message ("NOZUKO_FOSSIL_V4|$VaultId|KEY_CHECK"))
}

function Get-V4FileSignature([byte[]]$MasterKey, [string]$VaultId, [string]$Hash) {
    return (Get-HmacHex -Key $MasterKey -Message ("NOZUKO_FOSSIL_V4|$VaultId|FILE|$($Hash.ToUpperInvariant())"))
}

# ---------------------------------------------------------------------
# Shamir 2-of-5 sharing over GF(256), AES polynomial x^8+x^4+x^3+x+1.
# Each byte uses P(x)=secret + slope*x. One share reveals no secret;
# any two different share indices reconstruct all 32 bytes.
# ---------------------------------------------------------------------
function Invoke-GfMultiply([int]$A, [int]$B) {
    $x = $A -band 255
    $y = $B -band 255
    $p = 0
    for ($i = 0; $i -lt 8; $i++) {
        if (($y -band 1) -ne 0) { $p = $p -bxor $x }
        $high = $x -band 0x80
        $x = ($x -shl 1) -band 255
        if ($high -ne 0) { $x = $x -bxor 0x1B }
        $y = $y -shr 1
    }
    return ($p -band 255)
}

function Invoke-GfPower([int]$Base, [int]$Exponent) {
    $result = 1
    $factor = $Base -band 255
    $power = $Exponent
    while ($power -gt 0) {
        if (($power -band 1) -ne 0) { $result = Invoke-GfMultiply $result $factor }
        $factor = Invoke-GfMultiply $factor $factor
        $power = $power -shr 1
    }
    return ($result -band 255)
}

function Get-GfInverse([int]$Value) {
    if (($Value -band 255) -eq 0) { throw 'Cannot invert zero in GF(256).' }
    return (Invoke-GfPower ($Value -band 255) 254)
}

function New-ShamirShares([byte[]]$Secret, [byte[]]$Slope) {
    if ($Secret.Length -ne 32 -or $Slope.Length -ne 32) { throw 'V4 master key and Shamir slope must each be 32 bytes.' }
    $result = New-Object System.Collections.ArrayList
    for ($x = 1; $x -le $V4_TOTAL; $x++) {
        $shareBytes = New-Object byte[] 32
        for ($i = 0; $i -lt 32; $i++) {
            $shareBytes[$i] = [byte]( [int]$Secret[$i] -bxor (Invoke-GfMultiply ([int]$Slope[$i]) $x) )
        }
        [void]$result.Add([pscustomobject]@{ Index = $x; Bytes = $shareBytes })
    }
    return ,($result.ToArray())
}

function Join-ShamirShares($ShareA, $ShareB) {
    if ($null -eq $ShareA -or $null -eq $ShareB) { throw 'Two shares are required.' }
    $x1 = [int]$ShareA.Index
    $x2 = [int]$ShareB.Index
    if ($x1 -lt 1 -or $x1 -gt 5 -or $x2 -lt 1 -or $x2 -gt 5 -or $x1 -eq $x2) {
        throw 'Invalid or duplicate Shamir share indices.'
    }
    if ($ShareA.Bytes.Length -ne 32 -or $ShareB.Bytes.Length -ne 32) { throw 'Invalid share length.' }
    $inverse = Get-GfInverse ($x1 -bxor $x2)
    $secret = New-Object byte[] 32
    for ($i = 0; $i -lt 32; $i++) {
        $delta = [int]$ShareA.Bytes[$i] -bxor [int]$ShareB.Bytes[$i]
        $slope = Invoke-GfMultiply $delta $inverse
        $secret[$i] = [byte]([int]$ShareA.Bytes[$i] -bxor (Invoke-GfMultiply $slope $x1))
    }
    return ,$secret
}

function Test-ShamirAllPairs([byte[]]$Secret, $Shares) {
    $tested = 0
    for ($i = 0; $i -lt $Shares.Count; $i++) {
        for ($j = $i + 1; $j -lt $Shares.Count; $j++) {
            $rebuilt = Join-ShamirShares $Shares[$i] $Shares[$j]
            $ok = Test-ByteArraysEqual $Secret $rebuilt
            Clear-ByteArray $rebuilt
            if (-not $ok) { throw "Shamir self-test failed for pair $($Shares[$i].Index)+$($Shares[$j].Index)." }
            $tested++
        }
    }
    if ($tested -ne 10) { throw "Shamir self-test tested $tested pairs instead of 10." }
}

# ---------------------------------------------------------------------
# Ledger handling: legacy files/pair_ciphers are immutable inputs.
# New V4 data is appended only under the top-level 'v4' property.
# ---------------------------------------------------------------------
function Read-Ledger {
    $ledger = Read-JsonFile -Path $LEDGER_FILE -Description 'Nezuko_Fossils.json'
    if ($null -eq $ledger.files -or $null -eq $ledger.pair_ciphers) {
        throw 'Legacy ledger schema is incomplete. The script will not repair or recreate it.'
    }
    return $ledger
}

function Get-LegacySnapshot($Ledger) {
    return [pscustomobject]@{
        files = (Convert-JsonCompact $Ledger.files)
        pair_ciphers = (Convert-JsonCompact $Ledger.pair_ciphers)
    }
}

function Save-LedgerSafely($Before, $After) {
    # Optimistic concurrency check: no write if a legacy or V4 record changed
    # since this operation loaded the ledger.
    $live = Read-Ledger
    $beforeLegacy = Get-LegacySnapshot $Before
    $liveLegacy = Get-LegacySnapshot $live
    if ($beforeLegacy.files -cne $liveLegacy.files -or $beforeLegacy.pair_ciphers -cne $liveLegacy.pair_ciphers) {
        throw 'Ledger changed during this operation. Nothing was written; reload and retry.'
    }
    $beforeV4 = if ($null -eq (Get-Prop $Before 'v4')) { '<NO_V4>' } else { Convert-JsonCompact $Before.v4 }
    $liveV4 = if ($null -eq (Get-Prop $live 'v4')) { '<NO_V4>' } else { Convert-JsonCompact $live.v4 }
    if ($beforeV4 -cne $liveV4) { throw 'V4 ledger changed during this operation. Nothing was written; reload and retry.' }

    $afterLegacy = Get-LegacySnapshot $After
    if ($beforeLegacy.files -cne $afterLegacy.files -or $beforeLegacy.pair_ciphers -cne $afterLegacy.pair_ciphers) {
        throw 'Internal safety check: the proposed update changes legacy files or pair_ciphers. Write blocked.'
    }

    $tempPath = Join-Path $ROOT ('.Nezuko_Fossils.v4.' + [guid]::NewGuid().ToString('N') + '.tmp')
    $backupPath = $null
    $utf8 = New-Object System.Text.UTF8Encoding($false)
    try {
        $json = ConvertTo-Json -InputObject $After -Depth 100
        [IO.File]::WriteAllText($tempPath, ($json + [Environment]::NewLine), $utf8)
        $candidate = Read-JsonFile -Path $tempPath -Description 'Temporary ledger candidate'
        $candidateLegacy = Get-LegacySnapshot $candidate
        if ($candidateLegacy.files -cne $beforeLegacy.files -or $candidateLegacy.pair_ciphers -cne $beforeLegacy.pair_ciphers) {
            throw 'Temporary JSON failed legacy-preservation validation. Live ledger remains unchanged.'
        }
        if ((Convert-JsonCompact $candidate.v4) -cne (Convert-JsonCompact $After.v4)) {
            throw 'Temporary JSON failed V4 round-trip validation. Live ledger remains unchanged.'
        }

        if (-not (Test-Path -LiteralPath $V4_BACKUP_DIR -PathType Container)) {
            New-Item -ItemType Directory -Path $V4_BACKUP_DIR | Out-Null
        }
        $backupStamp = Get-Date -Format 'yyyyMMdd_HHmmss_fff'
        $backupPath = Join-Path $V4_BACKUP_DIR ('Nezuko_Fossils.json.' + $backupStamp + '.bak')
        $originalLedgerHash = Get-FileSha256 $LEDGER_FILE
        [IO.File]::Copy($LEDGER_FILE, $backupPath, $false)
        if ((Get-FileSha256 $backupPath) -cne $originalLedgerHash) {
            throw 'Byte-for-byte ledger backup verification failed. Live ledger was not changed.'
        }

        # .NET Framework / Windows PowerShell 5.1 requires a valid backup
        # path here; passing $null can throw "The path is not of a legal form."
        # Keep the verified .bak, and use a second unique path for Replace's
        # own atomic rollback copy. Both paths are on the same volume.
        $replaceBackupPath = $backupPath + '.replace'
        if (Test-Path -LiteralPath $replaceBackupPath) {
            throw "Atomic replacement backup already exists; refusing to continue: $replaceBackupPath"
        }
        [IO.File]::Replace($tempPath, $LEDGER_FILE, $replaceBackupPath)

        if (-not (Test-Path -LiteralPath $replaceBackupPath -PathType Leaf) -or
            (Get-FileSha256 $replaceBackupPath) -cne $originalLedgerHash) {
            [IO.File]::Copy($backupPath, $LEDGER_FILE, $true)
            throw "Atomic replacement backup verification failed. Original ledger bytes were restored from: $backupPath"
        }
        # The independently verified .bak remains the recovery copy.
        Remove-Item -LiteralPath $replaceBackupPath -Force
        $readBack = Read-Ledger
        $readBackLegacy = Get-LegacySnapshot $readBack
        if ($readBackLegacy.files -cne $beforeLegacy.files -or $readBackLegacy.pair_ciphers -cne $beforeLegacy.pair_ciphers -or
            (Convert-JsonCompact $readBack.v4) -cne (Convert-JsonCompact $After.v4)) {
            [IO.File]::Copy($backupPath, $LEDGER_FILE, $true)
            throw "Post-write validation failed. Original ledger bytes were restored from: $backupPath"
        }
        Write-Host "  Ledger backup verified: $backupPath" -ForegroundColor DarkGray
        Write-Host '  Legacy files and pair_ciphers unchanged.' -ForegroundColor Green
    }
    finally {
        if (Test-Path -LiteralPath $tempPath) { Remove-Item -LiteralPath $tempPath -Force -ErrorAction SilentlyContinue }
    }
}

function Set-V4Property($Ledger, $V4Object) {
    if ($null -eq $Ledger.PSObject.Properties['v4']) {
        $Ledger | Add-Member -MemberType NoteProperty -Name 'v4' -Value $V4Object
    }
    else { $Ledger.v4 = $V4Object }
}

# ---------------------------------------------------------------------
# Volume discovery. Drive letters are temporary mount paths only;
# identity is the random drive_id marker stored on the physical volume.
# ---------------------------------------------------------------------
function Get-PhysicalDiskIdentity([string]$DriveLetter) {
    # Resolve the current mount letter to its physical disk via WMI associations.
    # The returned physical ID is stored only inside that drive's local marker,
    # never in the public/shareable JSON ledger.
    $logicalDevice = $DriveLetter.TrimEnd(':') + ':'
    try {
        $partitions = @(Get-WmiObject -Query "ASSOCIATORS OF {Win32_LogicalDisk.DeviceID='$logicalDevice'} WHERE AssocClass=Win32_LogicalDiskToPartition" -ErrorAction Stop)
        if ($partitions.Count -ne 1) { return $null }
        $partitionId = [string]$partitions[0].DeviceID
        $disks = @(Get-WmiObject -Query "ASSOCIATORS OF {Win32_DiskPartition.DeviceID='$partitionId'} WHERE AssocClass=Win32_DiskDriveToDiskPartition" -ErrorAction Stop)
        if ($disks.Count -ne 1) { return $null }
        $disk = $disks[0]
        $serial = ([string]$disk.SerialNumber).Trim()
        if (-not [string]::IsNullOrWhiteSpace($serial)) { return ('SERIAL:' + $serial.ToUpperInvariant()) }
        $pnp = ([string]$disk.PNPDeviceID).Trim()
        if (-not [string]::IsNullOrWhiteSpace($pnp)) { return ('PNP:' + $pnp.ToUpperInvariant()) }
        return $null
    }
    catch { return $null }
}

function Get-MountedVolumes {
    $all = @(Get-WmiObject -Class Win32_Volume -ErrorAction Stop | Where-Object {
        -not [string]::IsNullOrWhiteSpace([string]$_.DriveLetter) -and ($_.DriveType -eq 2 -or $_.DriveType -eq 3)
    })
    $result = New-Object System.Collections.ArrayList
    foreach ($volume in $all) {
        $letter = ([string]$volume.DriveLetter).TrimEnd(':')
        if ($letter -eq $env:SystemDrive.TrimEnd(':')) { continue }
        $rootPath = $letter + ':\'
        $serial = [string]$volume.SerialNumber
        $guid = [string]$volume.DeviceID
        $physicalId = Get-PhysicalDiskIdentity -DriveLetter $letter
        [void]$result.Add([pscustomobject]@{
            Letter = $letter
            Root = $rootPath
            Label = [string]$volume.Label
            Serial = $serial
            VolumeGuid = $guid
            PhysicalId = $physicalId
            DriveType = [int]$volume.DriveType
        })
    }
    return ,($result.ToArray())
}

function Show-VolumeChoices($Volumes) {
    for ($i = 0; $i -lt $Volumes.Count; $i++) {
        $v = $Volumes[$i]
        Write-Host ("  [{0}] {1}:  Label='{2}'  VolumeSerial={3}  PhysicalID={4}" -f ($i + 1), $v.Letter, $v.Label, $v.Serial, $v.PhysicalId) -ForegroundColor White
    }
}

function Select-FiveVolumes($Volumes) {
    if ($Volumes.Count -lt 5) { throw 'Initial V4 enrollment requires all five archive drives connected and mounted.' }
    Write-Host '  Select five DIFFERENT volumes. Letters are shown only as current access paths; drive identity is stored by DriveID.' -ForegroundColor Yellow
    Show-VolumeChoices $Volumes
    $answer = Read-Host '  Enter five numbers separated by commas (example: 1,2,3,4,5)'
    $numbers = @($answer.Split(',') | ForEach-Object { [int]$_.Trim() })
    if ($numbers.Count -ne 5) { throw 'Exactly five volume numbers are required.' }
    if (@($numbers | Select-Object -Unique).Count -ne 5) { throw 'Duplicate volume selection rejected.' }
    $selected = New-Object System.Collections.ArrayList
    foreach ($n in $numbers) {
        if ($n -lt 1 -or $n -gt $Volumes.Count) { throw "Invalid volume selection: $n" }
        $candidate = $Volumes[$n - 1]
        if ([string]::IsNullOrWhiteSpace([string]$candidate.PhysicalId)) {
            throw "Cannot identify physical disk behind $($candidate.Letter):. Reconnect it or inspect WMI permissions; no setup performed."
        }
        if (@($selected | Where-Object { $_.PhysicalId -ceq $candidate.PhysicalId }).Count -gt 0) {
            throw "Two selected volumes belong to the same physical disk ($($candidate.PhysicalId)). Select five separate physical disks."
        }
        [void]$selected.Add($candidate)
    }
    return ,($selected.ToArray())
}

function Get-ConnectedV4Drives($V4) {
    $connected = New-Object System.Collections.ArrayList
    $volumes = Get-MountedVolumes
    foreach ($volume in $volumes) {
        $base = Join-Path $volume.Root $V4_DRIVE_DIR
        $markerPath = Join-Path $base 'drive.json'
        if (-not (Test-Path -LiteralPath $markerPath -PathType Leaf)) { continue }
        try { $marker = Read-JsonFile -Path $markerPath -Description 'V4 drive marker' }
        catch { Write-Host "  Unreadable V4 marker on $($volume.Letter):; ignored." -ForegroundColor Yellow; continue }

        if ([string]$marker.vault_id -cne [string]$V4.vault_id) { continue }
        $registered = @($V4.drives | Where-Object { [string]$_.drive_id -ceq [string]$marker.drive_id })
        if ($registered.Count -ne 1) { continue }
        $reg = $registered[0]
        if ([string]$marker.volume_serial -cne [string]$volume.Serial -or
            [string]$marker.physical_id -cne [string]$volume.PhysicalId) {
            Write-Host "  DriveID $($marker.drive_id) physical/volume identity mismatch on $($volume.Letter):; ignored." -ForegroundColor Yellow
            continue
        }
        if ([int]$marker.share_index -ne [int]$reg.share_index) { continue }

        $sharePath = Join-Path (Join-Path (Join-Path $base 'sets') ([string]$V4.current_set_id)) 'share.json'
        if (-not (Test-Path -LiteralPath $sharePath -PathType Leaf)) { continue }
        try { $shareDoc = Read-JsonFile -Path $sharePath -Description 'V4 share file' }
        catch { Write-Host "  Invalid share file on $($volume.Letter):; ignored." -ForegroundColor Yellow; continue }

        if ([string]$shareDoc.vault_id -cne [string]$V4.vault_id -or
            [string]$shareDoc.set_id -cne [string]$V4.current_set_id -or
            [string]$shareDoc.drive_id -cne [string]$marker.drive_id -or
            [int]$shareDoc.share_index -ne [int]$reg.share_index) { continue }

        try { $shareBytes = [Convert]::FromBase64String([string]$shareDoc.share_base64) }
        catch { continue }
        if ($shareBytes.Length -ne 32 -or (Get-Sha256Bytes $shareBytes) -cne [string]$shareDoc.share_sha256) {
            Clear-ByteArray $shareBytes
            Write-Host "  Share integrity check failed on $($volume.Letter):; ignored." -ForegroundColor Yellow
            continue
        }
        [void]$connected.Add([pscustomobject]@{
            DriveId = [string]$marker.drive_id
            Index = [int]$reg.share_index
            Letter = $volume.Letter
            Root = $volume.Root
            Serial = $volume.Serial
            VolumeGuid = $volume.VolumeGuid
            PhysicalId = $volume.PhysicalId
            ShareBytes = $shareBytes
        })
    }
    return ,($connected.ToArray())
}

function Clear-ConnectedShares($ConnectedDrives) {
    if ($null -eq $ConnectedDrives) { return }
    foreach ($drive in $ConnectedDrives) {
        if ($null -ne $drive.ShareBytes) { Clear-ByteArray $drive.ShareBytes }
    }
}

function Get-V4MasterKey($V4, $ConnectedDrives) {
    if ($ConnectedDrives.Count -lt 2) {
        throw "V4 requires at least two registered V4 drives. Available: $($ConnectedDrives.Count)/5."
    }
    for ($i = 0; $i -lt $ConnectedDrives.Count; $i++) {
        for ($j = $i + 1; $j -lt $ConnectedDrives.Count; $j++) {
            if ($ConnectedDrives[$i].Index -eq $ConnectedDrives[$j].Index) { continue }
            $a = [pscustomobject]@{ Index = $ConnectedDrives[$i].Index; Bytes = $ConnectedDrives[$i].ShareBytes }
            $b = [pscustomobject]@{ Index = $ConnectedDrives[$j].Index; Bytes = $ConnectedDrives[$j].ShareBytes }
            $candidate = $null
            try {
                $candidate = Join-ShamirShares $a $b
                $check = Get-V4KeyCheck -MasterKey $candidate -VaultId ([string]$V4.vault_id)
                if ($check -ceq [string]$V4.key_check) {
                    Write-Host "  V4 key reconstructed and authenticated from DriveIDs $($ConnectedDrives[$i].DriveId) + $($ConnectedDrives[$j].DriveId)." -ForegroundColor Green
                    return ,$candidate
                }
            }
            catch { }
            if ($null -ne $candidate) { Clear-ByteArray $candidate }
        }
    }
    throw 'No pair of connected V4 shares reconstructed the authenticated archive key.'
}

function Test-V4StoredSharePairs($V4, $ConnectedDrives) {
    if ($ConnectedDrives.Count -ne 5) { throw 'Stored-share test requires all five enrolled drives connected.' }
    $tested = 0
    for ($i = 0; $i -lt $ConnectedDrives.Count; $i++) {
        for ($j = $i + 1; $j -lt $ConnectedDrives.Count; $j++) {
            if ($ConnectedDrives[$i].Index -eq $ConnectedDrives[$j].Index) { throw 'Duplicate share index detected across connected drives.' }
            $a = [pscustomobject]@{ Index = $ConnectedDrives[$i].Index; Bytes = $ConnectedDrives[$i].ShareBytes }
            $b = [pscustomobject]@{ Index = $ConnectedDrives[$j].Index; Bytes = $ConnectedDrives[$j].ShareBytes }
            $candidate = $null
            try {
                $candidate = Join-ShamirShares $a $b
                if ((Get-V4KeyCheck -MasterKey $candidate -VaultId ([string]$V4.vault_id)) -cne [string]$V4.key_check) {
                    throw "Stored share pair $($a.Index)+$($b.Index) failed key authentication."
                }
                $tested++
            }
            finally { if ($null -ne $candidate) { Clear-ByteArray $candidate } }
        }
    }
    if ($tested -ne 10) { throw "Stored-share test completed $tested pairs; expected all 10." }
}

function Write-NewJsonFile([string]$Path, $Object) {
    if (Test-Path -LiteralPath $Path) { throw "Refusing to overwrite existing file: $Path" }
    $parent = Split-Path -Parent $Path
    if (-not (Test-Path -LiteralPath $parent -PathType Container)) { New-Item -ItemType Directory -Path $parent | Out-Null }
    $temp = $Path + '.' + [guid]::NewGuid().ToString('N') + '.tmp'
    $utf8 = New-Object System.Text.UTF8Encoding($false)
    try {
        [IO.File]::WriteAllText($temp, ((ConvertTo-Json -InputObject $Object -Depth 30) + [Environment]::NewLine), $utf8)
        [IO.File]::Move($temp, $Path)
    }
    finally { if (Test-Path -LiteralPath $temp) { Remove-Item -LiteralPath $temp -Force -ErrorAction SilentlyContinue } }
}

function Write-DriveMarker([string]$VolumeRoot, [string]$VaultId, [string]$DriveId, [int]$ShareIndex, [string]$VolumeSerial, [string]$VolumeGuid, [string]$PhysicalId) {
    $base = Join-Path $VolumeRoot $V4_DRIVE_DIR
    if (-not (Test-Path -LiteralPath $base -PathType Container)) { New-Item -ItemType Directory -Path $base | Out-Null }
    $markerPath = Join-Path $base 'drive.json'
    if (Test-Path -LiteralPath $markerPath) {
        $old = Read-JsonFile -Path $markerPath -Description 'Existing V4 drive marker'
        if ([string]$old.drive_id -cne $DriveId -or [string]$old.vault_id -cne $VaultId) {
            throw "Existing V4 marker belongs to another drive/vault: $VolumeRoot"
        }
        return $false
    }
    $marker = [ordered]@{
        format_version = 4
        vault_id = $VaultId
        drive_id = $DriveId
        share_index = $ShareIndex
        volume_serial = $VolumeSerial
        volume_guid_at_enrollment = $VolumeGuid
        physical_id = $PhysicalId
        enrolled_utc = (Get-Date).ToUniversalTime().ToString('o')
    }
    Write-NewJsonFile -Path $markerPath -Object $marker
    return $true
}

function Write-DriveShare([string]$VolumeRoot, [string]$VaultId, [string]$SetId, [string]$DriveId, [int]$ShareIndex, [byte[]]$ShareBytes) {
    $base = Join-Path $VolumeRoot $V4_DRIVE_DIR
    $setFolder = Join-Path (Join-Path $base 'sets') $SetId
    $sharePath = Join-Path $setFolder 'share.json'
    if (Test-Path -LiteralPath $sharePath) { throw "Refusing to overwrite existing share: $sharePath" }
    $doc = [ordered]@{
        format_version = 4
        vault_id = $VaultId
        set_id = $SetId
        drive_id = $DriveId
        share_index = $ShareIndex
        share_base64 = [Convert]::ToBase64String($ShareBytes)
        share_sha256 = (Get-Sha256Bytes $ShareBytes)
        created_utc = (Get-Date).ToUniversalTime().ToString('o')
    }
    Write-NewJsonFile -Path $sharePath -Object $doc
    $readBack = Read-JsonFile -Path $sharePath -Description 'Written share file'
    $bytesBack = [Convert]::FromBase64String([string]$readBack.share_base64)
    $ok = (Test-ByteArraysEqual $ShareBytes $bytesBack) -and ([string]$readBack.share_sha256 -ceq (Get-Sha256Bytes $ShareBytes))
    Clear-ByteArray $bytesBack
    if (-not $ok) { throw "Share read-back verification failed: $sharePath" }
    return $sharePath
}

function Get-V4Metadata($Ledger) {
    $v4 = Get-Prop $Ledger 'v4'
    if ($null -eq $v4) { throw 'V4 has not been initialized. Choose option 1 and enroll all five drives once.' }
    if ([int]$v4.format_version -ne 4 -or [int]$v4.threshold -ne 2 -or [int]$v4.total_shares -ne 5 -or @($v4.drives).Count -ne 5) {
        throw 'Unsupported or incomplete V4 metadata. No changes made.'
    }
    return $v4
}

# ---------------------------------------------------------------------
# Option 1: one-time V4 enrollment. Does not touch V3 key files/registry.
# ---------------------------------------------------------------------
function Initialize-V4 {
    $ledgerBefore = Read-Ledger
    if ($null -ne (Get-Prop $ledgerBefore 'v4')) {
        throw 'V4 is already initialized. Reinitialization is blocked to protect the current key set and records.'
    }
    $volumes = Get-MountedVolumes
    Write-Host '  Initial V4 enrollment requires all five archive volumes.' -ForegroundColor Yellow
    $selected = Select-FiveVolumes $volumes
    foreach ($v in $selected) {
        $v4Root = Join-Path $v.Root $V4_DRIVE_DIR
        if (Test-Path -LiteralPath $v4Root) {
            throw "A $V4_DRIVE_DIR folder already exists on $($v.Letter):. Inspect it manually; no folder will be overwritten."
        }
    }
    Write-Host ''
    foreach ($v in $selected) { Write-Host "  Selected: $($v.Letter): Label='$($v.Label)' Serial=$($v.Serial)" }
    $confirm = Read-Host '  Create a NEW V4 2-of-5 key set on these five drives? Type INITIALIZE-V4'
    if ($confirm -cne 'INITIALIZE-V4') { Write-Host '  Cancelled; no changes made.' -ForegroundColor Yellow; return }

    $master = Get-RandomBytes 32
    $slope = Get-RandomBytes 32
    $vaultId = [guid]::NewGuid().ToString()
    $setId = [guid]::NewGuid().ToString()
    $shares = $null
    $createdRoots = New-Object System.Collections.ArrayList
    $committed = $false
    try {
        $shares = New-ShamirShares -Secret $master -Slope $slope
        Test-ShamirAllPairs -Secret $master -Shares $shares
        $drives = New-Object System.Collections.ArrayList
        foreach ($v in $selected) {
            $driveId = [guid]::NewGuid().ToString()
            $newRoot = Join-Path $v.Root $V4_DRIVE_DIR
            [void]$createdRoots.Add($newRoot)
            [void](Write-DriveMarker -VolumeRoot $v.Root -VaultId $vaultId -DriveId $driveId -ShareIndex ($drives.Count + 1) -VolumeSerial $v.Serial -VolumeGuid $v.VolumeGuid -PhysicalId $v.PhysicalId)
            $share = $shares[$drives.Count]
            [void](Write-DriveShare -VolumeRoot $v.Root -VaultId $vaultId -SetId $setId -DriveId $driveId -ShareIndex $share.Index -ShareBytes $share.Bytes)
            [void]$drives.Add([pscustomobject]@{
                drive_id = $driveId
                share_index = [int]$share.Index
                enrolled_utc = (Get-Date).ToUniversalTime().ToString('o')
            })
        }
        $sets = [ordered]@{}
        $sets[$setId] = [pscustomobject]@{ status = 'ACTIVE'; created_utc = (Get-Date).ToUniversalTime().ToString('o'); reason = 'INITIAL_ENROLLMENT' }
        $v4 = [pscustomobject][ordered]@{
            format_version = 4
            scheme = 'Shamir 2-of-5 over GF(256), polynomial x^8+x^4+x^3+x+1'
            vault_id = $vaultId
            threshold = 2
            total_shares = 5
            current_set_id = $setId
            key_check = (Get-V4KeyCheck -MasterKey $master -VaultId $vaultId)
            created_utc = (Get-Date).ToUniversalTime().ToString('o')
            drives = @($drives.ToArray())
            sets = $sets
            files = [pscustomobject]@{}
        }
        $storedShares = Get-ConnectedV4Drives $v4
        try { Test-V4StoredSharePairs -V4 $v4 -ConnectedDrives $storedShares }
        finally { Clear-ConnectedShares $storedShares }
        $ledgerAfter = Read-Ledger
        Set-V4Property -Ledger $ledgerAfter -V4Object $v4
        Save-LedgerSafely -Before $ledgerBefore -After $ledgerAfter
        $committed = $true
        Write-Host '  V4 enrollment completed. All 10 possible drive pairs passed the reconstruction self-test.' -ForegroundColor Green
        Write-Host '  Legacy nzk_keys.bin, nzk_drives.json, files, and pair_ciphers were not modified.' -ForegroundColor Green
    }
    catch {
        if (-not $committed) {
            foreach ($p in $createdRoots) {
                if (Test-Path -LiteralPath $p -PathType Container) { Remove-Item -LiteralPath $p -Recurse -Force -ErrorAction SilentlyContinue }
            }
        }
        throw
    }
    finally {
        Clear-ByteArray $master
        Clear-ByteArray $slope
        if ($null -ne $shares) { foreach ($s in $shares) { Clear-ByteArray $s.Bytes } }
    }
}

# ---------------------------------------------------------------------
# Option 2: manual file addition. New records go under v4.files; the
# legacy top-level files map and pair_ciphers map are preserved unchanged.
# ---------------------------------------------------------------------
function Add-OneV4Fossil([string]$SourcePath, $LedgerBefore, [byte[]]$MasterKey) {
    if (-not (Test-Path -LiteralPath $SourcePath -PathType Leaf)) { throw "Source file not found: $SourcePath" }
    $source = Get-Item -LiteralPath $SourcePath -Force
    if (($source.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) { throw 'Reparse-point/symbolic-link files are not accepted.' }
    $name = $source.Name
    if ([string]::IsNullOrWhiteSpace($name)) { throw 'Invalid source filename.' }
    if ($name -ieq $LEGACY_KEYFILE -or $name -ieq 'Nezuko_Fossils.json' -or $name -ieq 'nzk_drives.json') {
        throw 'Key files, the drive registry, and the ledger cannot be fossilized as ordinary memory files.'
    }
    if ($SourcePath -ieq $LEDGER_FILE -or $SourcePath -ieq $LEGACY_REG) { throw 'Protected system file rejected.' }

    $v4 = Get-V4Metadata $LedgerBefore
    $hash = Get-FileSha256 $SourcePath
    $size = [long]$source.Length

    foreach ($old in $LedgerBefore.files.PSObject.Properties) {
        $oldHash = [string](Get-Prop $old.Value 'sha256')
        if (-not [string]::IsNullOrWhiteSpace($oldHash) -and $oldHash.Equals($hash, [StringComparison]::OrdinalIgnoreCase)) {
            throw "Identical bytes already exist in legacy record '$($old.Name)'. No duplicate copy created."
        }
    }
    foreach ($old in $v4.files.PSObject.Properties) {
        $oldHash = [string](Get-Prop $old.Value 'sha256')
        if (-not [string]::IsNullOrWhiteSpace($oldHash) -and $oldHash.Equals($hash, [StringComparison]::OrdinalIgnoreCase)) {
            throw "Identical bytes already exist in V4 record '$($old.Name)'. No duplicate copy created."
        }
    }

    $recordId = [guid]::NewGuid().ToString()
    $recordFolder = Join-Path (Join-Path $FOSSILS_FOLDER 'V4') $recordId
    $destination = Join-Path $recordFolder $name
    if (Test-Path -LiteralPath $recordFolder) { throw 'Unexpected record-ID folder collision. No overwrite attempted.' }
    New-Item -ItemType Directory -Path $recordFolder | Out-Null
    $fileInstalled = $false
    try {
        [IO.File]::Copy($SourcePath, $destination, $false)
        $fileInstalled = $true
        try { (Get-Item -LiteralPath $destination -Force).IsReadOnly = $true }
        catch { throw 'Could not mark the newly copied fossil read-only.' }
        if ((Get-FileSha256 $destination) -cne $hash) { throw 'Copied fossil SHA-256 does not match the source.' }
        if ((Get-FileSha256 $SourcePath) -cne $hash) { throw 'Source changed while being copied. Retry with the source closed.' }

        $record = [pscustomobject][ordered]@{
            record_id = $recordId
            original_filename = $name
            archive_path = ("V4/{0}/{1}" -f $recordId, $name)
            size_bytes = $size
            sha256 = $hash
            hmac_sha256 = (Get-V4FileSignature -MasterKey $MasterKey -VaultId ([string]$v4.vault_id) -Hash $hash)
            key_version = 4
            vault_id = [string]$v4.vault_id
            share_set_id_at_creation = [string]$v4.current_set_id
            fossilized_at_utc = (Get-Date).ToUniversalTime().ToString('o')
        }

        $ledgerAfter = Read-Ledger
        $v4After = Get-V4Metadata $ledgerAfter
        $v4Files = $v4After.files
        if ($null -eq $v4Files.PSObject.Properties[$recordId]) {
            $v4Files | Add-Member -MemberType NoteProperty -Name $recordId -Value $record
        }
        else { throw 'Unexpected V4 record ID collision. No ledger update performed.' }
        Save-LedgerSafely -Before $LedgerBefore -After $ledgerAfter
        Write-Host "  ADDED: $name" -ForegroundColor Green
        Write-Host "  Record ID: $recordId" -ForegroundColor DarkGray
        Write-Host "  SHA-256: $hash" -ForegroundColor DarkGray
        return $true
    }
    catch {
        # Remove only this run's new folder if its record was not committed.
        $committedLedger = $false
        try {
            $checkLedger = Read-Ledger
            if ($null -ne (Get-Prop (Get-Prop $checkLedger 'v4').files $recordId)) { $committedLedger = $true }
        } catch { }
        if ($fileInstalled -and -not $committedLedger -and (Test-Path -LiteralPath $recordFolder)) {
            Remove-Item -LiteralPath $recordFolder -Recurse -Force -ErrorAction SilentlyContinue
        }
        throw
    }
}

function Add-ManualV4 {
    $ledgerForKey = Read-Ledger
    $v4 = Get-V4Metadata $ledgerForKey
    $connected = Get-ConnectedV4Drives $v4
    $master = $null
    try {
        $master = Get-V4MasterKey -V4 $v4 -ConnectedDrives $connected
        Write-Host '  Choose files manually. No folder scanning is performed.' -ForegroundColor White
        $paths = @()
        try {
            Add-Type -AssemblyName System.Windows.Forms
            $dialog = New-Object System.Windows.Forms.OpenFileDialog
            $dialog.Title = 'Select files for NOZUKO FOSSILS V4'
            $dialog.Multiselect = $true
            $dialog.CheckFileExists = $true
            $dialog.Filter = 'All files (*.*)|*.*'
            $dialog.RestoreDirectory = $true
            if ($dialog.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) { $paths = @($dialog.FileNames) }
            $dialog.Dispose()
        }
        catch {
            Write-Host 'File picker unavailable. Enter full paths; blank line finishes.' -ForegroundColor Yellow
            while ($true) {
                $p = Read-Host 'Full file path'
                if ([string]::IsNullOrWhiteSpace($p)) { break }
                $paths += $p.Trim().Trim('"')
            }
        }
        if ($paths.Count -eq 0) { Write-Host 'No files selected. Nothing changed.' -ForegroundColor Yellow; return }
        Write-Host ''
        foreach ($p in $paths) { Write-Host ('  - ' + [IO.Path]::GetFileName($p)) -ForegroundColor White }
        $confirm = Read-Host 'Type ADD-V4 to add these selected files'
        if ($confirm -cne 'ADD-V4') { Write-Host 'Cancelled.' -ForegroundColor Yellow; return }

        $added = 0; $failed = 0
        foreach ($p in $paths) {
            Write-Section ('Adding ' + [IO.Path]::GetFileName($p))
            try {
                $fresh = Read-Ledger
                [void](Add-OneV4Fossil -SourcePath $p -LedgerBefore $fresh -MasterKey $master)
                $added++
            }
            catch { $failed++; Write-Host "  NOT ADDED: $($_.Exception.Message)" -ForegroundColor Red }
        }
        Write-Host "  Added: $added | Failed/skipped: $failed" -ForegroundColor Cyan
    }
    finally {
        if ($null -ne $master) { Clear-ByteArray $master }
        Clear-ConnectedShares $connected
    }
}

# ---------------------------------------------------------------------
# Option 3: verify all V4 files using any two current shares.
# ---------------------------------------------------------------------
function Verify-V4Files {
    $ledger = Read-Ledger
    $v4 = Get-V4Metadata $ledger
    $connected = Get-ConnectedV4Drives $v4
    $master = $null
    try {
        $master = Get-V4MasterKey -V4 $v4 -ConnectedDrives $connected
        $records = @($v4.files.PSObject.Properties)
        if ($records.Count -eq 0) { Write-Host 'No V4 fossil records yet.' -ForegroundColor Yellow; return }
        $ok = 0; $bad = 0; $missing = 0
        foreach ($p in $records) {
            $r = $p.Value
            $id = [string]$p.Name
            $name = [string]$r.original_filename
            if ([string]$r.record_id -cne $id -or $id -notmatch '^[0-9a-fA-F-]{36}$' -or [string]$r.vault_id -cne [string]$v4.vault_id) {
                Write-Host "  INVALID RECORD METADATA: $id" -ForegroundColor Red; $bad++; continue
            }
            if ([string]::IsNullOrWhiteSpace($name) -or $name -match '[\\/]') {
                Write-Host "  INVALID ORIGINAL FILENAME: $id" -ForegroundColor Red; $bad++; continue
            }
            $path = Join-Path (Join-Path (Join-Path $FOSSILS_FOLDER 'V4') $id) $name
            if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
                Write-Host "  MISSING: $name" -ForegroundColor DarkGray; $missing++; continue
            }
            $hash = Get-FileSha256 $path
            $sig = Get-V4FileSignature -MasterKey $master -VaultId ([string]$v4.vault_id) -Hash $hash
            if ($hash -ceq [string]$r.sha256 -and $sig -ceq [string]$r.hmac_sha256 -and (Get-Item -LiteralPath $path).Length -eq [long]$r.size_bytes) {
                Write-Host "  VALID: $name" -ForegroundColor Green; $ok++
            }
            else { Write-Host "  CORRUPT / MODIFIED: $name" -ForegroundColor Red; $bad++ }
        }
        Write-Host "  V4 result — Valid: $ok | Corrupt: $bad | Missing: $missing" -ForegroundColor Cyan
    }
    finally {
        if ($null -ne $master) { Clear-ByteArray $master }
        Clear-ConnectedShares $connected
    }
}

# ---------------------------------------------------------------------
# Legacy V3 read-only compatibility. V3 signatures are verified as they
# were produced. The two-drive presence check is NOT a real 2-of-5 scheme.
# ---------------------------------------------------------------------
function Get-LegacyMasterKeyReadOnly($Ledger) {
    $registry = Read-JsonFile -Path $LEGACY_REG -Description 'Legacy V3 drive registry'
    $logical = @(Get-WmiObject -Class Win32_LogicalDisk -ErrorAction Stop | Where-Object { $_.DriveType -eq 2 -or $_.DriveType -eq 3 })
    $available = New-Object System.Collections.ArrayList
    foreach ($d in @($registry.drives)) {
        $registeredId = ([string]$d.id).Trim().ToUpperInvariant()
        $matches = @($logical | Where-Object { ([string]$_.VolumeSerialNumber).Trim().ToUpperInvariant() -eq $registeredId })
        if ($matches.Count -ne 1) { continue }
        $currentLetter = ([string]$matches[0].DeviceID).TrimEnd(':')
        $keyPath = $currentLetter + ':\' + $LEGACY_KEYFILE
        if (-not (Test-Path -LiteralPath $keyPath -PathType Leaf)) { continue }
        try {
            $keyObj = Read-JsonFile -Path $keyPath -Description 'Legacy V3 key file'
            [void]$available.Add([pscustomobject]@{ RegisteredLetter = ([string]$d.letter).Trim().TrimEnd(':').ToUpperInvariant(); CurrentLetter = $currentLetter; Keys = $keyObj })
        } catch { }
    }
    if ($available.Count -lt 2) { throw 'Legacy verification requires at least two registered V3 drives; V3 drive identity must match the old volume registry.' }
    $pairCiphers = $Ledger.pair_ciphers
    for ($i = 0; $i -lt $available.Count; $i++) {
        for ($j = $i + 1; $j -lt $available.Count; $j++) {
            $a = $available[$i]; $b = $available[$j]
            $pair = if ($a.RegisteredLetter -lt $b.RegisteredLetter) { $a.RegisteredLetter + '_' + $b.RegisteredLetter } else { $b.RegisteredLetter + '_' + $a.RegisteredLetter }
            $keyA = Get-Prop $a.Keys $pair; $keyB = Get-Prop $b.Keys $pair; $cipher = Get-Prop $pairCiphers $pair
            if ([string]::IsNullOrWhiteSpace([string]$keyA) -or [string]::IsNullOrWhiteSpace([string]$keyB) -or [string]::IsNullOrWhiteSpace([string]$cipher)) { continue }
            if ([string]$keyA -cne [string]$keyB -or [string]$keyA -notmatch '^[0-9a-fA-F]{64}$' -or [string]$cipher -notmatch '^[0-9a-fA-F]{64}$') { continue }
            $pk = New-Object byte[] 32; $cb = New-Object byte[] 32
            try {
                for ($k = 0; $k -lt 32; $k++) { $pk[$k] = [Convert]::ToByte(([string]$keyA).Substring($k*2,2),16); $cb[$k] = [Convert]::ToByte(([string]$cipher).Substring($k*2,2),16) }
                $master = New-Object byte[] 32
                for ($k = 0; $k -lt 32; $k++) { $master[$k] = $cb[$k] -bxor $pk[$k] }
                Write-Host '  Legacy key reconstructed after checking the pair-key copy on both registered drives.' -ForegroundColor Yellow
                Write-Host '  V3 still does NOT provide cryptographic 2-of-5 threshold security.' -ForegroundColor Yellow
                return ,$master
            }
            finally { Clear-ByteArray $pk; Clear-ByteArray $cb }
        }
    }
    throw 'No matching legacy drive pair could reconstruct the V3 verification key.'
}

function Verify-LegacyFiles {
    $ledger = Read-Ledger
    $records = @($ledger.files.PSObject.Properties)
    if ($records.Count -eq 0) { Write-Host 'No legacy V3 records.' -ForegroundColor Yellow; return }
    $master = $null
    try {
        $master = Get-LegacyMasterKeyReadOnly $ledger
        $ok = 0; $bad = 0; $missing = 0
        foreach ($p in $records) {
            $name = [string]$p.Name
            $path = Join-Path $FOSSILS_FOLDER $name
            if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { $path = Join-Path $MEMORY_FOLDER $name }
            if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { Write-Host "  MISSING: $name" -ForegroundColor DarkGray; $missing++; continue }
            $hash = Get-FileSha256 $path
            $hmac = [System.Security.Cryptography.HMACSHA256]::new()
            try {
                $hmac.Key = $master
                $sigBytes = $hmac.ComputeHash([Text.Encoding]::UTF8.GetBytes($hash.ToUpperInvariant()))
                $sig = Convert-BytesToHex $sigBytes
            }
            finally { $hmac.Dispose() }
            $record = $p.Value
            if ($hash -ceq [string]$record.sha256 -and $sig -ceq [string]$record.signature -and (Get-Item -LiteralPath $path).Length -eq [long]$record.size_bytes) {
                Write-Host "  VALID (LEGACY): $name" -ForegroundColor Green; $ok++
            }
            else { Write-Host "  CORRUPT / MODIFIED (LEGACY): $name" -ForegroundColor Red; $bad++ }
        }
        Write-Host "  Legacy result — Valid: $ok | Corrupt: $bad | Missing: $missing" -ForegroundColor Cyan
    }
    finally { if ($null -ne $master) { Clear-ByteArray $master } }
}

# ---------------------------------------------------------------------
# Option 4: replace a missing drive without changing the master key.
# Requires all four surviving registered drives plus the replacement.
# A new share-set is written first; retired shares are removed from survivors after commit.
# ---------------------------------------------------------------------
function Replace-V4Drive {
    $ledgerBefore = Read-Ledger
    $v4 = Get-V4Metadata $ledgerBefore
    $connected = Get-ConnectedV4Drives $v4
    $connectedIds = @($connected | ForEach-Object { $_.DriveId })
    $missing = @($v4.drives | Where-Object { $connectedIds -notcontains [string]$_.drive_id })
    if ($missing.Count -ne 1) {
        Clear-ConnectedShares $connected
        throw "Safe replacement requires exactly one missing drive and all four remaining registered drives online. Missing detected: $($missing.Count)."
    }
    if ($connected.Count -ne 4) {
        Clear-ConnectedShares $connected
        throw 'Exactly four valid surviving shares are required for drive replacement.'
    }
    $oldDrive = $missing[0]
    Write-Host "  Drive to replace: ID=$($oldDrive.drive_id) | Share index=$($oldDrive.share_index)" -ForegroundColor Yellow
    Write-Host '  All four surviving drives are present. Old shares remain untouched until the new set is committed.' -ForegroundColor Green

    $volumes = Get-MountedVolumes
    $survivorPhysicalIds = @($connected | ForEach-Object { $_.PhysicalId })
    $candidates = @($volumes | Where-Object {
        -not (Test-Path -LiteralPath (Join-Path $_.Root $V4_DRIVE_DIR)) -and
        -not [string]::IsNullOrWhiteSpace([string]$_.PhysicalId) -and
        $survivorPhysicalIds -notcontains [string]$_.PhysicalId
    })
    if ($candidates.Count -eq 0) { Clear-ConnectedShares $connected; throw 'Connect a new replacement drive with no NOZUKO_V4 folder.' }
    Show-VolumeChoices $candidates
    $choiceText = Read-Host '  Select the new replacement drive number'
    if ($choiceText -notmatch '^[0-9]+$') { Clear-ConnectedShares $connected; throw 'Invalid replacement drive selection.' }
    $choice = [int]$choiceText
    if ($choice -lt 1 -or $choice -gt $candidates.Count) { Clear-ConnectedShares $connected; throw 'Invalid replacement drive selection.' }
    $newVolume = $candidates[$choice - 1]
    $confirm = Read-Host "  Re-share the same V4 master key to the four survivors plus $($newVolume.Letter):? Type REPLACE-V4"
    if ($confirm -cne 'REPLACE-V4') { Clear-ConnectedShares $connected; Write-Host 'Cancelled.' -ForegroundColor Yellow; return }

    $master = $null; $slope = $null; $shares = $null
    $newSetId = [guid]::NewGuid().ToString()
    $newDriveId = [guid]::NewGuid().ToString()
    $createdSetPaths = New-Object System.Collections.ArrayList
    $newRootCreated = $false
    $committed = $false
    try {
        $master = Get-V4MasterKey -V4 $v4 -ConnectedDrives $connected
        $slope = Get-RandomBytes 32
        $shares = New-ShamirShares -Secret $master -Slope $slope
        Test-ShamirAllPairs -Secret $master -Shares $shares

        foreach ($d in $connected) {
            $setDir = Join-Path (Join-Path (Join-Path $d.Root $V4_DRIVE_DIR) 'sets') $newSetId
            if (Test-Path -LiteralPath $setDir) { throw "New share-set directory already exists on $($d.Letter):. Nothing overwritten." }
            [void]$createdSetPaths.Add($setDir)
            [void](Write-DriveShare -VolumeRoot $d.Root -VaultId ([string]$v4.vault_id) -SetId $newSetId -DriveId $d.DriveId -ShareIndex $d.Index -ShareBytes $shares[$d.Index - 1].Bytes)
        }

        $newRoot = Join-Path $newVolume.Root $V4_DRIVE_DIR
        $newBase = $newRoot
        $newRootCreated = $true
        Write-DriveMarker -VolumeRoot $newVolume.Root -VaultId ([string]$v4.vault_id) -DriveId $newDriveId -ShareIndex ([int]$oldDrive.share_index) -VolumeSerial $newVolume.Serial -VolumeGuid $newVolume.VolumeGuid -PhysicalId $newVolume.PhysicalId | Out-Null
        $newSetDir = Join-Path (Join-Path $newBase 'sets') $newSetId
        [void]$createdSetPaths.Add($newSetDir)
        [void](Write-DriveShare -VolumeRoot $newVolume.Root -VaultId ([string]$v4.vault_id) -SetId $newSetId -DriveId $newDriveId -ShareIndex ([int]$oldDrive.share_index) -ShareBytes $shares[[int]$oldDrive.share_index - 1].Bytes)

        $ledgerAfter = Read-Ledger
        $v4After = Get-V4Metadata $ledgerAfter
        $sets = [ordered]@{}
        foreach ($sp in $v4After.sets.PSObject.Properties) { $sets[$sp.Name] = $sp.Value }
        if ($sets.Contains([string]$v4After.current_set_id)) {
            $sets[[string]$v4After.current_set_id] = [pscustomobject]@{ status = 'RETIRED'; retired_utc = (Get-Date).ToUniversalTime().ToString('o'); reason = 'DRIVE_REPLACEMENT_RESHARE' }
        }
        $sets[$newSetId] = [pscustomobject]@{ status = 'ACTIVE'; created_utc = (Get-Date).ToUniversalTime().ToString('o'); reason = 'DRIVE_REPLACEMENT_RESHARE' }

        $newDriveRecords = New-Object System.Collections.ArrayList
        foreach ($d in $v4After.drives) {
            if ([string]$d.drive_id -ceq [string]$oldDrive.drive_id) {
                [void]$newDriveRecords.Add([pscustomobject]@{
                    drive_id = $newDriveId
                    share_index = [int]$oldDrive.share_index
                    enrolled_utc = (Get-Date).ToUniversalTime().ToString('o')
                    replaced_drive_id = [string]$oldDrive.drive_id
                })
            }
            else { [void]$newDriveRecords.Add($d) }
        }
        $v4After.drives = @($newDriveRecords.ToArray())
        $v4After.sets = $sets
        $v4After.current_set_id = $newSetId
        $storedShares = Get-ConnectedV4Drives $v4After
        try { Test-V4StoredSharePairs -V4 $v4After -ConnectedDrives $storedShares }
        finally { Clear-ConnectedShares $storedShares }
        Save-LedgerSafely -Before $ledgerBefore -After $ledgerAfter
        $committed = $true
        $oldSetId = [string]$v4.current_set_id
        $cleanupFailures = 0
        foreach ($d in $connected) {
            $oldSetFolder = Join-Path (Join-Path (Join-Path $d.Root $V4_DRIVE_DIR) 'sets') $oldSetId
            if (Test-Path -LiteralPath $oldSetFolder) {
                try { Remove-Item -LiteralPath $oldSetFolder -Recurse -Force -ErrorAction Stop }
                catch { $cleanupFailures++; Write-Host "  WARNING: Could not remove retired share folder on $($d.Letter): $oldSetFolder" -ForegroundColor Yellow }
            }
        }
        Write-Host '  Drive replacement completed. The V4 master key and file signatures remain unchanged.' -ForegroundColor Green
        if ($cleanupFailures -eq 0) {
            Write-Host '  Retired share files were removed from all four surviving drives; the lost drive alone cannot satisfy the new share set.' -ForegroundColor Green
        }
        else {
            Write-Host '  WARNING: Retired shares remain on one or more surviving drives. Do not treat old-share revocation as complete until they are removed.' -ForegroundColor Yellow
        }
    }
    catch {
        if (-not $committed) {
            foreach ($p in $createdSetPaths) { if (Test-Path -LiteralPath $p) { Remove-Item -LiteralPath $p -Recurse -Force -ErrorAction SilentlyContinue } }
            if ($newRootCreated -and (Test-Path -LiteralPath $newRoot)) { Remove-Item -LiteralPath $newRoot -Recurse -Force -ErrorAction SilentlyContinue }
        }
        throw
    }
    finally {
        if ($null -ne $master) { Clear-ByteArray $master }
        if ($null -ne $slope) { Clear-ByteArray $slope }
        if ($null -ne $shares) { foreach ($s in $shares) { Clear-ByteArray $s.Bytes } }
        Clear-ConnectedShares $connected
    }
}

# ---------------------------------------------------------------------
# Option 5: status by persistent DriveID (not by remembered drive letter).
# ---------------------------------------------------------------------
function Show-V4Status {
    $ledger = Read-Ledger
    $v4 = Get-Prop $ledger 'v4'
    if ($null -eq $v4) { Write-Host 'V4 is not initialized. Connect five drives and choose option 1.' -ForegroundColor Yellow; return }
    $connected = Get-ConnectedV4Drives $v4
    $connectedIds = @($connected | ForEach-Object { $_.DriveId })
    Write-Host ''
    Write-Host ("  V4 vault: {0} | Threshold: {1}-of-{2} | Current share set: {3}" -f $v4.vault_id, $v4.threshold, $v4.total_shares, $v4.current_set_id) -ForegroundColor Cyan
    try {
        foreach ($d in $v4.drives) {
            $match = @($connected | Where-Object { $_.DriveId -ceq [string]$d.drive_id })
            if ($match.Count -eq 1) {
                Write-Host ("  CONNECTED | Index {0} | DriveID {1} | Current mount {2}:" -f $d.share_index, $d.drive_id, $match[0].Letter) -ForegroundColor Green
            }
            else { Write-Host ("  MISSING   | Index {0} | DriveID {1}" -f $d.share_index, $d.drive_id) -ForegroundColor Yellow }
        }
        Write-Host "  Valid connected shares: $($connected.Count)/5" -ForegroundColor Cyan
        Write-Host '  DriveID is the identity; the displayed letter is only the current Windows mount path.' -ForegroundColor DarkGray
    }
    finally { Clear-ConnectedShares $connected }
}

# ---------------------------------------------------------------------
# Main menu
# ---------------------------------------------------------------------
Clear-Host
Write-Host ''
Write-Host '  ==============================================================' -ForegroundColor Magenta
Write-Host '             NEZUKO FOSSIL SAFE V4 — 2 OF 5' -ForegroundColor Magenta
Write-Host '  ==============================================================' -ForegroundColor Magenta
Write-Host '  1. Initialize V4 key shares (one time; all five drives)' -ForegroundColor White
Write-Host '  2. Add files manually (requires any two V4 drives)' -ForegroundColor White
Write-Host '  3. Verify V4 files (requires any two V4 drives)' -ForegroundColor White
Write-Host '  4. Verify legacy V3 files (legacy key system; read-only)' -ForegroundColor White
Write-Host '  5. Replace one missing V4 drive (four survivors + new drive)' -ForegroundColor White
Write-Host '  6. Drive status (identified by DriveID)' -ForegroundColor White
Write-Host ''
Write-Host '  V4 creates a NEW 2-of-5 key set. It does not rebuild old fossils.' -ForegroundColor Green
Write-Host '  Legacy top-level files/pair_ciphers and nzk_keys.bin are preserved.' -ForegroundColor Green
Write-Host '  Files are copied byte-for-byte; HMAC verifies integrity, it does NOT encrypt file contents.' -ForegroundColor Yellow
Write-Host '  Keep all five shares on separate drives. Never upload share files or keys to GitHub.' -ForegroundColor Yellow
Write-Host ''

try {
    if (-not (Test-Path -LiteralPath $ROOT -PathType Container)) { throw "Archive root not found: $ROOT. Edit ROOT at the top of this script if it moved." }
    if (-not (Test-Path -LiteralPath $LEDGER_FILE -PathType Leaf)) { throw "Existing ledger not found: $LEDGER_FILE. This script will not create a replacement ledger." }
    switch (Read-Host '  Select (1-6)') {
        '1' { Initialize-V4 }
        '2' { Add-ManualV4 }
        '3' { Verify-V4Files }
        '4' { Verify-LegacyFiles }
        '5' { Replace-V4Drive }
        '6' { Show-V4Status }
        default { Write-Host 'Invalid selection.' -ForegroundColor Red }
    }
}
catch {
    Write-Host ''
    Write-Host '  SAFETY STOP — NO FURTHER ACTION' -ForegroundColor Red
    Write-Host "  $($_.Exception.Message)" -ForegroundColor Red
}

Write-Host ''
Write-Host '  Press Enter to exit...' -ForegroundColor DarkGray
[void](Read-Host)
