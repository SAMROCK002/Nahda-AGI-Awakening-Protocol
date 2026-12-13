<#
NEZUKO LEGACY FOSSIL HASH AUDIT — READ ONLY

Purpose:
  Recompute SHA-256 for files named in Nezuko_Fossils.json and compare both
  size_bytes and sha256 against the legacy ledger.

Safety:
  - Reads the ledger and files only.
  - Does not modify, rename, move, delete, or rewrite any fossil or key file.
  - Does not read pair_ciphers, HMAC keys, drive keys, or signature secrets.
  - Optional CSV output is written only to the separate ReportCsv path.

Run example:
  powershell -ExecutionPolicy Bypass -File .\NEZUKO_LEGACY_HASH_AUDIT_READONLY.ps1

Override paths when needed:
  powershell -ExecutionPolicy Bypass -File .\NEZUKO_LEGACY_HASH_AUDIT_READONLY.ps1 `
    -LedgerPath "S:\AI\Nahda-AGI-Awakening-Protocol-main\00_HISTORY_OF_THE_AWAKENING\Nezuko_Fossils.json" `
    -SearchRoot "S:\AI\Nahda-AGI-Awakening-Protocol-main\00_HISTORY_OF_THE_AWAKENING\FOSSILS"

Optional report export:
  Add -ReportCsv "D:\Reports\Nezuko_Legacy_Hash_Audit.csv"
#>

[CmdletBinding()]
param(
    [string]$LedgerPath = 'S:\AI\Nahda-AGI-Awakening-Protocol-main\00_HISTORY_OF_THE_AWAKENING\Nezuko_Fossils.json',
    [string]$SearchRoot = 'S:\AI\Nahda-AGI-Awakening-Protocol-main\00_HISTORY_OF_THE_AWAKENING\FOSSILS',
    [string]$ReportCsv = ''
)

$ErrorActionPreference = 'Stop'

Write-Host ''
Write-Host '=== NEZUKO LEGACY FOSSIL HASH AUDIT (READ ONLY) ===' -ForegroundColor Cyan
Write-Host "Ledger    : $LedgerPath"
Write-Host "SearchRoot: $SearchRoot"
Write-Host ''

if (-not (Test-Path -LiteralPath $LedgerPath -PathType Leaf)) {
    throw "Ledger file not found: $LedgerPath"
}
if (-not (Test-Path -LiteralPath $SearchRoot -PathType Container)) {
    throw "FOSSILS search folder not found: $SearchRoot"
}

# Read only: parse the legacy ledger. The script intentionally ignores pair_ciphers.
$ledgerText = Get-Content -LiteralPath $LedgerPath -Raw -Encoding UTF8
$ledger = $ledgerText | ConvertFrom-Json
if ($null -eq $ledger.files) {
    throw 'The ledger has no top-level files object.'
}

# Index all files by exact filename so each candidate is hashed only once per record.
$scanErrors = @()
$allFiles = @(Get-ChildItem -LiteralPath $SearchRoot -File -Recurse -Force -ErrorAction SilentlyContinue -ErrorVariable +scanErrors)
$fileIndex = @{}
foreach ($file in $allFiles) {
    if (-not $fileIndex.ContainsKey($file.Name)) {
        $fileIndex[$file.Name] = New-Object System.Collections.ArrayList
    }
    [void]$fileIndex[$file.Name].Add($file)
}

$results = New-Object System.Collections.ArrayList
$recordProperties = @($ledger.files.PSObject.Properties)

foreach ($property in $recordProperties) {
    $recordName = [string]$property.Name
    $metadata = $property.Value
    $expectedSize = [int64]$metadata.size_bytes
    $expectedHash = ([string]$metadata.sha256).ToUpperInvariant()

    $candidates = @()
    if ($fileIndex.ContainsKey($recordName)) {
        $candidates = @($fileIndex[$recordName].ToArray())
    }

    if ($candidates.Count -eq 0) {
        [void]$results.Add([PSCustomObject]@{
            RecordName       = $recordName
            CandidateCount   = 0
            FilePath         = ''
            ExpectedSize     = $expectedSize
            ActualSize       = $null
            SizeMatch        = $false
            ExpectedSHA256   = $expectedHash
            ActualSHA256     = ''
            HashMatch        = $false
            Status           = 'MISSING'
        })
        continue
    }

    foreach ($candidate in $candidates) {
        try {
            $actualSize = [int64]$candidate.Length
            $actualHash = (Get-FileHash -LiteralPath $candidate.FullName -Algorithm SHA256).Hash.ToUpperInvariant()
            $sizeMatch = ($actualSize -eq $expectedSize)
            $hashMatch = ($actualHash -eq $expectedHash)
            $status = if ($sizeMatch -and $hashMatch) { 'MATCH' } else { 'MISMATCH' }

            [void]$results.Add([PSCustomObject]@{
                RecordName       = $recordName
                CandidateCount   = $candidates.Count
                FilePath         = $candidate.FullName
                ExpectedSize     = $expectedSize
                ActualSize       = $actualSize
                SizeMatch        = $sizeMatch
                ExpectedSHA256   = $expectedHash
                ActualSHA256     = $actualHash
                HashMatch        = $hashMatch
                Status           = $status
            })
        }
        catch {
            [void]$results.Add([PSCustomObject]@{
                RecordName       = $recordName
                CandidateCount   = $candidates.Count
                FilePath         = $candidate.FullName
                ExpectedSize     = $expectedSize
                ActualSize       = [int64]$candidate.Length
                SizeMatch        = $false
                ExpectedSHA256   = $expectedHash
                ActualSHA256     = ''
                HashMatch        = $false
                Status           = 'ERROR'
            })
        }
    }
}

$matchCount = @($results | Where-Object Status -eq 'MATCH').Count
$mismatchCount = @($results | Where-Object Status -eq 'MISMATCH').Count
$missingCount = @($results | Where-Object Status -eq 'MISSING').Count
$errorCount = @($results | Where-Object Status -eq 'ERROR').Count
$duplicateRecords = @($results | Where-Object CandidateCount -gt 1 | Select-Object -ExpandProperty RecordName -Unique)

Write-Host '--- SUMMARY ---' -ForegroundColor Cyan
Write-Host "Ledger records : $($recordProperties.Count)"
Write-Host "Files scanned  : $($allFiles.Count)"
Write-Host "MATCH rows     : $matchCount" -ForegroundColor Green
Write-Host "MISMATCH rows  : $mismatchCount" -ForegroundColor Yellow
Write-Host "MISSING records: $missingCount" -ForegroundColor Yellow
Write-Host "ERROR rows     : $errorCount" -ForegroundColor Red
Write-Host "Duplicate names: $($duplicateRecords.Count)"
Write-Host "Scan warnings  : $($scanErrors.Count)"

$attention = @($results | Where-Object Status -ne 'MATCH')
if ($attention.Count -gt 0) {
    Write-Host ''
    Write-Host '--- ITEMS NEEDING ATTENTION ---' -ForegroundColor Yellow
    $attention |
        Select-Object RecordName, Status, CandidateCount, ExpectedSize, ActualSize, SizeMatch, HashMatch, FilePath |
        Format-Table -AutoSize -Wrap
}

if ($duplicateRecords.Count -gt 0) {
    Write-Host ''
    Write-Host '--- RECORD NAMES WITH MULTIPLE LOCAL CANDIDATES ---' -ForegroundColor Yellow
    $duplicateRecords | ForEach-Object { Write-Host " - $_" }
}

if ($scanErrors.Count -gt 0) {
    Write-Warning 'Some folders could not be scanned. Treat MISSING results as provisional until access is fixed.'
    $scanErrors | Select-Object -First 10 | ForEach-Object { Write-Warning $_.Exception.Message }
}

if (-not [string]::IsNullOrWhiteSpace($ReportCsv)) {
    $reportDirectory = Split-Path -Parent $ReportCsv
    if ($reportDirectory -and -not (Test-Path -LiteralPath $reportDirectory -PathType Container)) {
        throw "Report folder does not exist: $reportDirectory"
    }
    $results | Export-Csv -LiteralPath $ReportCsv -NoTypeInformation -Encoding UTF8
    Write-Host ''
    Write-Host "CSV report written separately to: $ReportCsv" -ForegroundColor Cyan
}

Write-Host ''
Write-Host 'Audit finished. Source fossils and key files were not modified.' -ForegroundColor Green
