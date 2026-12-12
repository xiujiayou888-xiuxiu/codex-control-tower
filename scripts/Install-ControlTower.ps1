[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [ValidateNotNullOrEmpty()]
    [string]$TargetPath,
    [switch]$AuditOnly,
    [switch]$SimulateWriteFailure,
    [switch]$SimulateMissingRuntime
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# The .NET JSON reader preserves duplicate keys, primitive types and array boundaries on both PS editions.
function Read-ConfigTree([string]$Text) {
    $reader = [System.Runtime.Serialization.Json.JsonReaderWriterFactory]::CreateJsonReader(
        [Text.Encoding]::UTF8.GetBytes($Text), [System.Xml.XmlDictionaryReaderQuotas]::Max)
    try {
        $document = [System.Xml.XmlDocument]::new()
        $document.PreserveWhitespace = $true
        $document.Load($reader)
        return $document.DocumentElement
    }
    finally { $reader.Dispose() }
}

function Test-ConfigNode($Expected, $Actual) {
    $kind = $Expected.GetAttribute('type')
    if ($kind -cne $Actual.GetAttribute('type')) { return $false }
    if ($kind -notin 'object','array') { return [string]::Equals($Expected.InnerText, $Actual.InnerText, [StringComparison]::Ordinal) }
    if ($Expected.ChildNodes.Count -ne $Actual.ChildNodes.Count) { return $false }
    for ($i = 0; $i -lt $Expected.ChildNodes.Count; $i++) {
        $child = $Expected.ChildNodes[$i]
        if ($kind -eq 'object') {
            $matchesForKey = $Actual.SelectNodes($child.Name)
            if ($matchesForKey.Count -ne 1) { return $false }
            $other = $matchesForKey[0]
        }
        else { $other = $Actual.ChildNodes[$i] }
        if (-not (Test-ConfigNode $child $other)) { return $false }
    }
    return $true
}

function Assert-Templates {
    # A bad package must not certify itself by comparing a copy with its own template.
    $index = $configs['control-tower/dispatch-index.json']
    $routing = $configs['control-tower/model-routing.json']
    if (-not (Test-ConfigNode $index $index) -or -not (Test-ConfigNode $routing $routing) -or
        -not $index.SelectSingleNode("schema_version[@type='string' and .='control-tower.dispatch-index.v2']") -or
        -not $index.SelectSingleNode("project_state[@type='string' and .='LOCAL_SCAFFOLD']") -or
        -not $index.SelectSingleNode("dispatch_ready[@type='boolean' and .='false']") -or
        -not $index.SelectSingleNode("registration_required[@type='boolean' and .='true']") -or
        -not $index.SelectSingleNode("tasks[@type='array' and not(*)]") -or
        -not $routing.SelectSingleNode("schema_version[@type='string' and .='control-tower.model-routing.v2.1']") -or
        -not $routing.SelectSingleNode("contract_version[@type='string' and .='2.1']") -or
        -not $routing.SelectSingleNode("tiers/critical/risk_confirmation_required[@type='boolean' and .='true']")) {
        throw 'Invalid local scaffold templates. Check the package assets.'
    }
    foreach ($tier in 'light','standard','complex','critical') {
        if (-not $routing.SelectSingleNode("tiers/$tier[model[@type='string' and normalize-space()] and reasoning[@type='string' and normalize-space()]]")) {
            throw "Incomplete routing tier: $tier"
        }
    }
}

function Test-Scaffold {
    $missing = @()
    $conflicts = @()
    $valid = @()
    foreach ($name in $files.Keys) {
        $path = Join-Path $target $name
        if (-not (Test-Path -LiteralPath $path)) { $missing += $name; continue }
        $item = Get-Item -LiteralPath $path -Force
        if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "Linked file: $path" }
        $ok = -not $item.PSIsContainer
        if ($ok -and $configs.ContainsKey($name)) {
            $text = [IO.File]::ReadAllText($path)
            try { $ok = Test-ConfigNode $configs[$name] (Read-ConfigTree $text) }
            catch { $ok = $false }
        }
        elseif ($ok) { $ok = -not [string]::IsNullOrWhiteSpace([IO.File]::ReadAllText($path)) }
        if ($ok) { $valid += $path } else { $conflicts += $path }
    }
    return @{ missing = $missing; conflicts = $conflicts; valid = $valid }
}

function Assert-LocalDirectory([string]$Path) {
    if (Test-Path -LiteralPath $Path) {
        $item = Get-Item -LiteralPath $Path -Force
        if (-not $item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw "Expected a regular directory: $Path"
        }
    }
}

$created = [System.Collections.Generic.List[string]]::new()
$written = @{}
$result = [ordered]@{
    version = $null; control_tower_contract_version = '2.1'; target_path = $TargetPath
    audit_passed = $false; dispatch_ready = $false; registration_required = $true
    created = $created; reused = @(); rollback_performed = $false
}
$exitCode = 0
try {
    $packageRoot = Split-Path -Parent $PSScriptRoot
    $result.version = (Get-Content -LiteralPath (Join-Path $packageRoot 'skill.json') -Raw -Encoding UTF8 | ConvertFrom-Json).version
    if ($SimulateMissingRuntime -or $PSVersionTable.PSVersion -lt [version]'5.1') {
        throw 'Windows PowerShell 5.1 or newer is required.'
    }
    if ($PSVersionTable.PSVersion.Major -eq 5) { Add-Type -AssemblyName System.Runtime.Serialization }
    $target = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($TargetPath)
    $result.target_path = $target
    Assert-LocalDirectory $target
    Assert-LocalDirectory (Join-Path $target 'control-tower')

    $files = [ordered]@{
        'AGENTS.md' = "# Project instructions`n`n- Managed by Codex Control Tower $($result.version).`n"
        'PROJECT.md' = "# Project`n`nInitialized by Codex Control Tower $($result.version).`n"
        'STATUS.md' = "# Status`n`n- State: READY`n"
        'DECISIONS.md' = "# Decisions`n`n- Control Tower scaffold initialized.`n"
        'NEXT.md' = "# Next`n`n1. Define the first project task.`n"
    }
    $configs = @{}
    foreach ($asset in 'dispatch-index.json','model-routing.json') {
        $name = "control-tower/$asset"
        $files[$name] = [IO.File]::ReadAllText((Join-Path $packageRoot "assets/$asset"))
        $configs[$name] = Read-ConfigTree $files[$name]
    }

    Assert-Templates
    $plan = Test-Scaffold
    $result.reused = $plan.valid
    if ($AuditOnly) {
        $result.status = 'audited'
        $result.missing = $plan.missing
        $result.conflicts = $plan.conflicts
        $result.audit_passed = ($plan.missing.Count + $plan.conflicts.Count -eq 0)
        if (-not $result.audit_passed) { $exitCode = 2 }
    }
    elseif ($plan.conflicts.Count) {
        $result.status = 'conflict'
        $result.conflicts = $plan.conflicts
        $result.recovery = 'Review conflicting paths and any backup before retrying. Directories are left intact.'
        $backupRoot = Join-Path $target 'control-tower-backups'
        Assert-LocalDirectory $backupRoot
        foreach ($path in $plan.conflicts) {
            if (-not [IO.File]::Exists($path)) { continue }
            if (-not $result.Contains('backup_path')) {
                $result.backup_path = Join-Path $backupRoot ("conflict-" + [guid]::NewGuid())
            }
            $relative = $path.Substring($target.TrimEnd('\','/').Length).TrimStart('\','/')
            $destination = Join-Path $result.backup_path $relative
            [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($destination)) | Out-Null
            [IO.File]::Copy($path, $destination, $false)
        }
        $exitCode = 2
    }
    else {
        $writeNumber = 0
        foreach ($name in $plan.missing) {
            $path = Join-Path $target $name
            $parent = [IO.Path]::GetDirectoryName($path)
            if (-not [IO.Directory]::Exists($parent)) {
                [IO.Directory]::CreateDirectory($parent) | Out-Null
                $created.Add($parent)
            }
            $temporary = Join-Path $parent ('.ct-' + [guid]::NewGuid() + '.tmp')
            try {
                $bytes = [Text.Encoding]::UTF8.GetBytes($files[$name])
                [IO.File]::WriteAllBytes($temporary, $bytes)
                $writeNumber++
                if ($SimulateWriteFailure -and $writeNumber -eq 2) { throw 'Simulated write failure.' }
                [IO.File]::Move($temporary, $path)
                $written[$path] = $bytes
                $created.Add($path)
            }
            finally { if ([IO.File]::Exists($temporary)) { [IO.File]::Delete($temporary) } }
        }
        $check = Test-Scaffold
        if ($check.conflicts.Count -or $check.missing.Count) { throw 'Post-install audit failed.' }
        $result.status = 'installed'
        $result.audit_passed = $true
    }
}
catch {
    $result.status = 'failed'
    $result.error = $_.Exception.Message
    $result.recovery = 'Resolve the reported issue, then rerun on the same target. Use -AuditOnly to inspect first.'
    $result.rollback_incomplete = @()
    for ($i = $created.Count - 1; $i -ge 0; $i--) {
        $path = $created[$i]
        try {
            if (-not (Test-Path -LiteralPath $path)) { continue }
            if ([IO.File]::GetAttributes($path) -band [IO.FileAttributes]::ReparsePoint) { throw 'Linked path.' }
            if ($written.ContainsKey($path)) {
                if ([Convert]::ToBase64String([IO.File]::ReadAllBytes($path)) -cne [Convert]::ToBase64String($written[$path])) {
                    throw 'File changed after creation.'
                }
                [IO.File]::Delete($path)
            }
            else { [IO.Directory]::Delete($path, $false) }
            $result.rollback_performed = $true
        }
        catch { $result.rollback_incomplete += $path }
    }
    $exitCode = 1
}
$result | ConvertTo-Json -Depth 6 -Compress
exit $exitCode
