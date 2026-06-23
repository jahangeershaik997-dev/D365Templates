#Requires -Version 5.1
<#
.SYNOPSIS
    Creates a new D365 / Dataverse unmanaged solution package from the
    BaseSolution template by copying it and replacing placeholders.

.DESCRIPTION
    Prompts for solution metadata (or accepts parameters), copies the
    BaseSolution template, replaces every {{PLACEHOLDER}} token, generates
    fresh GUIDs for all forms and web resources, supports multiple tables,
    writes JS web-resource stubs, and packages everything into an importable
    ZIP under the Output folder.

.PARAMETER SolutionName
    Unique technical name (no spaces), e.g. LeadQualificationSolution.

.PARAMETER PublisherName
    Publisher display name, e.g. Contoso.

.PARAMETER PublisherPrefix
    2-8 char customization prefix, e.g. lqs.

.PARAMETER Version
    Solution version. Default 1.0.0.0.

.PARAMETER Tables
    Comma-separated table schema names, e.g. "lead,contact".

.PARAMETER ColumnsCsv
    Optional non-interactive column map:
      "lead:Name,Status,Score;contact:First Name,Last Name"

.PARAMETER AppName
    App display name shown on form headers. Defaults to SolutionName.

.PARAMETER Namespace
    JavaScript namespace. Defaults to SolutionName stripped of non-alphanumerics.

.EXAMPLE
    .\New-D365Solution.ps1
        Runs fully interactive.

.EXAMPLE
    .\New-D365Solution.ps1 -SolutionName LeadQual -PublisherName Contoso `
        -PublisherPrefix lqs -Tables "lead,contact" `
        -ColumnsCsv "lead:Name,Status,Score;contact:First Name,Last Name"
#>

[CmdletBinding()]
param(
    [string] $ConfigFile,
    [string] $SolutionName,
    [string] $PublisherName,
    [string] $PublisherPrefix,
    [string] $Version,
    [string] $Tables,
    [string] $ColumnsCsv,
    [string] $AppName,
    [string] $Namespace
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Add-Type -Assembly System.IO.Compression          | Out-Null   # ZipArchive / ZipArchiveMode
Add-Type -Assembly System.IO.Compression.FileSystem | Out-Null   # ZipFile

# ============================================================================
#  LOAD JSON CONFIG  (when -ConfigFile is supplied)
# ============================================================================
if ($ConfigFile) {
    if (-not (Test-Path -LiteralPath $ConfigFile)) {
        throw "Config file not found: $ConfigFile"
    }
    $cfg = Get-Content -LiteralPath $ConfigFile -Raw | ConvertFrom-Json

    function Get-CfgProp { param($Obj, $Name) if ($Obj.PSObject.Properties[$Name]) { $Obj.$Name } else { $null } }

    $cfgSolutionName    = Get-CfgProp $cfg 'SolutionName'
    $cfgPublisherName   = Get-CfgProp $cfg 'PublisherName'
    $cfgPublisherPrefix = Get-CfgProp $cfg 'PublisherPrefix'
    $cfgVersion         = Get-CfgProp $cfg 'Version'
    $cfgAppName         = Get-CfgProp $cfg 'AppName'
    $cfgNamespace       = Get-CfgProp $cfg 'Namespace'

    if (-not $SolutionName    -and $cfgSolutionName)    { $SolutionName    = $cfgSolutionName }
    if (-not $PublisherName   -and $cfgPublisherName)   { $PublisherName   = $cfgPublisherName }
    if (-not $PublisherPrefix -and $cfgPublisherPrefix) { $PublisherPrefix = $cfgPublisherPrefix }
    if (-not $Version         -and $cfgVersion)         { $Version         = $cfgVersion }
    if (-not $AppName         -and $cfgAppName)         { $AppName         = $cfgAppName }
    if (-not $Namespace       -and $cfgNamespace)       { $Namespace       = $cfgNamespace }
    # Auto-derive AppName / Namespace from SolutionName when absent from JSON.
    if (-not $AppName   -and $cfgSolutionName) { $AppName   = $cfgSolutionName }
    if (-not $Namespace -and $cfgSolutionName) { $Namespace = ($cfgSolutionName -replace '[^a-zA-Z0-9]','') }

    # Build Tables string and TableColumns hashtable from the rich JSON schema.
    # We store structured column info in script-scope so later steps can use it.
    if ($cfg.Tables -and $cfg.Tables.Count -gt 0 -and -not $Tables) {
        $Tables = ($cfg.Tables | ForEach-Object { $_.SchemaName }) -join ','
        # Pre-populate $script:JsonTableColumns with Display names (for template rendering)
        # and $script:JsonTableColumnDefs with full defs (Schema/Type/Required) for future use.
        $script:JsonTableColumns    = @{}
        $script:JsonTableColumnDefs = @{}
        foreach ($tbl in $cfg.Tables) {
            $key = $tbl.SchemaName.ToLower()
            $script:JsonTableColumns[$key]    = @($tbl.Columns | ForEach-Object { $_.Display })
            $script:JsonTableColumnDefs[$key] = $tbl.Columns
        }
    }
}

# ============================================================================
#  CONFIGURATION
# ============================================================================
$BASE_PATH   = 'C:\Users\jhang\D365Templates\BaseSolution'
$OUTPUT_PATH = 'C:\Users\jhang\D365Templates\Output'
$TEMP_ROOT   = 'C:\Users\jhang\D365Templates\Temp'
$TOTAL_STEPS = 7
$START_TIME  = Get-Date

# ============================================================================
#  UI HELPERS  (colors only - all glyphs ASCII for PS 5.1 safety)
# ============================================================================
function Write-Banner {
    Write-Host ''
    Write-Host '  ==================================================================' -ForegroundColor Cyan
    Write-Host '   D365 / DATAVERSE   SOLUTION   GENERATOR' -ForegroundColor White
    Write-Host '   New-D365Solution.ps1  -  Template-Based Builder' -ForegroundColor DarkCyan
    Write-Host '  ==================================================================' -ForegroundColor Cyan
}

function Write-Section {
    param([string]$Title)
    Write-Host ''
    Write-Host "  --[ $Title ]" -ForegroundColor DarkCyan -NoNewline
    Write-Host (' ' + ('-' * [Math]::Max(2, 50 - $Title.Length))) -ForegroundColor DarkGray
}

function Write-Step {
    param([int]$N, [string]$Msg)
    $pct  = [int](($N / $TOTAL_STEPS) * 100)
    $done = [int]($pct / 5)
    $bar  = ('#' * $done) + ('.' * (20 - $done))
    Write-Host ''
    Write-Host "  [$N/$TOTAL_STEPS] " -ForegroundColor DarkGray  -NoNewline
    Write-Host "[$bar] "              -ForegroundColor Yellow     -NoNewline
    Write-Host ("{0,3}%  " -f $pct)   -ForegroundColor DarkYellow -NoNewline
    Write-Host $Msg                   -ForegroundColor White
}

function Write-OK   { param([string]$M) Write-Host "        [OK]   $M" -ForegroundColor Green }
function Write-Info { param([string]$M) Write-Host "        [info] $M" -ForegroundColor Cyan }
function Write-Warn { param([string]$M) Write-Host "        [warn] $M" -ForegroundColor DarkYellow }
function Write-Err  { param([string]$M) Write-Host "        [ERR]  $M" -ForegroundColor Red }

function Read-Field {
    param([string]$Prompt, [string]$Default = '', [switch]$Required)
    $hint = if ($Default) { " [default: $Default]" } else { '' }
    Write-Host "    > ${Prompt}${hint}: " -ForegroundColor White -NoNewline
    $raw = Read-Host
    if ([string]::IsNullOrWhiteSpace($raw)) {
        if ($Default)  { return $Default }
        if ($Required) { throw "Required value '$Prompt' was empty." }
        return ''
    }
    return $raw.Trim()
}

# ============================================================================
#  GUID HELPERS
# ============================================================================
function New-GuidBare   { [System.Guid]::NewGuid().ToString('D') }
function New-GuidBraced { '{' + [System.Guid]::NewGuid().ToString('D') + '}' }

function Write-FileUtf8 {
    param([string]$Path, [string]$Content)
    # UTF-8 without BOM, .NET write so filenames with [ ] are safe
    [System.IO.File]::WriteAllText($Path, $Content, (New-Object System.Text.UTF8Encoding($false)))
}

$tempDir = $null

try {

# ============================================================================
#  BANNER
# ============================================================================
Write-Banner

# ============================================================================
#  VALIDATE TEMPLATE EXISTS
# ============================================================================
if (-not (Test-Path $BASE_PATH)) {
    throw "BaseSolution template not found at: $BASE_PATH"
}
foreach ($f in @('solution.xml', 'customizations.xml', '[Content_Types].xml')) {
    # -LiteralPath: the brackets in [Content_Types].xml are NOT wildcards
    if (-not (Test-Path -LiteralPath (Join-Path $BASE_PATH $f))) {
        throw "Template file missing: $f (in $BASE_PATH)"
    }
}

# ============================================================================
#  INPUT COLLECTION  (prompt only when not supplied as a parameter)
# ============================================================================
Write-Section 'Solution Identity'
if (-not $SolutionName)    { $SolutionName    = Read-Field 'Solution Name (unique, no spaces)'       -Required }
                           else { Write-Host "    > Solution Name        : $SolutionName" -ForegroundColor DarkGray }
if (-not $PublisherName)   { $PublisherName   = Read-Field 'Publisher Display Name'                  -Required }
                           else { Write-Host "    > Publisher Name       : $PublisherName" -ForegroundColor DarkGray }
if (-not $PublisherPrefix) { $PublisherPrefix = Read-Field 'Publisher Prefix (2-8 chars, e.g. lqs)' -Required }
                           else { Write-Host "    > Publisher Prefix     : $PublisherPrefix" -ForegroundColor DarkGray }
if (-not $Version)         { $Version         = Read-Field 'Version' -Default '1.0.0.0' }
                           else { Write-Host "    > Version              : $Version" -ForegroundColor DarkGray }

# Normalise / validate prefix
$PublisherPrefix = $PublisherPrefix.ToLower().Trim()
if ($PublisherPrefix -notmatch '^[a-z][a-z0-9]{1,7}$') {
    throw "Publisher prefix '$PublisherPrefix' is invalid. Use 2-8 chars, start with a letter, letters/digits only."
}

Write-Section 'Tables (Entities)'
if (-not $Tables) { $Tables = Read-Field 'Table names - comma-separated (e.g. lead,contact)' -Required }
                  else { Write-Host "    > Tables               : $Tables" -ForegroundColor DarkGray }
$TableNames = @($Tables -split ',' | ForEach-Object { $_.Trim().ToLower() } | Where-Object { $_ })
if ($TableNames.Count -eq 0) { throw "No valid table names were provided." }

# Parse pre-supplied columns from ColumnsCsv, if any
$TableColumns = @{}
if ($ColumnsCsv) {
    foreach ($seg in ($ColumnsCsv -split ';' | Where-Object { $_ })) {
        $kv = $seg -split ':', 2
        if ($kv.Count -eq 2) {
            $tname = $kv[0].Trim().ToLower()
            $TableColumns[$tname] = @($kv[1] -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
        }
    }
}

Write-Section 'Columns (per Table)'
# Merge JSON-sourced column display names (if any) into $TableColumns before prompting.
if ($script:JsonTableColumns) {
    foreach ($key in $script:JsonTableColumns.Keys) {
        if (-not $TableColumns.ContainsKey($key)) {
            $TableColumns[$key] = $script:JsonTableColumns[$key]
        }
    }
}
foreach ($t in $TableNames) {
    if ($TableColumns.ContainsKey($t)) {
        Write-Host "    > [$t] columns         : $($TableColumns[$t] -join ', ')" -ForegroundColor DarkGray
        continue
    }
    $colsRaw = Read-Field "Columns for [$t] - comma-separated (Enter for defaults)"
    if ([string]::IsNullOrWhiteSpace($colsRaw)) {
        $TableColumns[$t] = @()
    } else {
        $TableColumns[$t] = @($colsRaw -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
    }
}

Write-Section 'App & Namespace'
if (-not $AppName)   { $AppName   = Read-Field 'App Display Name (form headers)' -Default $SolutionName }
                     else { Write-Host "    > App Name             : $AppName" -ForegroundColor DarkGray }
if (-not $Namespace) { $Namespace = Read-Field 'JavaScript Namespace (e.g. LeadQual)' -Default (($SolutionName -replace '[^a-zA-Z0-9]','')) }
                     else { Write-Host "    > Namespace            : $Namespace" -ForegroundColor DarkGray }

# Derived values
$PublisherUniqueName = ($PublisherName -replace '[^a-zA-Z0-9]','').ToLower()
if ([string]::IsNullOrWhiteSpace($PublisherUniqueName)) { $PublisherUniqueName = 'publisher' }
if ($PublisherUniqueName.Length -gt 24) { $PublisherUniqueName = $PublisherUniqueName.Substring(0,24) }
$OptionValuePrefix = Get-Random -Minimum 10000 -Maximum 99999
$GeneratedDate     = Get-Date -Format 'yyyy-MM-dd HH:mm'
$RunId             = Get-Date -Format 'yyyyMMdd_HHmmss'

Write-Host ''
Write-Host '  --[ Derived values ]----------------------------------------' -ForegroundColor DarkGray
Write-Info "Publisher unique name : $PublisherUniqueName"
Write-Info "Option value prefix   : $OptionValuePrefix  (auto-generated)"
Write-Info "Tables to process     : $($TableNames -join ', ')"

# ============================================================================
#  STEP 1 - COPY BASE TEMPLATE INTO WORKSPACE
# ============================================================================
Write-Step 1 'Copying BaseSolution template into workspace'

$tempDir = Join-Path $TEMP_ROOT $RunId
if (Test-Path $tempDir) { Remove-Item $tempDir -Recurse -Force }
New-Item -ItemType Directory -Force -Path $tempDir     | Out-Null
New-Item -ItemType Directory -Force -Path $OUTPUT_PATH | Out-Null

# Copy template files (we will overwrite the 3 XML files with rendered output;
# copying first honours the "copy BaseSolution folder" requirement and brings
# along any extra assets the template may contain).
Copy-Item -Path (Join-Path $BASE_PATH '*') -Destination $tempDir -Recurse -Force
$wrDir = Join-Path $tempDir 'WebResources'
New-Item -ItemType Directory -Force -Path $wrDir | Out-Null

Write-OK "Workspace : $tempDir"
Write-OK "Copied template from : $BASE_PATH"

# Load template text
$solTemplate  = Get-Content (Join-Path $BASE_PATH 'solution.xml')       -Raw
$custTemplate = Get-Content (Join-Path $BASE_PATH 'customizations.xml') -Raw

# Extract the single <Entity> and <WebResource> template blocks (used as clone source)
$entStart = $custTemplate.IndexOf('<Entity>')
$entEnd   = $custTemplate.LastIndexOf('</Entity>')
if ($entStart -lt 0 -or $entEnd -lt 0) { throw "Could not locate <Entity> block in template." }
$entityTemplate = $custTemplate.Substring($entStart, ($entEnd + '</Entity>'.Length) - $entStart)

$wrStart = $custTemplate.IndexOf('<WebResource>')
$wrEnd   = $custTemplate.LastIndexOf('</WebResource>')
if ($wrStart -lt 0 -or $wrEnd -lt 0) { throw "Could not locate <WebResource> block in template." }
$wrTemplate = $custTemplate.Substring($wrStart, ($wrEnd + '</WebResource>'.Length) - $wrStart)

# ============================================================================
#  STEP 2 - GENERATE GUIDs FOR EVERY COMPONENT
# ============================================================================
Write-Step 2 'Generating GUIDs for all components'

$GuidMap = @{}
foreach ($t in $TableNames) {
    $GuidMap[$t] = @{
        Form1  = New-GuidBraced   # multisession form id (XML wants braces)
        Form2  = New-GuidBraced   # interactive  form id
        WrBare = New-GuidBare     # web resource id, used bare in filename
    }
    Write-OK "$t -> form1=$($GuidMap[$t].Form1)  wr=$($GuidMap[$t].WrBare)"
}

# ============================================================================
#  STEP 3 - RENDER solution.xml
# ============================================================================
Write-Step 3 'Rendering solution.xml'

# Build RootComponents (2 lines per table)
$rootLines = foreach ($t in $TableNames) {
    "      <RootComponent type=`"1`"  schemaName=`"$t`" behavior=`"1`" />`r`n" +
    "      <RootComponent type=`"61`" schemaName=`"${PublisherPrefix}_$t`" behavior=`"0`" />"
}
$rootBlock = ($rootLines -join "`r`n")

# Splice RootComponents inner content
$rcOpen  = $solTemplate.IndexOf('<RootComponents>')
$rcClose = $solTemplate.IndexOf('</RootComponents>')
if ($rcOpen -ge 0 -and $rcClose -ge 0) {
    $before = $solTemplate.Substring(0, $rcOpen + '<RootComponents>'.Length)
    $after  = $solTemplate.Substring($rcClose)
    $solTemplate = "$before`r`n$rootBlock`r`n    $after"
}

# Scalar replacements
$solOut = $solTemplate
$solOut = $solOut.Replace('{{SOLUTION_NAME}}',          $SolutionName)
$solOut = $solOut.Replace('{{VERSION}}',                $Version)
$solOut = $solOut.Replace('{{PUBLISHER_NAME}}',         $PublisherName)
$solOut = $solOut.Replace('{{PUBLISHER_UNIQUE_NAME}}',  $PublisherUniqueName)
$solOut = $solOut.Replace('{{PUBLISHER_PREFIX}}',       $PublisherPrefix)
$solOut = $solOut.Replace('{{OPTION_VALUE_PREFIX}}',    "$OptionValuePrefix")
# Any leftover {{TABLE_NAME}} in template (single-table default) is now gone
# because RootComponents was fully rebuilt; safety replace with first table:
$solOut = $solOut.Replace('{{TABLE_NAME}}',             $TableNames[0])

Write-FileUtf8 (Join-Path $tempDir 'solution.xml') $solOut
Write-OK "solution.xml ($([Math]::Round(($solOut.Length/1KB),1)) KB, $($TableNames.Count) root component pair(s))"

# ============================================================================
#  STEP 4 - RENDER customizations.xml
# ============================================================================
Write-Step 4 'Rendering customizations.xml'

function Expand-EntityBlock {
    param([string]$Template, [string]$Table, [string[]]$Columns)

    $blk = $Template

    # Per-table GUIDs
    $blk = $blk.Replace('{{FORM_GUID_1}}', $GuidMap[$Table].Form1)
    $blk = $blk.Replace('{{FORM_GUID_2}}', $GuidMap[$Table].Form2)

    # Scalar tokens
    $blk = $blk.Replace('{{TABLE_NAME}}',        $Table)
    $blk = $blk.Replace('{{PUBLISHER_PREFIX}}',  $PublisherPrefix)
    $blk = $blk.Replace('{{SOLUTION_NAMESPACE}}',$Namespace)
    $blk = $blk.Replace('{{SOLUTION_NAME}}',     $SolutionName)
    $blk = $blk.Replace('{{APP_NAME}}',          $AppName)
    $blk = $blk.Replace('{{TAB_NAME_1}}',        "What's New")

    # Columns 1..18 -> provided value or generated default
    for ($i = 1; $i -le 18; $i++) {
        $val = if ($i -le $Columns.Count) { $Columns[$i - 1] } else { "$Table Field $i" }
        $blk = $blk.Replace("{{COLUMN_NAME_$i}}", $val)
    }
    return $blk
}

function Expand-WebResourceBlock {
    param([string]$Template, [string]$Table)
    $bare   = $GuidMap[$Table].WrBare
    $braced = '{' + $bare + '}'
    $blk = $Template
    # WebResourceId wants braces; FileName uses bare guid
    $blk = $blk.Replace('<WebResourceId>{{WEB_RESOURCE_GUID}}</WebResourceId>', "<WebResourceId>$braced</WebResourceId>")
    $blk = $blk.Replace('{{WEB_RESOURCE_GUID}}', $bare)
    $blk = $blk.Replace('{{TABLE_NAME}}',        $Table)
    $blk = $blk.Replace('{{PUBLISHER_PREFIX}}',  $PublisherPrefix)
    $blk = $blk.Replace('{{SOLUTION_NAME}}',     $SolutionName)
    return $blk
}

# Render per-table blocks
$entityBlocks = foreach ($t in $TableNames) { Expand-EntityBlock      -Template $entityTemplate -Table $t -Columns $TableColumns[$t] }
$wrBlocks     = foreach ($t in $TableNames) { Expand-WebResourceBlock -Template $wrTemplate     -Table $t }

# Splice rendered Entity blocks back into customizations template
$custOut = $custTemplate
$entJoined = ($entityBlocks -join "`r`n")
$custOut = $custOut.Substring(0, $entStart) + $entJoined + $custOut.Substring($entEnd + '</Entity>'.Length)

# Recompute WebResource span on the now-modified string
$wrStart2 = $custOut.IndexOf('<WebResource>')
$wrEnd2   = $custOut.LastIndexOf('</WebResource>')
$wrJoined = ($wrBlocks -join "`r`n")
$custOut  = $custOut.Substring(0, $wrStart2) + $wrJoined + $custOut.Substring($wrEnd2 + '</WebResource>'.Length)

Write-FileUtf8 (Join-Path $tempDir 'customizations.xml') $custOut
Write-OK "customizations.xml ($([Math]::Round(($custOut.Length/1KB),1)) KB)"
foreach ($t in $TableNames) { Write-Info "entity: $t  ($($TableColumns[$t].Count) named columns)" }

# Guard: warn if any placeholder leaked through
$leftover = @([regex]::Matches($custOut + $solOut, '\{\{[A-Z_0-9]+\}\}') | ForEach-Object { $_.Value } | Sort-Object -Unique)
if ($leftover.Count -gt 0) { Write-Warn "Unreplaced placeholders: $($leftover -join ', ')" }
else { Write-OK 'All placeholders replaced.' }

# ============================================================================
#  STEP 5 - RENDER [Content_Types].xml
# ============================================================================
Write-Step 5 'Rendering [Content_Types].xml'

$overrides = foreach ($t in $TableNames) {
    $bare = $GuidMap[$t].WrBare
    "  <Override PartName=`"/WebResources/${PublisherPrefix}_${t}${bare}`" ContentType=`"application/octet-stream`" />"
}
$ctXml = @"
<?xml version="1.0" encoding="utf-8"?>
<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
  <Default Extension="xml" ContentType="application/octet-stream" />
$($overrides -join "`r`n")
</Types>
"@
Write-FileUtf8 (Join-Path $tempDir '[Content_Types].xml') $ctXml
Write-OK '[Content_Types].xml written'

# ============================================================================
#  STEP 6 - WRITE WEBRESOURCE JS STUBS
# ============================================================================
Write-Step 6 'Writing WebResource JavaScript stubs'

foreach ($t in $TableNames) {
    $bare     = $GuidMap[$t].WrBare
    $fileName = "${PublisherPrefix}_${t}${bare}"   # matches <FileName> + Override
    $js = @"
// =============================================================
//  $SolutionName  -  $t  Web Resource
//  Generated : $GeneratedDate
//  Replace this stub with your actual implementation.
// =============================================================
/* global Xrm */

var $Namespace = $Namespace || {};

$Namespace.$t = function (webAPI, userSettings, utils, name) {
    this._webAPI = webAPI;
    this._utils  = utils;
    this._name   = name;
};

// Entity logical names this record source can supply.
$Namespace.$t.prototype.getLookupEntities = function () {
    return [];
};

// Fetch a page of records for the Timeline.
$Namespace.$t.prototype.getRecords = function (pageSize, pageNumber, sortDirection, nextCursor, queryId) {
    return Promise.resolve({
        sortedRecordIds  : [],
        totalResultCount : 0,
        nextCursor       : null
    });
};

$Namespace.$t.prototype.destroy = function () {};

// Form onload entry point wired up by customizations.xml
$Namespace.$t.Instance = {
    form_onload: function (executionContext) {
        // TODO: initialize form logic here
    }
};
"@
    Write-FileUtf8 (Join-Path $wrDir $fileName) $js
    Write-OK "WebResources\$fileName"
}

# ============================================================================
#  STEP 7 - PACKAGE ZIP
# ============================================================================
Write-Step 7 'Packaging into ZIP'

$zipName = "${SolutionName}_${Version}.zip"
$zipPath = Join-Path $OUTPUT_PATH $zipName
if (Test-Path $zipPath) { Remove-Item $zipPath -Force }

# Pack manually so entry names use FORWARD slashes. Windows .NET Framework's
# ZipFile.CreateFromDirectory writes backslash separators, which Power Platform's
# solution importer will not match against the forward-slash <FileName> paths.
$opt    = [System.IO.Compression.CompressionLevel]::Optimal
$zStream = [System.IO.Compression.ZipFile]::Open($zipPath, [System.IO.Compression.ZipArchiveMode]::Create)
try {
    # Enumerate all files under the workspace; build forward-slash relative names.
    $files = Get-ChildItem -LiteralPath $tempDir -Recurse -File
    foreach ($file in $files) {
        $rel = $file.FullName.Substring($tempDir.Length).TrimStart('\','/').Replace('\','/')
        $entry  = $zStream.CreateEntry($rel, $opt)
        $inS    = [System.IO.File]::OpenRead($file.FullName)
        $outS   = $entry.Open()
        try { $inS.CopyTo($outS) } finally { $outS.Dispose(); $inS.Dispose() }
    }
} finally {
    $zStream.Dispose()
}

$zipKb   = [Math]::Round((Get-Item $zipPath).Length / 1KB, 1)
$elapsed = [Math]::Round(((Get-Date) - $START_TIME).TotalSeconds, 1)
Write-OK "ZIP created ($zipKb KB)"

# ============================================================================
#  SUMMARY
# ============================================================================
Write-Host ''
Write-Host '  ==================================================================' -ForegroundColor Green
Write-Host '                       BUILD SUCCESSFUL' -ForegroundColor Green
Write-Host '  ==================================================================' -ForegroundColor Green
Write-Host ''
Write-Host '  Output ZIP' -ForegroundColor White
Write-Host "    $zipPath" -ForegroundColor Cyan
Write-Host ''
Write-Host '  Solution details' -ForegroundColor White
Write-Host "    Name      : $SolutionName  v$Version" -ForegroundColor Gray
Write-Host "    Publisher : $PublisherName  (prefix: $PublisherPrefix)" -ForegroundColor Gray
Write-Host "    Tables    : $($TableNames -join ', ')" -ForegroundColor Gray
Write-Host "    Size      : $zipKb KB" -ForegroundColor Gray
Write-Host "    Elapsed   : $elapsed s" -ForegroundColor Gray
Write-Host ''
Write-Host '  ---- How to import -----------------------------------------------' -ForegroundColor DarkCyan
Write-Host ''
Write-Host '  Power Platform Maker Portal (recommended):' -ForegroundColor Yellow
Write-Host '    1. Go to  make.powerapps.com' -ForegroundColor White
Write-Host '    2. Pick your target environment (top-right selector)' -ForegroundColor White
Write-Host '    3. Solutions  >  Import solution  >  Browse' -ForegroundColor White
Write-Host "    4. Select    $zipName" -ForegroundColor Cyan
Write-Host '    5. Next  >  Import  (wait ~30 seconds)' -ForegroundColor White
Write-Host ''
Write-Host '  Power Platform CLI (pac):' -ForegroundColor Yellow
Write-Host "    pac solution import --path `"$zipPath`"" -ForegroundColor Cyan
Write-Host ''
Write-Host '  Next steps after import:' -ForegroundColor Yellow
Write-Host '    - Open each table in the Form Designer and bind field cells' -ForegroundColor White
Write-Host '    - Replace stub JS under WebResources with real logic' -ForegroundColor White
Write-Host '    - Publish all customizations' -ForegroundColor White
Write-Host ''

}
catch {
    Write-Host ''
    Write-Err "Script failed: $($_.Exception.Message)"
    Write-Err $_.ScriptStackTrace
    exit 1
}
finally {
    if ($null -ne $tempDir -and (Test-Path $tempDir)) {
        Remove-Item $tempDir -Recurse -Force -ErrorAction SilentlyContinue
        Write-Info 'Temp workspace cleaned up.'
    }
}
