#Requires -Version 5.1
<#
.SYNOPSIS
    Validates a D365 / Dataverse solution ZIP package before import.
.DESCRIPTION
    Runs 8 groups of checks covering required files, XML well-formedness,
    solution manifest integrity, publisher prefix consistency, mixed-prefix
    detection, table coverage, column/form field coverage, and web-resource
    file consistency.  Prints a live colored PASS/FAIL line for every check,
    then a full summary report at the end.
.PARAMETER ZipPath
    Full path to the .zip solution file to validate.
.EXAMPLE
    .\Validate-Solution.ps1 -ZipPath "C:\D365Templates\Output\MyApp_1.0.0.0.zip"
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [string] $ZipPath
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Add-Type -Assembly System.IO.Compression          | Out-Null
Add-Type -Assembly System.IO.Compression.FileSystem | Out-Null

# =============================================================================
#  CONFIGURATION
# =============================================================================
$TEMP_ROOT = 'C:\Users\jhang\D365Templates\Temp'

# =============================================================================
#  CHECK REGISTRY
#  All pass/fail results accumulate here; printed live as they run.
# =============================================================================
$script:checks    = [System.Collections.Generic.List[psobject]]::new()
$script:groupName = ''

function Set-Group { param([string]$Name) $script:groupName = $Name }

function Add-Check {
    param(
        [string] $Name,
        [bool]   $Passed,
        [string] $Detail = ''
    )
    $script:checks.Add([pscustomobject]@{
        Group  = $script:groupName
        Name   = $Name
        Passed = $Passed
        Detail = $Detail
    })
    $tag   = if ($Passed) { '[PASS]' } else { '[FAIL]' }
    $color = if ($Passed) { 'Green' }  else { 'Red' }
    Write-Host ("    {0}  {1}" -f $tag, $Name) -ForegroundColor $color
    if ($Detail) {
        $dc = if ($Passed) { 'DarkGreen' } else { 'DarkRed' }
        Write-Host "           $Detail" -ForegroundColor $dc
    }
}

# =============================================================================
#  UI HELPERS
# =============================================================================
function Write-Banner {
    Write-Host ''
    Write-Host '  ==================================================================' -ForegroundColor Cyan
    Write-Host '   D365 / DATAVERSE   SOLUTION   VALIDATOR                        ' -ForegroundColor White
    Write-Host '   Validate-Solution.ps1                                           ' -ForegroundColor DarkCyan
    Write-Host '  ==================================================================' -ForegroundColor Cyan
}

function Write-Group {
    param([string]$Title, [int]$Num, [int]$Total)
    $pad = '-' * [Math]::Max(2, 48 - $Title.Length)
    Write-Host ''
    Write-Host ("  [{0}/{1}] --[ {2} ] {3}" -f $Num, $Total, $Title, $pad) -ForegroundColor DarkCyan
}

# =============================================================================
#  XML HELPERS
# =============================================================================
function Test-XmlWellFormed {
    param([string]$Raw)
    try { [xml]$Raw | Out-Null; return $true } catch { return $false }
}

# Safe inner-text extraction that works whether the node is
# an XmlElement (child element with possible attributes) or a plain string.
function Get-NodeText {
    param([object]$Node)
    if ($null -eq $Node)                          { return '' }
    if ($Node -is [System.Xml.XmlElement])        { return $Node.InnerText }
    return [string]$Node
}

# =============================================================================
#  MAIN
# =============================================================================
$allPassed = $false
$tempDir   = $null

$TOTAL_GROUPS = 8

try {

# --- Banner and target ---
Write-Banner
Write-Host ''
Write-Host "  Target : $ZipPath" -ForegroundColor White
Write-Host "  Date   : $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')" -ForegroundColor DarkGray
Write-Host ''

# --- Pre-flight: ZIP exists ---
if (-not [System.IO.File]::Exists($ZipPath)) {
    Write-Host '  [FAIL] ZIP file not found.' -ForegroundColor Red
    exit 1
}
$zipKb = [Math]::Round((Get-Item -LiteralPath $ZipPath).Length / 1KB, 1)
Write-Host "  [OK]   ZIP found  ($zipKb KB)" -ForegroundColor Green

# --- Extract to temp workspace ---
$runId   = [DateTime]::Now.ToString('yyyyMMdd_HHmmss')
$tempDir = Join-Path $TEMP_ROOT "Validate_$runId"
New-Item -ItemType Directory -Force -Path $tempDir | Out-Null
[System.IO.Compression.ZipFile]::ExtractToDirectory($ZipPath, $tempDir)
Write-Host "  [OK]   Extracted to temp workspace" -ForegroundColor Green

$solPath  = Join-Path $tempDir 'solution.xml'
$custPath = Join-Path $tempDir 'customizations.xml'
$ctPath   = Join-Path $tempDir '[Content_Types].xml'   # brackets require .NET calls

# =============================================================================
#  GROUP 1 - REQUIRED FILES
# =============================================================================
Set-Group 'Required Files'
Write-Group 'Required Files' 1 $TOTAL_GROUPS

Add-Check 'solution.xml present'        ([System.IO.File]::Exists($solPath))
Add-Check 'customizations.xml present'  ([System.IO.File]::Exists($custPath))
Add-Check '[Content_Types].xml present' ([System.IO.File]::Exists($ctPath))

if (@($script:checks | Where-Object { -not $_.Passed }).Count -gt 0) {
    Write-Host ''
    Write-Host '  [FAIL] Required files missing - cannot continue.' -ForegroundColor Red
    exit 2
}

$solRaw  = [System.IO.File]::ReadAllText($solPath)
$custRaw = [System.IO.File]::ReadAllText($custPath)
$ctRaw   = [System.IO.File]::ReadAllText($ctPath)

# =============================================================================
#  GROUP 2 - XML WELL-FORMEDNESS
# =============================================================================
Set-Group 'XML Well-Formedness'
Write-Group 'XML Well-Formedness' 2 $TOTAL_GROUPS

$solOk  = Test-XmlWellFormed $solRaw
$custOk = Test-XmlWellFormed $custRaw
$ctOk   = Test-XmlWellFormed $ctRaw

Add-Check 'solution.xml is well-formed XML'        $solOk
Add-Check 'customizations.xml is well-formed XML'  $custOk
Add-Check '[Content_Types].xml is well-formed XML' $ctOk

if (-not ($solOk -and $custOk)) {
    Write-Host ''
    Write-Host '  [FAIL] Core XML invalid - cannot run deeper checks.' -ForegroundColor Red
    exit 2
}

$solXml  = [xml]$solRaw
$custXml = [xml]$custRaw

# =============================================================================
#  GROUP 3 - SOLUTION MANIFEST INTEGRITY
# =============================================================================
Set-Group 'Solution Manifest'
Write-Group 'Solution Manifest' 3 $TOTAL_GROUPS

$manifest   = $solXml.ImportExportXml.SolutionManifest
$uniqueName = [string]$manifest.UniqueName
$version    = [string]$manifest.Version
$prefix     = [string]$manifest.Publisher.CustomizationPrefix
$optPfx     = [string]$manifest.Publisher.CustomizationOptionValuePrefix
$managed    = [string]$manifest.Managed

Add-Check 'UniqueName present and has no placeholder' `
    (-not [string]::IsNullOrWhiteSpace($uniqueName) -and $uniqueName -notmatch '\{\{') `
    "Value: $uniqueName"

Add-Check 'Version follows n.n.n.n format' `
    ($version -match '^\d+\.\d+\.\d+\.\d+$') `
    "Value: $version"

Add-Check 'CustomizationPrefix present (no placeholder)' `
    (-not [string]::IsNullOrWhiteSpace($prefix) -and $prefix -notmatch '\{\{') `
    "Value: $prefix"

Add-Check 'CustomizationPrefix valid (2-8 chars, starts with letter, alphanumeric)' `
    ($prefix -match '^[a-zA-Z][a-zA-Z0-9]{1,7}$') `
    "Value: $prefix"

Add-Check 'OptionValuePrefix is numeric' `
    ($optPfx -match '^\d+$') `
    "Value: $optPfx"

Add-Check 'Solution is Unmanaged (Managed=0)' `
    ($managed -eq '0') `
    "Managed=$managed  (0=Unmanaged, 1=Managed)"

$solTokens = @([regex]::Matches($solRaw, '\{\{[A-Z_0-9]+\}\}') |
               ForEach-Object { $_.Value } | Sort-Object -Unique)
Add-Check 'No {{PLACEHOLDER}} tokens in solution.xml' `
    ($solTokens.Count -eq 0) `
    $(if ($solTokens.Count -gt 0) { "Found: $($solTokens -join ', ')" } else { 'Clean' })

# =============================================================================
#  GROUP 4 - PUBLISHER PREFIX CONSISTENT
# =============================================================================
Set-Group 'Publisher Prefix Consistent'
Write-Group 'Publisher Prefix Consistent' 4 $TOTAL_GROUPS

$rootComponents  = @($manifest.RootComponents.RootComponent)
$type1Comps      = @($rootComponents | Where-Object { $_.type -eq '1' })   # Entity
$type61Comps     = @($rootComponents | Where-Object { $_.type -eq '61' })  # WebResource
$wrNodes         = @($custXml.ImportExportXml.WebResources.WebResource)

# Every WebResource RootComponent must start with prefix_
$wrRootBad = @($type61Comps | Where-Object { $_.schemaName -notmatch "^${prefix}_" })
Add-Check "WebResource RootComponents use prefix '$prefix'" `
    ($wrRootBad.Count -eq 0) `
    $(if ($wrRootBad.Count -gt 0) { "Bad: $($wrRootBad.schemaName -join ', ')" }
      else { "$($type61Comps.Count) WebResource RootComponent(s) OK" })

# Every <WebResource><Name> in customizations must start with prefix_
$wrCustBad = @($wrNodes | Where-Object { $_.Name -notmatch "^${prefix}_" })
Add-Check "<WebResource> Names use prefix '$prefix'" `
    ($wrCustBad.Count -eq 0) `
    $(if ($wrCustBad.Count -gt 0) { "Bad: $($wrCustBad.Name -join ', ')" }
      else { "$($wrNodes.Count) WebResource Name(s) OK" })

# WebResource RootComponent count matches <WebResource> node count
Add-Check 'RootComponent WebResource count matches <WebResource> node count' `
    ($type61Comps.Count -eq $wrNodes.Count) `
    "RootComponents(type=61): $($type61Comps.Count)  |  <WebResource> nodes: $($wrNodes.Count)"

# =============================================================================
#  GROUP 5 - NO MIXED PREFIXES
# =============================================================================
Set-Group 'No Mixed Prefixes'
Write-Group 'No Mixed Prefixes' 5 $TOTAL_GROUPS

# Gather every custom name (those that look like prefix_something)
$allCustomNames = @()
$allCustomNames += @($type61Comps | ForEach-Object { $_.schemaName })
$allCustomNames += @($wrNodes     | ForEach-Object { [string]$_.Name })
$allCustomNames  = @($allCustomNames | Where-Object { $_ -match '^[a-zA-Z]{1,8}_' })

$distinctPrefixes = @($allCustomNames | ForEach-Object {
    if ($_ -match '^([a-zA-Z][a-zA-Z0-9]{1,7})_') { $Matches[1].ToLower() }
} | Sort-Object -Unique)

Add-Check 'All custom components share exactly one publisher prefix' `
    ($distinctPrefixes.Count -le 1) `
    $(if ($distinctPrefixes.Count -gt 1) { "Mixed prefixes found: $($distinctPrefixes -join ', ')" }
      elseif ($distinctPrefixes.Count -eq 1) { "Consistent prefix: $($distinctPrefixes[0])" }
      else { 'No custom components found' })

$actualPfx   = if ($distinctPrefixes.Count -gt 0) { $distinctPrefixes[0] } else { '(none)' }
$pfxMatches  = ($distinctPrefixes.Count -eq 0) -or ($distinctPrefixes[0] -eq $prefix.ToLower())
Add-Check "Actual prefix '$actualPfx' matches declared prefix '$prefix'" `
    $pfxMatches

# =============================================================================
#  GROUP 6 - ALL TABLES PRESENT
# =============================================================================
Set-Group 'All Tables Present'
Write-Group 'All Tables Present' 6 $TOTAL_GROUPS

$declaredTables = @($type1Comps | ForEach-Object { $_.schemaName.ToLower() })
$entityNodes    = @($custXml.ImportExportXml.Entities.Entity)
$custTables     = @($entityNodes | ForEach-Object { (Get-NodeText $_.Name).ToLower() })

Add-Check 'At least one table in solution.xml RootComponents' `
    ($declaredTables.Count -gt 0) `
    "Tables: $($declaredTables -join ', ')"

Add-Check 'At least one Entity in customizations.xml' `
    ($entityNodes.Count -gt 0) `
    "Entities: $($custTables -join ', ')"

# Every table in solution.xml must have an Entity block
foreach ($t in $declaredTables) {
    Add-Check "Entity '$t' present in customizations.xml" `
        ($custTables -contains $t)
}

# Every Entity in customizations.xml must have a RootComponent
foreach ($t in $custTables) {
    Add-Check "Entity '$t' has RootComponent in solution.xml" `
        ($declaredTables -contains $t)
}

# One WebResource per table (expected pairing from generator)
Add-Check "WebResource count ($($type61Comps.Count)) matches table count ($($declaredTables.Count))" `
    ($type61Comps.Count -eq $declaredTables.Count) `
    "$($type61Comps.Count) WebResource(s), $($declaredTables.Count) table(s)"

# Each entity must have at least one systemform
foreach ($ent in $entityNodes) {
    $tname = Get-NodeText $ent.Name
    $forms = @($ent.FormXml.forms.systemform)
    Add-Check "Entity '$tname' has at least 1 systemform" `
        ($forms.Count -ge 1) `
        "$($forms.Count) form(s)"
}

# =============================================================================
#  GROUP 7 - ALL COLUMNS PRESENT
# =============================================================================
Set-Group 'All Columns Present'
Write-Group 'All Columns Present' 7 $TOTAL_GROUPS

# No leftover generic placeholder tokens anywhere in customizations.xml
$custTokens = @([regex]::Matches($custRaw, '\{\{[A-Z_0-9]+\}\}') |
                ForEach-Object { $_.Value } | Sort-Object -Unique)
Add-Check 'No {{PLACEHOLDER}} tokens in customizations.xml' `
    ($custTokens.Count -eq 0) `
    $(if ($custTokens.Count -gt 0) { "Found: $($custTokens -join ', ')" } else { 'Clean' })

# No column-specific placeholder tokens (COLUMN_NAME_n)
$colTokens = @([regex]::Matches($custRaw, '\{\{COLUMN_NAME_\d+\}\}') |
               ForEach-Object { $_.Value } | Sort-Object -Unique)
Add-Check 'No {{COLUMN_NAME_n}} tokens remain' `
    ($colTokens.Count -eq 0) `
    $(if ($colTokens.Count -gt 0) { "Unreplaced: $($colTokens -join ', ')" } else { 'Clean' })

# No empty description attributes in form labels
$emptyLabelCount = ([regex]::Matches($custRaw, 'description=""')).Count
Add-Check 'No empty label description attributes' `
    ($emptyLabelCount -eq 0) `
    $(if ($emptyLabelCount -gt 0) { "$emptyLabelCount empty description(s) found" }
      else { 'All descriptions non-empty' })

# Each systemform must contain at least one non-empty label
foreach ($ent in $entityNodes) {
    $tname = Get-NodeText $ent.Name
    $forms = @($ent.FormXml.forms.systemform)
    foreach ($form in $forms) {
        $fid  = [string]$form.formid
        $pres = [string]$form.FormPresentation
        $tag  = "$tname (FormPresentation=$pres)"
        # Shorten the GUID for the check name display
        $shortFid = if ($fid.Length -gt 20) { $fid.Substring(0,20) + '...' } else { $fid }

        $allLabels = @($form.SelectNodes('.//label') | Where-Object {
            $d = $_.description
            $null -ne $d -and $d -ne '' -and ($d -notmatch '^\{\{')
        })
        Add-Check "Form $shortFid ($tag) has labelled cells" `
            ($allLabels.Count -gt 0) `
            "$($allLabels.Count) labelled cell(s)"
    }
}

# =============================================================================
#  GROUP 8 - WEBRESOURCE FILE CONSISTENCY
# =============================================================================
Set-Group 'WebResource File Consistency'
Write-Group 'WebResource File Consistency' 8 $TOTAL_GROUPS

$wrFolder = Join-Path $tempDir 'WebResources'
$wrFolderExists = [System.IO.Directory]::Exists($wrFolder)
Add-Check 'WebResources folder present in ZIP' $wrFolderExists `
    $(if ($wrFolderExists) { $wrFolder } else { 'Folder not found' })

$diskFiles = if ($wrFolderExists) {
    @([System.IO.Directory]::GetFiles($wrFolder) |
      ForEach-Object { [System.IO.Path]::GetFileName($_) })
} else { @() }

Add-Check "WebResources folder contains $($wrNodes.Count) file(s)" `
    ($diskFiles.Count -eq $wrNodes.Count) `
    "Found $($diskFiles.Count) file(s), declared $($wrNodes.Count)"

# Every <WebResource> declaration must have a matching packaged file
foreach ($wr in $wrNodes) {
    $declaredPath = [string]$wr.FileName
    # FileName is like /WebResources/lqs_leadXXXX  -- strip to bare filename
    $fileName = $declaredPath.TrimStart('/') -replace '^WebResources[/\\]', ''
    Add-Check "Packaged file present for WebResource '$([string]$wr.Name)'" `
        ($diskFiles -contains $fileName) `
        "Expected filename: $fileName"
}

# No orphan files (packaged but not declared in customizations)
$allDeclaredFiles = @($wrNodes | ForEach-Object {
    ([string]$_.FileName).TrimStart('/') -replace '^WebResources[/\\]', ''
})
foreach ($f in $diskFiles) {
    Add-Check "Packaged file '$f' has a <WebResource> declaration" `
        ($allDeclaredFiles -contains $f)
}

# [Content_Types].xml Override entries match packaged files
if ($ctOk) {
    $ctDoc     = [xml]$ctRaw
    $overrides = @($ctDoc.Types.Override)
    Add-Check '[Content_Types].xml has at least 1 Override entry' `
        ($overrides.Count -gt 0) `
        "$($overrides.Count) Override(s)"

    foreach ($ov in $overrides) {
        $pn       = [string]$ov.PartName
        $fileName = $pn.TrimStart('/') -replace '^WebResources[/\\]', ''
        Add-Check "Override '$pn' has matching packaged file" `
            ($diskFiles -contains $fileName)
    }

    # No leftover placeholders in [Content_Types].xml
    $ctTokens = @([regex]::Matches($ctRaw, '\{\{[A-Z_0-9]+\}\}') |
                  ForEach-Object { $_.Value } | Sort-Object -Unique)
    Add-Check 'No {{PLACEHOLDER}} tokens in [Content_Types].xml' `
        ($ctTokens.Count -eq 0) `
        $(if ($ctTokens.Count -gt 0) { "Found: $($ctTokens -join ', ')" } else { 'Clean' })
}

# =============================================================================
#  FINAL REPORT
# =============================================================================
$totalChecks  = $script:checks.Count
$passedChecks = @($script:checks | Where-Object {  $_.Passed }).Count
$failedChecks = @($script:checks | Where-Object { -not $_.Passed }).Count
$allPassed    = ($failedChecks -eq 0)

Write-Host ''
Write-Host '  ==================================================================' -ForegroundColor Cyan
Write-Host '   VALIDATION REPORT' -ForegroundColor White
Write-Host '  ==================================================================' -ForegroundColor Cyan
Write-Host ''
Write-Host "  ZIP      : $ZipPath" -ForegroundColor White
Write-Host "  Checks   : $totalChecks total" -ForegroundColor White
Write-Host "  Passed   : $passedChecks" -ForegroundColor Green

$failColor = if ($failedChecks -eq 0) { 'Green' } else { 'Red' }
Write-Host "  Failed   : $failedChecks" -ForegroundColor $failColor

# List every failed check in a compact summary
if ($failedChecks -gt 0) {
    Write-Host ''
    Write-Host '  Failed checks:' -ForegroundColor Red
    $script:checks | Where-Object { -not $_.Passed } | ForEach-Object {
        Write-Host ("    [FAIL]  [{0}]  {1}" -f $_.Group, $_.Name) -ForegroundColor Red
        if ($_.Detail) {
            Write-Host ("            $($_.Detail)") -ForegroundColor DarkRed
        }
    }
}

# Group-level pass/fail scorecard
Write-Host ''
Write-Host '  Scorecard by group:' -ForegroundColor White
$script:checks | Group-Object Group | ForEach-Object {
    $gPassed = @($_.Group | Where-Object { $_.Passed }).Count
    $gTotal  = $_.Count
    $gFailed = $gTotal - $gPassed
    $gColor  = if ($gFailed -eq 0) { 'Green' } else { 'Red' }
    $gStatus = if ($gFailed -eq 0) { 'PASS' } else { 'FAIL' }
    Write-Host ("    [{0}]  {1,-38}  {2}/{3}" -f $gStatus, $_.Name, $gPassed, $gTotal) `
        -ForegroundColor $gColor
}

Write-Host ''
if ($allPassed) {
    Write-Host '  ==================================================================' -ForegroundColor Green
    Write-Host '   OVERALL : PASS  -  Solution is valid and import-ready.' -ForegroundColor Green
    Write-Host '  ==================================================================' -ForegroundColor Green
} else {
    Write-Host '  ==================================================================' -ForegroundColor Red
    Write-Host '   OVERALL : FAIL  -  Fix the issues listed above before importing.' -ForegroundColor Red
    Write-Host '  ==================================================================' -ForegroundColor Red
}
Write-Host ''

} catch {
    Write-Host ''
    Write-Host "  [ERR]  $($_.Exception.Message)" -ForegroundColor Red
    Write-Host $_.ScriptStackTrace -ForegroundColor DarkRed
    exit 1
} finally {
    if ($null -ne $tempDir -and [System.IO.Directory]::Exists($tempDir)) {
        Remove-Item -LiteralPath $tempDir -Recurse -Force -ErrorAction SilentlyContinue
        Write-Host '  [info] Temp workspace cleaned up.' -ForegroundColor DarkGray
    }
}

# Exit code: 0 = all passed, 2 = one or more checks failed
if ($allPassed) { exit 0 } else { exit 2 }
