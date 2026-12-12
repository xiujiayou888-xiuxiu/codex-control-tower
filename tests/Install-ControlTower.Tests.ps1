$ErrorActionPreference = 'Stop'
$installer = Join-Path $PSScriptRoot '..\scripts\Install-ControlTower.ps1'
$sandbox = Join-Path ([System.IO.Path]::GetTempPath()) ("codex-control-tower-tests-" + [guid]::NewGuid())
New-Item -ItemType Directory -Path $sandbox | Out-Null

function Invoke-Installer([string]$Path, [switch]$SimulateWriteFailure, [switch]$SimulateMissingRuntime, [switch]$AuditOnly, [int]$ExpectedExit = 0) {
    $output = & $installer -TargetPath $Path -SimulateMissingRuntime:$SimulateMissingRuntime -SimulateWriteFailure:$SimulateWriteFailure -AuditOnly:$AuditOnly
    if ($LASTEXITCODE -ne $ExpectedExit) { throw "Expected exit $ExpectedExit, got $LASTEXITCODE. $output" }
    return ($output | ConvertFrom-Json)
}

try {
    $fresh = Join-Path $sandbox 'fresh'
    $emptyAudit = Invoke-Installer $fresh -AuditOnly -ExpectedExit 2
    if ($emptyAudit.audit_passed -or $emptyAudit.missing.Count -ne 7 -or (Test-Path -LiteralPath $fresh)) { throw 'Audit must report missing files without initializing a directory.' }
    $first = Invoke-Installer $fresh
    if ($first.status -ne 'installed' -or -not $first.audit_passed) { throw 'Fresh install must pass audit.' }
    foreach ($name in 'AGENTS.md','PROJECT.md','STATUS.md','DECISIONS.md','NEXT.md','control-tower\dispatch-index.json','control-tower\model-routing.json') {
        if (-not (Test-Path -LiteralPath (Join-Path $fresh $name))) { throw "Missing managed file: $name" }
    }
    $index = Get-Content -Raw -LiteralPath (Join-Path $fresh 'control-tower\dispatch-index.json') | ConvertFrom-Json
    $routing = Get-Content -Raw -LiteralPath (Join-Path $fresh 'control-tower\model-routing.json') | ConvertFrom-Json
    if ($index.schema_version -ne 'control-tower.dispatch-index.v2' -or $index.dispatch_ready -or -not $index.registration_required) { throw 'Install must not claim unregistered scaffolds are dispatch-ready.' }
    if ($routing.schema_version -ne 'control-tower.model-routing.v2.1' -or $routing.contract_version -ne '2.1' -or $routing.tiers.critical.reasoning -ne 'xhigh') { throw 'Install must emit the V2.1 routing contract.' }
    $second = Invoke-Installer $fresh
    if ($second.status -ne 'installed' -or $second.created.Count -ne 0 -or -not $second.audit_passed) { throw 'Repeat install must be idempotent.' }

    $manifest = Get-Content -LiteralPath (Join-Path $PSScriptRoot '../skill.json') -Raw | ConvertFrom-Json
    if ($first.version -ne $manifest.version -or $first.control_tower_contract_version -ne '2.1') { throw 'Version mismatch.' }
    $memory = Join-Path $fresh 'STATUS.md'
    [IO.File]::WriteAllText($memory, "User progress`r`n", [Text.Encoding]::Unicode)
    $indexPath = Join-Path $fresh 'control-tower/dispatch-index.json'
    $reordered = '{"tasks":[],"registration_required":true,"dispatch_ready":false,"project_state":"LOCAL_SCAFFOLD","schema_version":"control-tower.dispatch-index.v2"}'
    [IO.File]::WriteAllText($indexPath, $reordered)
    $before = Get-ChildItem -LiteralPath $fresh -Recurse -File | Get-FileHash
    foreach ($engine in (Get-Command -Name 'pwsh.exe','powershell.exe' -ErrorAction SilentlyContinue)) {
        $json = & $engine.Source -NoProfile -NonInteractive -File $installer -TargetPath $fresh
        $result = $json | ConvertFrom-Json
        if ($LASTEXITCODE -ne 0 -or -not $result.audit_passed -or $result.reused.Count -ne 7 -or $result.created.Count -ne 0) { throw "Cross-process reuse failed on $($engine.Name): $json" }
        Write-Output "PASS: $($engine.Name) cross-process reuse."
    }
    $audit = Invoke-Installer $fresh -AuditOnly
    if ($audit.status -ne 'audited' -or -not $audit.audit_passed -or $audit.created.Count) { throw 'Valid scaffold must pass read-only audit.' }
    $after = Get-ChildItem -LiteralPath $fresh -Recurse -File | Get-FileHash
    if (Compare-Object $before $after -Property Path,Hash) { throw 'Reinstall or audit changed file bytes.' }

    $badPackage = Join-Path $sandbox 'package'
    New-Item -ItemType Directory -Path $badPackage | Out-Null
    foreach ($part in 'assets','scripts','skill.json') {
        Copy-Item -LiteralPath (Join-Path $PSScriptRoot "../$part") -Destination $badPackage -Recurse
    }
    $template = Join-Path $badPackage 'assets/model-routing.json'
    [IO.File]::WriteAllText($template, [IO.File]::ReadAllText($template).Replace('"risk_confirmation_required": true','"risk_confirmation_required": false'))
    $unsafeTarget = Join-Path $sandbox 'unsafe'
    $unsafe = & (Join-Path $badPackage 'scripts/Install-ControlTower.ps1') -TargetPath $unsafeTarget | ConvertFrom-Json
    if ($LASTEXITCODE -ne 1 -or $unsafe.error -notlike 'Invalid local scaffold templates*' -or (Test-Path -LiteralPath $unsafeTarget)) { throw 'Reject unsafe package before target creation.' }

    $collision = Join-Path $sandbox 'collision'
    New-Item -ItemType Directory -Path (Join-Path $collision 'STATUS.md') | Out-Null
    [IO.File]::WriteAllText((Join-Path $collision 'NEXT.md'), '   ')
    $blocked = Invoke-Installer $collision -ExpectedExit 2
    if ($blocked.conflicts.Count -ne 2 -or $blocked.created.Count -or -not (Test-Path -LiteralPath (Join-Path $collision 'STATUS.md') -PathType Container)) { throw 'Empty documents and directory collisions must stop initialization.' }

    $conflict = Join-Path $sandbox 'conflict'
    New-Item -ItemType Directory -Path (Join-Path $conflict 'control-tower') | Out-Null
    $userFile = Join-Path $conflict 'PROJECT.md'
    [IO.File]::WriteAllText($userFile, 'user data')
    $badIndex = Join-Path $conflict 'control-tower/dispatch-index.json'
    foreach ($bad in @('{', $reordered.Replace('false','true'), $reordered.Replace('false','"false"'), $reordered.Replace('[]','{}'), $reordered.Replace('[]','[1]'), $reordered.Replace('[]','[],"tasks":[]'))) {
        [IO.File]::WriteAllText($badIndex, $bad)
        $badAudit = Invoke-Installer $conflict -AuditOnly -ExpectedExit 2
        if ($badAudit.audit_passed -or $badAudit.conflicts.Count -ne 1 -or $badAudit.conflicts[0] -ne $badIndex -or (Test-Path -LiteralPath (Join-Path $conflict 'control-tower-backups'))) { throw "Audit accepted or backed up invalid index: $bad" }
    }
    $conflictResult = Invoke-Installer $conflict -ExpectedExit 2
    $copy = Join-Path $conflictResult.backup_path 'control-tower/dispatch-index.json'
    if ($conflictResult.status -ne 'conflict' -or [IO.File]::ReadAllText($userFile) -ne 'user data' -or [IO.File]::ReadAllText($badIndex) -cne $bad -or [IO.File]::ReadAllText($copy) -cne $bad -or (Test-Path -LiteralPath (Join-Path $conflict 'NEXT.md'))) { throw 'Back up the actual conflict before any scaffold write.' }

    # Model a stopped run with one published file and an unfinished, unpublished sibling.
    $partial = Join-Path $sandbox 'partial project'
    New-Item -ItemType Directory -Path $partial | Out-Null
    Copy-Item -LiteralPath $userFile -Destination $partial
    $orphan = Join-Path $partial '.ct-interrupted.tmp'
    [IO.File]::WriteAllText($orphan,'partial')
    $rolledBack = Invoke-Installer $partial -SimulateWriteFailure -ExpectedExit 1
    if (-not $rolledBack.rollback_performed -or $rolledBack.rollback_incomplete.Count -or @(Get-ChildItem -LiteralPath $partial -Force).Count -ne 2) { throw 'Rollback must retain pre-existing files only.' }
    $resume = Invoke-Installer $partial
    if (-not $resume.audit_passed -or $resume.reused.Count -ne 1 -or [IO.File]::ReadAllText((Join-Path $partial 'PROJECT.md')) -cne 'user data' -or [IO.File]::ReadAllText($orphan) -cne 'partial') { throw 'Resume must fill gaps without changing existing data.' }

    $failed = Join-Path $sandbox 'failed'
    $failureResult = Invoke-Installer $failed -SimulateWriteFailure -ExpectedExit 1
    if ($failureResult.status -ne 'failed' -or -not $failureResult.rollback_performed -or (Test-Path -LiteralPath $failed)) { throw 'Write failure must roll back the new target.' }
    $runtimeMissing = Join-Path $sandbox 'runtime-missing'
    $runtimeResult = Invoke-Installer $runtimeMissing -SimulateMissingRuntime -ExpectedExit 1
    if ($runtimeResult.status -ne 'failed' -or $runtimeResult.rollback_performed -or (Test-Path -LiteralPath $runtimeMissing)) { throw 'Missing runtime must stop before writing.' }
    'PASS: fresh install, idempotence, read-only audit, config conflicts, memory preservation, resume, rollback, and runtime preflight.'
    exit 0
}
finally {
    if (Test-Path -LiteralPath $sandbox) { Remove-Item -LiteralPath $sandbox -Recurse -Force }
}
