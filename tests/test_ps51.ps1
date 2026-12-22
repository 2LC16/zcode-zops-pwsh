# zops PS 5.1 compatibility gate (round-21).
# 1) real-5.1 parser: server.ps1 and test_stdio.ps1 must parse with 0 errors
# 2) PS7-only syntax/capability blacklist scan over the same files
# 3) full test_stdio.ps1 run under the REAL Windows PowerShell 5.1 engine
# Run: C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\test_ps51.ps1
# Pure ASCII on purpose: PS 5.1 parses BOM-less .ps1 as ANSI/GBK.
param([string]$ParseOnly = '')
$ErrorActionPreference = 'Stop'

if ($ParseOnly -ne '') {
    # executed under the real 5.1: parse the target file, report the error count
    $tokens = $null
    $errs = $null
    [void][System.Management.Automation.Language.Parser]::ParseFile($ParseOnly, [ref]$tokens, [ref]$errs)
    Write-Output ('PARSE_ERRORS=' + $errs.Count)
    foreach ($e in $errs) {
        $ln = 0
        if ($null -ne $e.Extent) { $ln = $e.Extent.StartLineNumber }
        Write-Output ('  line ' + $ln + ': ' + $e.Message)
    }
    if ($errs.Count -gt 0) { exit 1 } else { exit 0 }
}

$root = Split-Path $PSScriptRoot -Parent
$server = Join-Path $root 'mcp\server.ps1'
$suite = Join-Path $PSScriptRoot 'test_stdio.ps1'
$pass = 0; $fail = 0
function Assert([string]$name, [bool]$cond, [string]$detail) {
    if ($cond) { $script:pass++; Write-Output ('PASS  ' + $name) }
    else { $script:fail++; Write-Output ('FAIL  ' + $name + ' :: ' + $detail) }
}

# locate the real Windows PowerShell 5.1 (PATH 'powershell' may be pwsh 7)
$ps51 = Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\powershell.exe'
if (-not [System.IO.File]::Exists($ps51)) {
    Write-Output ('FAIL  real Windows PowerShell 5.1 not found at ' + $ps51)
    exit 1
}
$ver = ''
try { $ver = ([string](& $ps51 -NoProfile -NonInteractive -Command '$PSVersionTable.PSVersion.ToString()')).Trim() } catch { $ver = '' }
Assert 'real 5.1 engine resolved' ($ver -match '^5\.1\.') ('version: ' + $ver + ' exe: ' + $ps51)

# 1) real-5.1 parser check on both files
foreach ($target in @($server, $suite)) {
    $name = Split-Path $target -Leaf
    $out = ''
    try { $out = (& $ps51 -NoProfile -ExecutionPolicy Bypass -File $PSCommandPath -ParseOnly $target | Out-String) } catch { $out = 'THREW: ' + $_.Exception.Message }
    $m = [regex]::Match($out, 'PARSE_ERRORS=(\d+)')
    $n = if ($m.Success) { [int]$m.Groups[1].Value } else { -1 }
    Assert ('5.1 parser: ' + $name + ' parses clean') (($n -eq 0) -and ($out -notmatch 'THREW')) ($out.Trim())
}

# 2) PS7-only syntax / capability blacklist. Heuristic scan: these tokens may
#    legitimately appear inside string literals or comments, so every hit is
#    reported as a FAIL for review instead of being assumed benign.
$blacklist = @(
    @('?? operator', '\?\?'),
    @('?. operator', '\?\.'),
    @('-AsArray', '-AsArray\b'),
    @('-AsByteStream', '-AsByteStream\b'),
    @('-AsHashtable', '-AsHashtable\b'),
    @('Join-String', '\bJoin-String\b'),
    @('-Parallel', '-Parallel\b'),
    @('$IsWindows', '\$IsWindows\b'),
    @('GetRelativePath', '\bGetRelativePath\b'),
    @('-AdditionalChildPath', '-AdditionalChildPath\b')
)
foreach ($target in @($server, $suite)) {
    $name = Split-Path $target -Leaf
    $text = [System.IO.File]::ReadAllText($target)
    foreach ($b in $blacklist) {
        $hit = $false
        try { $hit = [regex]::IsMatch($text, $b[1]) } catch {}
        Assert ('blacklist: ' + $name + ' no ' + $b[0]) (-not $hit) ('pattern: ' + $b[1])
    }
}

# 3) full stdio suite under the real 5.1 engine. PATH is stripped of every dir
#    whose powershell.exe is not the real 5.1 (no probing of shims - a pwsh7
#    powershell.exe launch can trip host policy); ZOPS_TEST_PSEXE pins the
#    child powershell launches inside the suite to the 5.1 exe.
$oldPath = $env:PATH
$oldPsExe = $env:ZOPS_TEST_PSEXE
try {
    $kept = @()
    foreach ($dir in ($oldPath -split ';')) {
        if ($dir.Trim() -eq '') { continue }
        $cand = Join-Path $dir 'powershell.exe'
        if ([System.IO.File]::Exists($cand) -and ($cand -ine $ps51)) { continue }
        $kept += $dir
    }
    $env:PATH = ($kept -join ';')
    $env:ZOPS_TEST_PSEXE = $ps51
    $out = ''
    try { $out = (& $ps51 -NoProfile -ExecutionPolicy Bypass -File $suite | Out-String) } catch { $out = 'THREW: ' + $_.Exception.Message }
    $m = [regex]::Match($out, 'zops stdio tests: (\d+) passed, (\d+) failed')
    $sp = if ($m.Success) { [int]$m.Groups[1].Value } else { -1 }
    $sf = if ($m.Success) { [int]$m.Groups[2].Value } else { -1 }
    if ($sf -ne 0 -or $sp -lt 1) { Write-Output ($out.Substring([Math]::Max(0, $out.Length - 1800))) }
    Assert 'suite under real 5.1: all green' (($sp -ge 1) -and ($sf -eq 0)) ('passed=' + $sp + ' failed=' + $sf)
} finally {
    $env:PATH = $oldPath
    $env:ZOPS_TEST_PSEXE = $oldPsExe
}

Write-Output ''
Write-Output ('zops ps51 tests: ' + $pass + ' passed, ' + $fail + ' failed')
if ($fail -gt 0) { exit 1 } else { exit 0 }
