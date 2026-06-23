#Requires -Version 5.1
<#
.SYNOPSIS
    Creates a D365 / Dataverse unmanaged solution ZIP from the BaseSolution template.

.DESCRIPTION
    Reads a JSON config, copies BaseSolution/ to Temp/, replaces all {{PLACEHOLDER}}
    tokens in XML files, writes a JS web-resource stub, packages into a ZIP, then
    deletes Temp/. Designed to complete in under 5 seconds.

.PARAMETER ConfigFile
    Path to the JSON config file, e.g. ..\Configs\LeadQualification.json

.EXAMPLE
    .\New-D365Solution.ps1 -ConfigFile "..\Configs\LeadQualification.json"
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [string] $ConfigFile
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$START_TIME  = [System.Diagnostics.Stopwatch]::StartNew()
$BASE_PATH   = 'C:\Users\jhang\D365Templates\BaseSolution'
$OUTPUT_PATH = 'C:\Users\jhang\D365Templates\Output'
$TEMP_ROOT   = 'C:\Users\jhang\D365Templates\Temp'

# ── helpers ──────────────────────────────────────────────────────────────────
function Write-Ok   { param([string]$M) Write-Host "  [OK]  $M" -ForegroundColor Green }
function Write-Info { param([string]$M) Write-Host "  [>>]  $M" -ForegroundColor Cyan }
function Write-Warn { param([string]$M) Write-Host "  [!!]  $M" -ForegroundColor Yellow }

function Write-FileUtf8 {
    param([string]$Path, [string]$Content)
    [System.IO.File]::WriteAllText($Path, $Content, (New-Object System.Text.UTF8Encoding($false)))
}

function New-GuidBare   { [System.Guid]::NewGuid().ToString('D') }
function New-GuidBraced { '{' + [System.Guid]::NewGuid().ToString('D') + '}' }

# ── banner ────────────────────────────────────────────────────────────────────
Write-Host ''
Write-Host '  ============================================================' -ForegroundColor Cyan
Write-Host '   D365 Solution Generator  -  Template-Copy Fast Mode'         -ForegroundColor White
Write-Host '  ============================================================' -ForegroundColor Cyan
Write-Host ''

$tempDir = $null

try {

# ── STEP 1: Read JSON config ──────────────────────────────────────────────────
Write-Info 'Step 1/5  Reading JSON config...'

$cfgPath = Resolve-Path -LiteralPath $ConfigFile
$cfg     = Get-Content -LiteralPath $cfgPath -Raw | ConvertFrom-Json

function Prop { param($o,$n) if ($o.PSObject.Properties[$n]) { $o.$n } else { $null } }

$SolutionName    = Prop $cfg 'SolutionName'
$PublisherName   = Prop $cfg 'PublisherName'
$PublisherPrefix = (Prop $cfg 'PublisherPrefix').ToLower().Trim()
$Version         = if (Prop $cfg 'Version') { $cfg.Version } else { '1.0.0.0' }
$AppName         = if (Prop $cfg 'AppName')    { $cfg.AppName }    else { $SolutionName }
$Namespace       = if (Prop $cfg 'Namespace')  { $cfg.Namespace }  else { $SolutionName -replace '[^a-zA-Z0-9]','' }

if (-not $SolutionName)    { throw 'JSON missing SolutionName' }
if (-not $PublisherName)   { throw 'JSON missing PublisherName' }
if (-not $PublisherPrefix) { throw 'JSON missing PublisherPrefix' }

# All tables processed in the foreach loop below
if (-not $cfg.Tables -or $cfg.Tables.Count -eq 0) { throw 'JSON missing Tables array' }

# Derived publisher values (common across all tables)
$PublisherUniqueName = ($PublisherName -replace '[^a-zA-Z0-9]','').ToLower()
if ($PublisherUniqueName.Length -gt 24) { $PublisherUniqueName = $PublisherUniqueName.Substring(0,24) }
$OptionValuePrefix = Get-Random -Minimum 10000 -Maximum 99999

Write-Ok "Config loaded  ->  $SolutionName  v$Version  ($($cfg.Tables.Count) tables)"

# ── STEP 2: Copy BaseSolution to Temp ────────────────────────────────────────
Write-Info 'Step 2/5  Copying BaseSolution to Temp...'

if (-not (Test-Path $BASE_PATH)) { throw "BaseSolution not found: $BASE_PATH" }

$RunId   = [System.DateTime]::Now.ToString('yyyyMMdd_HHmmss')
$tempDir = Join-Path $TEMP_ROOT $RunId

if (Test-Path $tempDir) { Remove-Item $tempDir -Recurse -Force }
New-Item -ItemType Directory -Force -Path $tempDir     | Out-Null
New-Item -ItemType Directory -Force -Path $OUTPUT_PATH | Out-Null

Copy-Item -Path (Join-Path $BASE_PATH '*') -Destination $tempDir -Recurse -Force

$wrDir = Join-Path $tempDir 'WebResources'
New-Item -ItemType Directory -Force -Path $wrDir | Out-Null

Write-Ok "Temp workspace: $tempDir"

# ── STEP 3: Prepare templates and patch solution.xml ─────────────────────────
Write-Info "Step 3/5  Preparing templates for $($cfg.Tables.Count) table(s)..."

$customXmlPath   = Join-Path $tempDir 'customizations.xml'
$solutionXmlPath = Join-Path $tempDir 'solution.xml'
$ctXmlPath       = Join-Path $tempDir '[Content_Types].xml'

$customTemplate  = [System.IO.File]::ReadAllText($customXmlPath)
$solutionContent = [System.IO.File]::ReadAllText($solutionXmlPath)

# Extract per-table template snippets from customizations.xml
$entityMatch = [regex]::Match($customTemplate, '(?s)(<Entity>.*?</Entity>)')
if (-not $entityMatch.Success) { throw 'Could not find <Entity> block in customizations.xml' }
$entityTemplate = $entityMatch.Value

$wrXmlMatch    = [regex]::Match($customTemplate, '(?s)(<WebResource>.*?</WebResource>)')
$wrXmlTemplate = if ($wrXmlMatch.Success) { $wrXmlMatch.Value } else { '' }

# Split customizations.xml wrapper so we can inject all entity/WR blocks later
$customBefore   = $customTemplate.Substring(0, $customTemplate.IndexOf('<Entities>') + '<Entities>'.Length)
$customAfterEnt = $customTemplate.Substring($customTemplate.IndexOf('</Entities>'))
$hasWrSection   = $customAfterEnt.Contains('<WebResources>')
if ($hasWrSection) {
    $customBetween = $customAfterEnt.Substring(0, $customAfterEnt.IndexOf('<WebResources>') + '<WebResources>'.Length)
    $customAfterWr = $customAfterEnt.Substring($customAfterEnt.IndexOf('</WebResources>'))
} else {
    $customBetween = $customAfterEnt
    $customAfterWr = ''
}

# Patch solution.xml: replace common tokens then rebuild RootComponents for ALL tables
$commonTokens = [ordered]@{
    '{{PUBLISHER_UNIQUE_NAME}}'  = $PublisherUniqueName
    '{{PUBLISHER_PREFIX}}'       = $PublisherPrefix
    '{{PUBLISHER_NAME}}'         = $PublisherName
    '{{SOLUTION_NAMESPACE}}'     = $Namespace
    '{{SOLUTION_NAME}}'          = $SolutionName
    '{{APP_NAME}}'               = $AppName
    '{{VERSION}}'                = $Version
    '{{OPTION_VALUE_PREFIX}}'    = "$OptionValuePrefix"
}
foreach ($kv in $commonTokens.GetEnumerator()) {
    $solutionContent = $solutionContent.Replace($kv.Key, $kv.Value)
}

$rootLines = $cfg.Tables | ForEach-Object {
    "      <RootComponent type=`"1`"  schemaName=`"$($_.SchemaName)`" behavior=`"0`" />"
    "      <RootComponent type=`"61`" schemaName=`"${PublisherPrefix}_$($_.SchemaName)`" behavior=`"0`" />"
}
$solutionContent = [regex]::Replace($solutionContent, '(?s)<RootComponents>.*?</RootComponents>',
    "<RootComponents>`n$($rootLines -join "`n")`n    </RootComponents>")

Write-FileUtf8 $solutionXmlPath $solutionContent
Write-Ok "solution.xml patched  ($($cfg.Tables.Count * 2) RootComponents: $($cfg.Tables.Count) entities + $($cfg.Tables.Count) WebResources)"

# ── STEP 4: foreach table → entity XML + WR XML + JS stub ────────────────────
Write-Info "Step 4/5  Processing all tables..."

$allEntityBlocks = [System.Collections.Generic.List[string]]::new()
$allWrXmlBlocks  = [System.Collections.Generic.List[string]]::new()
$allWrOverrides  = [System.Collections.Generic.List[string]]::new()

foreach ($table in $cfg.Tables) {
    $TableName = $table.SchemaName
    $TableCols = @($table.Columns | ForEach-Object { $_.Display })

    # Per-table GUIDs
    $FormGuid1    = New-GuidBraced
    $FormGuid2    = New-GuidBraced
    $WrGuidBare   = New-GuidBare
    $WrGuidBraced = '{' + $WrGuidBare + '}'

    # Column name map for this table ({{COLUMN_NAME_1}} .. {{COLUMN_NAME_18}})
    $colMap = @{}
    for ($i = 1; $i -le 18; $i++) {
        $colMap["{{COLUMN_NAME_$i}}"] = if ($i -le $TableCols.Count) { $TableCols[$i-1] } else { "$TableName Field $i" }
    }

    # All tokens for this table
    $tableTokens = [ordered]@{
        '{{PUBLISHER_UNIQUE_NAME}}'  = $PublisherUniqueName
        '{{PUBLISHER_PREFIX}}'       = $PublisherPrefix
        '{{PUBLISHER_NAME}}'         = $PublisherName
        '{{SOLUTION_NAMESPACE}}'     = $Namespace
        '{{SOLUTION_NAME}}'          = $SolutionName
        '{{TABLE_NAME}}'             = $TableName
        '{{APP_NAME}}'               = $AppName
        '{{TAB_NAME_1}}'             = "What's New"
        '{{VERSION}}'                = $Version
        '{{OPTION_VALUE_PREFIX}}'    = "$OptionValuePrefix"
        '{{FORM_GUID_1}}'            = $FormGuid1
        '{{FORM_GUID_2}}'            = $FormGuid2
        '<WebResourceId>{{WEB_RESOURCE_GUID}}</WebResourceId>' = "<WebResourceId>$WrGuidBraced</WebResourceId>"
        '{{WEB_RESOURCE_GUID}}'      = $WrGuidBare
    }

    # Generate entity XML block for this table
    $entityBlock = $entityTemplate
    foreach ($kv in $tableTokens.GetEnumerator()) { $entityBlock = $entityBlock.Replace($kv.Key, $kv.Value) }
    foreach ($kv in $colMap.GetEnumerator())       { $entityBlock = $entityBlock.Replace($kv.Key, $kv.Value) }
    $allEntityBlocks.Add($entityBlock)

    # Generate WebResource XML block for this table
    if ($wrXmlTemplate) {
        $wrXmlBlock = $wrXmlTemplate
        foreach ($kv in $tableTokens.GetEnumerator()) { $wrXmlBlock = $wrXmlBlock.Replace($kv.Key, $kv.Value) }
        foreach ($kv in $colMap.GetEnumerator())       { $wrXmlBlock = $wrXmlBlock.Replace($kv.Key, $kv.Value) }
        $allWrXmlBlocks.Add($wrXmlBlock)
    }

    # Track a Content_Types.xml Override per web resource file
    $allWrOverrides.Add("  <Override PartName=`"/WebResources/${PublisherPrefix}_${TableName}${WrGuidBare}`" ContentType=`"application/octet-stream`" />")

    # JS web-resource stub for this table
    $wrFileName = "${PublisherPrefix}_${TableName}${WrGuidBare}"
    $jsContent  = @"
/* $SolutionName - $TableName  |  Generated: $([System.DateTime]::Now.ToString('yyyy-MM-dd HH:mm')) */
var $Namespace = $Namespace || {};
$Namespace.$TableName = function (webAPI, userSettings, utils, name) {
    this._webAPI = webAPI; this._utils = utils; this._name = name;
};
$Namespace.$TableName.prototype.getLookupEntities = function () { return []; };
$Namespace.$TableName.prototype.getRecords = function (pageSize, pageNumber, sortDirection, nextCursor, queryId) {
    return Promise.resolve({ sortedRecordIds: [], totalResultCount: 0, nextCursor: null });
};
$Namespace.$TableName.prototype.destroy = function () {};
$Namespace.$TableName.Instance = { form_onload: function (executionContext) {} };
"@
    Write-FileUtf8 (Join-Path $wrDir $wrFileName) $jsContent
    Write-Ok "Table: $TableName  ($($TableCols.Count) cols)"
}

# Reassemble customizations.xml with all entity + WebResource blocks
$entitiesSection = "`n" + ($allEntityBlocks -join "`n") + "`n  "
if ($hasWrSection -and $allWrXmlBlocks.Count -gt 0) {
    $wrSection      = "`n    " + ($allWrXmlBlocks -join "`n    ") + "`n  "
    $finalCustomXml = $customBefore + $entitiesSection + $customBetween + $wrSection + $customAfterWr
} else {
    $finalCustomXml = $customBefore + $entitiesSection + $customBetween
}
Write-FileUtf8 $customXmlPath $finalCustomXml
Write-Ok "customizations.xml assembled  ($($allEntityBlocks.Count) entities)"

# Update [Content_Types].xml: remove old single Override, add one per web resource
if ($allWrOverrides.Count -gt 0) {
    $ctContent = [System.IO.File]::ReadAllText($ctXmlPath)
    $ctContent = $ctContent -replace '(?s)\s*<Override.*?/>', ''
    $ctContent = $ctContent.Replace('</Types>', ($allWrOverrides -join "`n") + "`n</Types>")
    Write-FileUtf8 $ctXmlPath $ctContent
    Write-Ok "[Content_Types].xml  ($($allWrOverrides.Count) overrides)"
}

# ── STEP 5: Package into ZIP ──────────────────────────────────────────────────
Write-Info 'Step 5/5  Packaging ZIP...'

$zipName = "${SolutionName}_${Version}.zip"
$zipPath = Join-Path $OUTPUT_PATH $zipName
if (Test-Path $zipPath) { Remove-Item $zipPath -Force }

Add-Type -Assembly System.IO.Compression.FileSystem | Out-Null
[System.IO.Compression.ZipFile]::CreateFromDirectory($tempDir, $zipPath)

$zipKb  = [Math]::Round((Get-Item $zipPath).Length / 1KB, 1)
Write-Ok "ZIP: $zipName  ($zipKb KB)"

}
catch {
    Write-Host ''
    Write-Host "  [ERR]  $($_.Exception.Message)" -ForegroundColor Red
    Write-Host "         $($_.ScriptStackTrace)"   -ForegroundColor DarkRed
    exit 1
}
finally {
    if ($null -ne $tempDir -and (Test-Path $tempDir)) {
        Remove-Item $tempDir -Recurse -Force -ErrorAction SilentlyContinue
        Write-Info 'Temp workspace deleted.'
    }
}

# ── Summary ───────────────────────────────────────────────────────────────────
$elapsed = [Math]::Round($START_TIME.Elapsed.TotalSeconds, 2)

Write-Host ''
Write-Host '  ============================================================' -ForegroundColor Green
Write-Host '   BUILD SUCCESSFUL' -ForegroundColor Green
Write-Host '  ============================================================' -ForegroundColor Green
Write-Host ''
Write-Host "  Output  : $zipPath"                    -ForegroundColor Cyan
Write-Host "  Name    : $SolutionName  v$Version"   -ForegroundColor Gray
Write-Host "  Tables  : $($cfg.Tables.Count)"        -ForegroundColor Gray
Write-Host "  Size    : $zipKb KB"                   -ForegroundColor Gray
Write-Host "  Elapsed : $elapsed s"                  -ForegroundColor Yellow
Write-Host ''
Write-Host '  Import via Power Platform CLI:' -ForegroundColor DarkCyan
Write-Host "    pac solution import --path `"$zipPath`"" -ForegroundColor White
Write-Host ''
