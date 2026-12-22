# zops stdio end-to-end tests.
# Design: build ALL JSON-RPC requests into one file, feed them to mcp/server.ps1 via
# stdin redirect, capture stdout/stderr to files, then assert on the response lines by id.
# This avoids live-pipe deadlocks and PS 5.1 threading limits entirely.
# Pure ASCII on purpose: PS 5.1 parses BOM-less .ps1 as ANSI/GBK. Non-ASCII text is
# built from Unicode code points and sent as \uXXXX JSON escapes.
# Run: powershell -NoProfile -ExecutionPolicy Bypass -File tests\test_stdio.ps1
$ErrorActionPreference = 'Stop'
$server = if ($env:ZOPS_TEST_SERVER) { $env:ZOPS_TEST_SERVER } else { Join-Path $PSScriptRoot '..\mcp\server.ps1' }
# PS 5.1 hardening: child powershell used for stub / server / sleeper launches.
# Default 'powershell'; override with ZOPS_TEST_PSEXE (the 5.1 gate sets it to
# the real 5.1 exe, since PATH 'powershell' may be a policy-restricted pwsh7).
$psExe = if ($env:ZOPS_TEST_PSEXE) { $env:ZOPS_TEST_PSEXE } else { 'powershell' }
$pass = 0; $fail = 0

function JsonU([string]$s) {
    $sb = New-Object System.Text.StringBuilder
    foreach ($ch in $s.ToCharArray()) {
        $c = [int]$ch
        if ($c -gt 126) { [void]$sb.Append(('\u' + ('{0:x4}' -f $c))) } else { [void]$sb.Append($ch) }
    }
    return $sb.ToString()
}
function JsonEsc([string]$s) {
    # proper JSON string escaping: backslash and quote first, then non-ASCII as \uXXXX
    $s = $s.Replace('\', '\\').Replace('"', '\"')
    return (JsonU $s)
}
function Req([int]$id, [string]$name, [hashtable]$toolArgs) {
    $pairs = @()
    foreach ($k in $toolArgs.Keys) {
        $v = $toolArgs[$k]
        if ($v -is [int] -or $v -is [long] -or $v -is [double]) { $vv = [string]$v } else { $vv = '"' + (JsonEsc ([string]$v)) + '"' }
        $pairs += ('"' + (JsonU $k) + '":' + $vv)
    }
    return '{"jsonrpc":"2.0","id":' + $id + ',"method":"tools/call","params":{"name":"' + $name + '","arguments":{' + ($pairs -join ',') + '}}}'
}

# codepoint-built Chinese fixture strings (GB18030 round-trip test)
$cnOld = [string][char]0x65E7 + [char]0x503C
$cnNew = [string][char]0x65B0 + [char]0x503C
$cnKey = [string][char]0x540D + [char]0x79F0 + ': '
$cnKeep = [string][char]0x4FDD + [char]0x6301 + [char]0x4E0D + [char]0x53D8

$tmp = Join-Path ([System.IO.Path]::GetTempPath()) ('zops-test-' + [Guid]::NewGuid().ToString('N'))
[void][System.IO.Directory]::CreateDirectory($tmp)
# F1 (round-19): isolate the notes data dir from the real per-user store so
# the legacy-migration fixture below is deterministic
$env:ZOPS_DATA_DIR = Join-Path $tmp 'data'
$inFile = Join-Path $tmp 'in.jsonl'
$outFile = Join-Path $tmp 'out.jsonl'
$errFile = Join-Path $tmp 'err.txt'

# fixture files
$pyFile = Join-Path $tmp 'sample.py'
$pyBody = "import os`nclass Greeter:`n    def hello(self):`n        return `"hi`"`ndef main():`n    g = Greeter()`n    print(g.hello())`n"
[System.IO.File]::WriteAllText($pyFile, $pyBody, (New-Object System.Text.UTF8Encoding($false)))
$cnFile = Join-Path $tmp 'cn.txt'
[System.IO.File]::WriteAllText($cnFile, ($cnKey + $cnOld + [char]10 + $cnKeep), [System.Text.Encoding]::GetEncoding('GB18030'))
$plain = Join-Path $tmp 'plain.txt'
[System.IO.File]::WriteAllText($plain, "alpha beta`ngamma")

# --- build the request stream ---
$reqs = @()
$reqs += '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2024-11-05"}}'
$reqs += '{"jsonrpc":"2.0","id":2,"method":"tools/list"}'
$reqs += (Req 3 'edit' @{ path = $plain; find = 'nope-not-there'; replace = 'x' })
$reqs += (Req 4 'edit' @{ path = $plain; find = 'alpha'; replace = 'x'; expected_count = 2 })
$reqs += (Req 5 'edit' @{ path = $plain; find = 'beta'; replace = 'BETA'; expected_count = 1 })
$reqs += (Req 6 'edit' @{ path = $cnFile; find = $cnOld; replace = $cnNew })
$bak = $plain + '.bak'
$reqs += (Req 7 'diff' @{ a = $plain; b = $plain })
$reqs += (Req 8 'outline' @{ path = $pyFile })
$reqs += (Req 9 'outline' @{ path = $tmp })
$reqs += (Req 10 'status' @{ path = $tmp })
$reqs += (Req 11 'doctor' @{})
$reqs += (Req 12 'notes' @{ action = 'set'; key = 'bug'; value = 'located at sample.py:2' })
$reqs += (Req 13 'notes' @{ action = 'get'; key = 'bug' })
$reqs += (Req 14 'notes' @{ action = 'delete'; key = 'bug' })
$reqs += (Req 15 'notes' @{ action = 'get'; key = 'bug' })
$reqs += (Req 16 'read' @{ path = $pyFile; limit = 5 })
$reqs += (Req 17 'grep' @{ pattern = 'Greeter'; path = $tmp })
$reqs += (Req 18 'run' @{ command = 'echo run-regression-ok'; shell = 'cmd'; timeout_sec = 15 })
$cnEcho = [string][char]0x4E2D + [char]0x6587  # zhong wen
$reqs += (Req 19 'run' @{ command = ('echo ' + $cnEcho); shell = 'cmd'; timeout_sec = 15 })
$secret = 'key=sk-abc123def456ghi789jklmno'
$secFile = Join-Path $tmp 'sec.txt'
[System.IO.File]::WriteAllText($secFile, $secret, (New-Object System.Text.UTF8Encoding($false)))
# --- 0.3.0: write ---
$wFile = Join-Path $tmp 'created.txt'
$reqs += (Req 21 'write' @{ path = $wFile; content = 'hello zops' })
$reqs += (Req 22 'write' @{ path = $wFile; content = 'second' })
$reqs += (Req 23 'write' @{ path = $wFile; content = 'second v2'; overwrite = 1 })
# --- 0.3.0: replace ---
$rA = Join-Path $tmp 'ra.txt'
$rB = Join-Path $tmp 'rb.txt'
$reqs += (Req 24 'write' @{ path = $rA; content = 'foo alpha' })
$reqs += (Req 25 'write' @{ path = $rB; content = 'foo beta' })
$reqs += (Req 26 'replace' @{ path = $tmp; pattern = 'foo'; replace = 'FOO'; include = '*.txt'; apply = 1; expected_files = 2 })
# --- 0.3.0: json ---
$jFile = Join-Path $tmp 'data.json'
[System.IO.File]::WriteAllText($jFile, '{"data":{"items":[{"name":"zed"},{"name":"waldo"}]},"n":3}', (New-Object System.Text.UTF8Encoding($false)))
$reqs += (Req 27 'json' @{ path = $jFile; query = 'data.items[0].name' })
$badJson = Join-Path $tmp 'bad.json'
[System.IO.File]::WriteAllText($badJson, '{oops', (New-Object System.Text.UTF8Encoding($false)))
$reqs += (Req 28 'json' @{ path = $badJson })
# --- 0.3.0: port / http ---
$reqs += (Req 29 'port' @{ port = 135 })
$reqs += (Req 30 'http' @{ url = 'http://127.0.0.1:1/x'; timeout_sec = 3 })
# --- 0.3.0: run gate / mask / smart ---
$reqs += (Req 31 'run' @{ command = 'del /s /q zzz-gone.tmp'; shell = 'cmd'; timeout_sec = 10; cwd = $tmp })
$reqs += (Req 32 'run' @{ command = 'del /s /q zzz-gone.tmp'; shell = 'cmd'; timeout_sec = 10; confirm = 1; cwd = $tmp })
$secret = 'key=sk-abc123def456ghi789jklmno'
$reqs += (Req 33 'run' @{ command = ('echo ' + $secret); shell = 'cmd'; timeout_sec = 10 })
$smCmd = 'echo pytest -q & for /l %i in (1,1,60) do @echo test_case_@i PASSED'
$reqs += (Req 34 'run' @{ command = $smCmd; shell = 'cmd'; timeout_sec = 20; smart = 1 })
$reqs += (Req 35 'grep' @{ pattern = 'sk-'; path = $tmp; include = 'sec.txt' })
$reqs += (Req 36 'stats' @{})
$reqs += (Req 37 'frobnicate' @{})
$reqs += (Req 38 'diff' @{ a = (Join-Path $tmp 'diff-a.txt'); b = (Join-Path $tmp 'diff-b.txt') })
[System.IO.File]::WriteAllText((Join-Path $tmp 'diff-a.txt'), "line1`nline2 old`nline3", (New-Object System.Text.UTF8Encoding($false)))
[System.IO.File]::WriteAllText((Join-Path $tmp 'diff-b.txt'), "line1`nline2 NEW`nline3", (New-Object System.Text.UTF8Encoding($false)))
# --- 0.3.1 bug-fix regressions ---
# string id: response must quote it (valid JSON)
$reqs += '{"jsonrpc":"2.0","id":"s1","method":"tools/call","params":{"name":"read","arguments":{"path":"' + (JsonEsc $plain) + '","limit":1}}}'
# invalid JSON request: must get -32700 parse error, not silence
$reqs += '{"jsonrpc":"2.0","id":98,"method":'
# utf16 file must be searchable by grep (BOM-aware binary check)
$u16 = Join-Path $tmp 'u16.txt'
[System.IO.File]::WriteAllText($u16, 'needle16 here', [System.Text.Encoding]::Unicode)
$reqs += (Req 41 'grep' @{ pattern = 'needle16'; path = $tmp; include = 'u16.txt' })
# json summary: bool shows as boolean, not number
$flagFile = Join-Path $tmp 'flag.json'
[System.IO.File]::WriteAllText($flagFile, '{"flag": true}', (New-Object System.Text.UTF8Encoding($false)))
$reqs += (Req 42 'json' @{ path = $flagFile })
# timeout kill: total elapsed must stay near timeout (no 2x5s dead waits)
$reqs += (Req 43 'run' @{ command = 'ping -n 11 127.0.0.1 >nul'; shell = 'cmd'; timeout_sec = 2; cwd = $tmp })
# read header: shown range must reflect budget truncation (not the pre-loop estimate)
$longFile = Join-Path $tmp 'long.txt'
[System.IO.File]::WriteAllText($longFile, (('x' * 300) + "`n" + ('y' * 300)), (New-Object System.Text.UTF8Encoding($false)))
$reqs += (Req 44 'read' @{ path = $longFile; max_chars = 400 })
# --- 0.3.1 gate-bypass regressions (round-2 audit) ---
$reqs += (Req 45 'run' @{ command = 'rmdir /s /q zzz4'; shell = 'cmd'; timeout_sec = 10; cwd = $tmp })
$reqs += (Req 46 'run' @{ command = 'del /f /s zzz5'; shell = 'cmd'; timeout_sec = 10; cwd = $tmp })
$reqs += (Req 47 'run' @{ command = 'git reset -q --hard HEAD~1'; shell = 'cmd'; timeout_sec = 10; cwd = $tmp })
$reqs += (Req 48 'run' @{ command = 'Remove-Item -r -fo E:\zzz6-zops-gone'; shell = 'powershell'; timeout_sec = 10 })
$reqs += (Req 49 'run' @{ command = 'echo postgres://admin:S3cretPass12@db.example.com/main'; shell = 'cmd'; timeout_sec = 10 })
$reqs += (Req 50 'run' @{ command = 'echo Authorization: Bearer ya29.a0AfH6SMBvfe123456789'; shell = 'cmd'; timeout_sec = 10 })
$beFile = Join-Path $tmp 'u16be.txt'
$reqs += (Req 51 'run' @{ command = ('[IO.File]::WriteAllText(''' + $beFile + ''', ''needleBE here'', [Text.Encoding]::BigEndianUnicode)'); shell = 'powershell'; timeout_sec = 10 })
$reqs += (Req 52 'grep' @{ pattern = 'needleBE'; path = $tmp; include = 'u16be.txt' })
$reqs += (Req 53 'run' @{ command = 'echo pytest -q & echo api_key = sk-live-abcdef1234567890abcdef & for /l %i in (1,1,80) do @echo t@i ok'; shell = 'cmd'; timeout_sec = 20; smart = 1 })
$reqs += (Req 54 'stats' @{})
# --- negative tests: legit commands must NOT be blocked (round-3 audit focus) ---
$reqs += (Req 55 'run' @{ command = 'git log -f'; shell = 'cmd'; timeout_sec = 10; cwd = $tmp })
$reqs += (Req 56 'run' @{ command = 'Remove-Item -Recurse E:\zzz7-zops-gone'; shell = 'powershell'; timeout_sec = 10 })
$reqs += (Req 57 'run' @{ command = 'Remove-Item -Recurse -Force E:\zzz8-zops-gone'; shell = 'powershell'; timeout_sec = 10 })
$reqs += (Req 58 'run' @{ command = 'git clean -f'; shell = 'cmd'; timeout_sec = 10; cwd = $tmp })
# --- 0.3.2 regressions (round-3 audit) ---
$reqs += (Req 59 'run' @{ command = 'rm -r -f E:\zzz9-zops-gone'; shell = 'bash'; timeout_sec = 10 })
$reqs += (Req 60 'run' @{ command = 'rm -r E:\zzz10-zops-gone'; shell = 'bash'; timeout_sec = 10 })
$reqs += (Req 61 'run' @{ command = 'git push --force-with-lease'; shell = 'cmd'; timeout_sec = 10; cwd = $tmp })
$beEdit = Join-Path $tmp 'beedit.txt'
$reqs += (Req 62 'run' @{ command = ('[IO.File]::WriteAllText(''' + $beEdit + ''', ''BE-line here'', [Text.Encoding]::BigEndianUnicode)'); shell = 'powershell'; timeout_sec = 10 })
$reqs += (Req 63 'edit' @{ path = $beEdit; find = 'BE-line here'; replace = 'BE-line here EDITED' })
$reqs += (Req 64 'replace' @{ path = $tmp; pattern = 'Greeter'; replace = 'X'; include = '*.py' })

# --- 0.3.4 regressions (round-7 audit P2/P3) ---
# P2-1: string booleans must never be coerced to true (guards + raw output)
$reqs += (Req 70 'write' @{ path = $rA; content = 'P2-1-CLOBBER'; overwrite = 'false' })
$reqs += (Req 71 'replace' @{ path = $tmp; pattern = 'FOO'; replace = 'NOPE'; include = 'ra.txt'; apply = 'false' })
$reqs += (Req 72 'run' @{ command = 'Remove-Item -Path E:\zzz-r7-gone -Rec -Fo'; shell = 'powershell'; timeout_sec = 10 })
$reqs += (Req 73 'run' @{ command = 'rm --recursive -f E:\zzz-r7-gone'; shell = 'cmd'; timeout_sec = 10 })
# P2-2: cross-pipeline recursive listing + forced delete, erase alias of del
$reqs += (Req 74 'run' @{ command = 'gci -r E:\zzz-r7-gone | ri -fo'; shell = 'powershell'; timeout_sec = 10 })
$reqs += (Req 75 'run' @{ command = 'erase /s /q zzz-r7-gone.tmp'; shell = 'cmd'; timeout_sec = 10; cwd = $tmp })
# P2-5: timeout must kill the whole tree (cmd -> powershell sleeper)
$sleeperFile = Join-Path $tmp 'r7sleeper.ps1'
[System.IO.File]::WriteAllText($sleeperFile, 'Start-Sleep -Seconds 6', (New-Object System.Text.UTF8Encoding($false)))
$reqs += (Req 76 'run' @{ command = ('cmd /c ' + $psExe + ' -NoProfile -File "' + $sleeperFile + '"'); shell = 'cmd'; timeout_sec = 2; cwd = $tmp })
# P3-1/P3-2: deep nesting renders fully; out-of-range index errors
$deepFile = Join-Path $tmp 'deep.json'
$deepJson = ''
for ($d = 1; $d -le 10; $d++) { $deepJson += '{"l' + $d + '":' }
$deepJson += '"deepok"'
for ($d = 1; $d -le 10; $d++) { $deepJson += '}' }
[System.IO.File]::WriteAllText($deepFile, $deepJson, (New-Object System.Text.UTF8Encoding($false)))
$reqs += (Req 77 'json' @{ path = $deepFile; query = 'l1' })
$reqs += (Req 78 'json' @{ path = $jFile; query = 'data.items[9]' })
# P3-4: disk line reports the scanned path's drive (no double colon)
$reqs += (Req 79 'status' @{ path = $tmp })
# P3-5: batch array gets -32600, never silence
$reqs += '[{"jsonrpc":"2.0","id":901,"method":"ping"}]'
# P3-6: BOM-less UTF-16 is readable by read and searchable by grep
$u16nb = Join-Path $tmp 'u16-nobom.txt'
[System.IO.File]::WriteAllBytes($u16nb, [System.Text.Encoding]::Unicode.GetBytes('nobom16 needle here'))
$reqs += (Req 80 'read' @{ path = $u16nb })
$reqs += (Req 81 'grep' @{ pattern = 'nobom16'; path = $tmp; include = 'u16-nobom.txt' })
# P2-4: hyphenated words containing sk- must NOT be masked as api keys
$fpFile = Join-Path $tmp 'fp.txt'
[System.IO.File]::WriteAllText($fpFile, 'task-runner-scheduler-registry and disk-usage-monitoring-dashboard', (New-Object System.Text.UTF8Encoding($false)))
$reqs += (Req 82 'grep' @{ pattern = 'runner'; path = $tmp; include = 'fp.txt' })

# --- 0.3.5 regressions (round-8 audit F1-F5) ---
# F1: fake PE (MZ + zeros + DOS-stub text) must be treated as binary everywhere
$peFile = Join-Path $tmp 'fake.bin'
$peBody = New-Object byte[] 2048
$peBody[0] = 0x4D; $peBody[1] = 0x5A; $peBody[2] = 0x90
$stub = [System.Text.Encoding]::ASCII.GetBytes('This program cannot be run in DOS mode')
[Array]::Copy($stub, 0, $peBody, 100, $stub.Length)
[System.IO.File]::WriteAllBytes($peFile, $peBody)
$peShaBefore = (Get-FileHash $peFile -Algorithm SHA256).Hash
$reqs += (Req 83 'grep' @{ pattern = 'This program'; path = $tmp; include = 'fake.bin' })
$reqs += (Req 84 'replace' @{ path = $tmp; pattern = 'This program'; replace = 'XX'; include = 'fake.bin'; apply = 1 })
# F3: Stripe-style keys use underscores, not hyphens
$stripeFile = Join-Path $tmp 'stripe.txt'
# Fake Stripe-style key is assembled at runtime so the literal never lands in the repo (GitHub push protection)
[System.IO.File]::WriteAllText($stripeFile, ('line05 ' + 'sk' + '_live_51H' + ([char[]](97..122) -join '')), (New-Object System.Text.UTF8Encoding($false)))
$reqs += (Req 85 'grep' @{ pattern = 'line05'; path = $tmp; include = 'stripe.txt' })
# F1 second half: replace on BOM-less UTF-16 must round-trip through ONE decoder
$u16r = Join-Path $tmp 'u16-replace.txt'
[System.IO.File]::WriteAllBytes($u16r, [System.Text.Encoding]::Unicode.GetBytes('alpha16 beta16'))
$reqs += (Req 86 'replace' @{ path = $tmp; pattern = 'beta16'; replace = 'GAMMA16'; include = 'u16-replace.txt'; apply = 1 })
# F2: BOM-less UTF-16 with CJK content must read correctly (scored candidates)
$cjkText = [string][char]0x4E2D + [char]0x6587 + [char]0x6D4B + [char]0x8BD5
$u16c = Join-Path $tmp 'u16-cjk.txt'
# leading ASCII char = NULs at parity: realistic BOM-less UTF-16 (any newline does
# this); pure-CJK-no-ASCII intentionally decodes as GB18030 since round-9 F1
[System.IO.File]::WriteAllBytes($u16c, [System.Text.Encoding]::Unicode.GetBytes(('a' + $cjkText)))
$reqs += (Req 87 'read' @{ path = $u16c })

# --- 0.3.6 regressions (round-9 audit F1-F3) ---
# F1: GB18030 extended-range char must decode correctly and survive replace as GB18030
$gbChar = [string][char]0x5586
$gbxFile = Join-Path $tmp 'gbx.txt'
[System.IO.File]::WriteAllText($gbxFile, ('x' + $gbChar + 'y'), [System.Text.Encoding]::GetEncoding('GB18030'))
$reqs += (Req 88 'read' @{ path = $gbxFile })
$reqs += (Req 89 'replace' @{ path = $tmp; pattern = 'x'; replace = 'X'; include = 'gbx.txt'; apply = 1 })
# F2: UTF-8 with one stray NUL byte stays UTF-8 (readable, not demoted to UTF-16)
$nulFile = Join-Path $tmp 'nul8.txt'
$nulBytes = [System.Text.Encoding]::ASCII.GetBytes('alpha  beta')
$nulBytes[5] = 0  # 11 bytes: "alpha" + NUL + " beta" (same shape as the audit fixture)
[System.IO.File]::WriteAllBytes($nulFile, $nulBytes)
$reqs += (Req 90 'read' @{ path = $nulFile })
# F2 second half: grep/replace must also treat stray-NUL UTF-8 as text (stray-NUL
# exemption in Test-BinaryFile) and rewrite it byte-faithfully
$reqs += (Req 91 'replace' @{ path = $tmp; pattern = 'beta'; replace = 'BETA'; include = 'nul8.txt'; apply = 1 })

# --- 0.3.7 regressions (round-10 audit: F1 residual + F2 short-file) ---
# F1: GB18030 files whose text scores 0 in the ASCII+CJK good set (Latin, emoji)
$accFile = Join-Path $tmp 'acc.txt'
[System.IO.File]::WriteAllText($accFile, ([string][char]0xE9), [System.Text.Encoding]::GetEncoding('GB18030'))
$reqs += (Req 92 'read' @{ path = $accFile })
$emoFile = Join-Path $tmp 'emo.txt'
[System.IO.File]::WriteAllText($emoFile, ([string][char]0xD83D + [char]0xDE00), [System.Text.Encoding]::GetEncoding('GB18030'))
$reqs += (Req 93 'read' @{ path = $emoFile })
# F2: 4-byte BOM-less UTF-16LE 'hi' must not fall through as UTF-8-with-NUL
$hiFile = Join-Path $tmp 'hi16.txt'
[System.IO.File]::WriteAllBytes($hiFile, [System.Text.Encoding]::Unicode.GetBytes('hi'))
$reqs += (Req 94 'read' @{ path = $hiFile })
# round-11 F2: GB18030 four-byte symbol (outside the old allowlist) must decode
$sunFile = Join-Path $tmp 'sun.txt'
[System.IO.File]::WriteAllText($sunFile, ([string][char]0x2600), [System.Text.Encoding]::GetEncoding('GB18030'))
$reqs += (Req 95 'read' @{ path = $sunFile })
# round-12 F2: GB18030 with a PUA char must decode as GB18030 (PUA deny is UTF-16-only)
$puaText = 'a' + [string][char]0xE000 + 'b'
$puaFile = Join-Path $tmp 'pua.txt'
[System.IO.File]::WriteAllText($puaFile, $puaText, [System.Text.Encoding]::GetEncoding('GB18030'))
$reqs += (Req 96 'read' @{ path = $puaFile })

# --- 0.4.0 regressions (glob / sampling / dedup / TOON) ---
# glob: ** spans dirs, bare pattern is root-level only
[System.IO.File]::WriteAllText((Join-Path $tmp 'g97.txt'), 'glob-root', (New-Object System.Text.UTF8Encoding($false)))
[void][System.IO.Directory]::CreateDirectory((Join-Path $tmp 'sub97'))
[System.IO.File]::WriteAllText((Join-Path $tmp 'sub97\nested.txt'), 'glob-nested', (New-Object System.Text.UTF8Encoding($false)))
$reqs += (Req 97 'glob' @{ pattern = '**/*.txt'; path = $tmp; max_entries = 50 })
$reqs += (Req 98 'glob' @{ pattern = 'g97.txt'; path = $tmp })
# run: line-aware truncation samples the middle with original line numbers
$reqs += (Req 99 'run' @{ command = 'for /l %i in (1,1,300) do @(echo line %i & if %i equ 150 echo ERROR disk full)'; shell = 'cmd'; timeout_sec = 20; max_chars = 1400; cwd = $tmp })
# dedup: identical large run output within 90s -> stub; force bypasses
$dedupCmd = 'for /l %i in (1,1,200) do @echo padline %i aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa'
$reqs += (Req 100 'run' @{ command = $dedupCmd; shell = 'cmd'; timeout_sec = 20; cwd = $tmp })
$reqs += (Req 101 'run' @{ command = $dedupCmd; shell = 'cmd'; timeout_sec = 20; cwd = $tmp })
$reqs += (Req 102 'run' @{ command = $dedupCmd; shell = 'cmd'; timeout_sec = 20; cwd = $tmp; force = 1 })
# TOON: uniform array -> lossless table; non-uniform stays JSON
$toonFile = Join-Path $tmp 'toon.json'
[System.IO.File]::WriteAllText($toonFile, '{"items":[{"name":"a","input":1,"output":2},{"name":"b","input":3,"output":4},{"name":"c","input":5,"output":6}]}', (New-Object System.Text.UTF8Encoding($false)))
$reqs += (Req 103 'json' @{ path = $toonFile; query = 'items' })
$toon2File = Join-Path $tmp 'toon2.json'
[System.IO.File]::WriteAllText($toon2File, '{"items":[{"name":"x","input":1},{"name":"y","input":2,"extra":true}]}', (New-Object System.Text.UTF8Encoding($false)))
$reqs += (Req 104 'json' @{ path = $toon2File; query = 'items' })

# --- 0.4.1 regressions (round-14 audit R14-1..R14-9) ---
# R14-1: glob mtime sort must survive 80 hashtable rows (newest first)
$r14dir = Join-Path $tmp 'r14glob'
[void][System.IO.Directory]::CreateDirectory($r14dir)
for ($gi = 1; $gi -le 80; $gi++) {
    $gf = Join-Path $r14dir ('g' + $gi + '.txt')
    [System.IO.File]::WriteAllText($gf, 'x', (New-Object System.Text.UTF8Encoding($false)))
    [System.IO.File]::SetLastWriteTimeUtc($gf, [DateTime]::UtcNow.AddMinutes(-100 + $gi))
}
[System.IO.File]::WriteAllText((Join-Path $r14dir 'newest.txt'), 'x', (New-Object System.Text.UTF8Encoding($false)))
$reqs += (Req 105 'glob' @{ pattern = '*'; path = $r14dir; max_entries = 5 })
# R14-3: decimal values (PS 5.1 parses 1.5 as System.Decimal) keep the TOON table
$toon3File = Join-Path $tmp 'toon3.json'
[System.IO.File]::WriteAllText($toon3File, '{"items":[{"name":"a","score":1.5},{"name":"b","score":3},{"name":"c","score":7.25}]}', (New-Object System.Text.UTF8Encoding($false)))
$reqs += (Req 106 'json' @{ path = $toon3File; query = 'items' })
# R14-4: TOON header keys are CSV-escaped (comma inside a key name)
$toon4File = Join-Path $tmp 'toon4.json'
[System.IO.File]::WriteAllText($toon4File, '{"items":[{"name":"a","a,b":1},{"name":"b","a,b":2},{"name":"c","a,b":3}]}', (New-Object System.Text.UTF8Encoding($false)))
$reqs += (Req 107 'json' @{ path = $toon4File; query = 'items' })
# R14-5: error-dense output must keep sampling (head/tail shrink), not fall
# back to char truncation. Auditor probe-r14b id15 fixture shape.
$r14err = '$o=@(); for($i=1;$i -le 60;$i++){ if($i -ge 21 -and $i -le 35){ $o += ("ERROR EK{0:D2} " -f $i) + ("e"*55) } else { $o += ("N{0:D2} " -f $i) + ("n"*60) } }; $o'
$reqs += (Req 108 'run' @{ command = $r14err; shell = 'powershell'; timeout_sec = 30; max_chars = 1500; cwd = $tmp })
# R14-6: CRLF output through the char-truncation fallback must not emit CR
$reqs += (Req 109 'run' @{ command = '("A"*700); ("A"*700); ("A"*700); ("A"*700)'; shell = 'powershell'; timeout_sec = 30; max_chars = 1000; cwd = $tmp })
# R14-7: a self-referencing junction must not pollute the glob scan
$jtDir = Join-Path $tmp 'r14jt'
[void][System.IO.Directory]::CreateDirectory($jtDir)
[System.IO.File]::WriteAllText((Join-Path $jtDir 'jt.txt'), 'x', (New-Object System.Text.UTF8Encoding($false)))
$reqs += (Req 110 'run' @{ command = 'mklink /J "' + (Join-Path $jtDir 'self') + '" "' + (Join-Path $jtDir 'self') + '"'; shell = 'cmd'; timeout_sec = 20; cwd = $tmp })
$reqs += (Req 111 'glob' @{ pattern = '**/*'; path = $jtDir; max_entries = 200 })
# R14-8: larger max_chars is a fresh dedup key, not a stub
$reqs += (Req 112 'run' @{ command = $dedupCmd; shell = 'cmd'; timeout_sec = 20; cwd = $tmp; max_chars = 12000 })

# --- 0.4.2 regressions (round-16 audit R16-1..R16-3) ---
# R16-1: keep-alive stub that holds the connection open (never closes);
# two sequential http calls must both return 200. The stub runs as its own
# process so the suite stays single-threaded.
# O-1: no bind-probe TOCTOU - write the stub once, then try real stub binds
# in order and keep the first port where the stub actually reports
# 'listening'; on a bind clash (parallel suite instance) move to the next.
$r16port = 0
$stubProc = $null
$stubFile = Join-Path $tmp 'stub-http-ka.ps1'
$stubBody = @'
param([int]$Port, [string]$OutFile)
$l = New-Object System.Net.Sockets.TcpListener([System.Net.IPAddress]::Loopback, $Port)
try { $l.Start(); [System.IO.File]::WriteAllText($OutFile, 'listening') } catch { [System.IO.File]::WriteAllText($OutFile, 'bind-failed'); exit 1 }
$client = $null
$stream = $null
$served = 0
$deadline = [DateTime]::UtcNow.AddSeconds(90)
while ($served -lt 2 -and [DateTime]::UtcNow -lt $deadline) {
    if ($null -eq $client) {
        if (-not $l.Pending()) { Start-Sleep -Milliseconds 50; continue }
        $client = $l.AcceptTcpClient()
        $client.NoDelay = $true
        $stream = $client.GetStream()
    }
    $buf = New-Object byte[] 8192
    $head = ''
    $rsw = [System.Diagnostics.Stopwatch]::StartNew()
    while (-not $head.Contains([string][char]13 + [string][char]10 + [string][char]13 + [string][char]10) -and $rsw.Elapsed.TotalSeconds -lt 15) {
        if ($stream.DataAvailable) { $n = $stream.Read($buf, 0, $buf.Length); if ($n -gt 0) { $head += [System.Text.Encoding]::ASCII.GetString($buf, 0, $n) } }
        else { Start-Sleep -Milliseconds 20 }
    }
    $crlf2 = [string][char]13 + [string][char]10
    $respText = 'HTTP/1.1 200 OK' + $crlf2 + 'Content-Length: 2' + $crlf2 + 'Connection: keep-alive' + $crlf2 + $crlf2 + 'ok'
    $rb = [System.Text.Encoding]::ASCII.GetBytes($respText)
    $stream.Write($rb, 0, $rb.Length)
    $stream.Flush()
    $served++
}
[System.IO.File]::WriteAllText($OutFile, 'served=' + $served)
'@
[System.IO.File]::WriteAllText($stubFile, $stubBody, (New-Object System.Text.UTF8Encoding($false)))
for ($pp = 47900; $pp -lt 47940 -and $r16port -eq 0; $pp++) {
    $stubOut = Join-Path $tmp ('stub-http-out-' + $pp + '.txt')
    $stubProc = Start-Process -FilePath $psExe -ArgumentList ('-NoProfile -ExecutionPolicy Bypass -File "' + $stubFile + '" -Port ' + $pp + ' -OutFile "' + $stubOut + '"') -PassThru -WindowStyle Hidden
    $listening = $false
    for ($w = 0; $w -lt 24; $w++) {
        if ([System.IO.File]::Exists($stubOut)) { $listening = ([System.IO.File]::ReadAllText($stubOut) -eq 'listening'); break }
        Start-Sleep -Milliseconds 150
    }
    if ($listening) { $r16port = $pp } else { try { if ($null -ne $stubProc -and -not $stubProc.HasExited) { $stubProc.Kill() } } catch {} }
}
if ($r16port -gt 0) {
    Write-Output ('[suite] keep-alive stub listening on port ' + $r16port)
    $reqs += (Req 113 'http' @{ url = 'http://127.0.0.1:' + $r16port + '/r16a'; timeout_sec = 8 })
    $reqs += (Req 114 'http' @{ url = 'http://127.0.0.1:' + $r16port + '/r16b'; timeout_sec = 8 })
} else {
    Write-Output '[suite] no stub bind succeeded, R16-1 http asserts skipped'
}

# --- 0.3.11 regressions (polish round: O-1 retry above, P-1..P-4) ---
# P-1: glob show_hidden opt-out (default true keeps existing behavior)
$r18dir = Join-Path $tmp 'r18hid'
[void][System.IO.Directory]::CreateDirectory($r18dir)
[System.IO.File]::WriteAllText((Join-Path $r18dir 'v.txt'), 'x', (New-Object System.Text.UTF8Encoding($false)))
$r18hid = Join-Path $r18dir 'h.txt'
[System.IO.File]::WriteAllText($r18hid, 'x', (New-Object System.Text.UTF8Encoding($false)))
[System.IO.File]::SetAttributes($r18hid, [System.IO.FileAttributes]::Hidden)
$reqs += (Req 115 'glob' @{ pattern = '*'; path = $r18dir; max_entries = 50; show_hidden = 'false' })
$reqs += (Req 116 'glob' @{ pattern = '*'; path = $r18dir; max_entries = 50 })
# P-2: lone CR must be normalized (previously only CRLF pairs were)
$reqs += (Req 117 'run' @{ command = 'Write-Output ("x" + [string][char]13 + "y"); Write-Output "z-tail"'; shell = 'powershell'; timeout_sec = 30; cwd = $tmp })
# P-2: short output under budget goes through the direct path - no raw CRLF
$reqs += (Req 118 'run' @{ command = '("A"*100); ("B"*100)'; shell = 'powershell'; timeout_sec = 30; cwd = $tmp })

# --- 0.3.12 features (round-19: F1 notes v2 / F2 dedup replay / F3 brief) ---
# F1: legacy migration fired on the first notes call (req 12); set overwrites
# the migrated 'alpha' (legacy value 'AAA', 3 chars)
$reqs += (Req 119 'notes' @{ action = 'set'; key = 'alpha'; value = 'NEW-ALPHA' })
$reqs += (Req 120 'notes' @{ action = 'list' })
$reqs += (Req 121 'notes' @{ action = 'get'; key = 'alpha' })
$reqs += (Req 122 'notes' @{ action = 'get'; key = 'beta' })
$reqs += (Req 123 'notes' @{ action = 'set'; key = 'alpha'; value = 'SECOND-ALPHA' })
$reqs += (Req 124 'notes' @{ action = 'set'; key = 'a/b'; value = 'x' })
$reqs += (Req 125 'notes' @{ action = 'set'; key = 'big'; value = $r19big })
$reqs += (Req 126 'notes' @{ action = 'delete'; key = 'alpha' })
# --- 0.3.13 regressions (round-21: drop brief -> 17 tools + PS5.1 hardening) ---
# brief is gone: calling it must be an honest unknown-tool error
$reqs += (Req 127 'brief' @{})
# write: .ps1 with non-ASCII content defaults to utf8-bom (PS 5.1-safe)
$r21ps = Join-Path $tmp 'r21bom.ps1'
$r21cn = [string][char]0x4E2D + [string][char]0x6587
$reqs += (Req 128 'write' @{ path = $r21ps; content = ('# ' + $r21cn + ' Write-Output ok') })
# status in a non-git dir must stay clean (PS51-F1: no fatal-as-branch leak)
$reqs += (Req 129 'status' @{ path = $tmp })
# server cwd = $tmp from here on: notes hash is relative to the fixture tree
Set-Location $tmp
# F1 migration fixture: a v1 legacy JSON store with two notes, at the exact
# path Get-NotesLegacyFile computes for the server cwd (= $tmp)
$r19Sha = [System.Security.Cryptography.SHA1]::Create()
$r19hex = ([BitConverter]::ToString($r19Sha.ComputeHash([System.Text.Encoding]::UTF8.GetBytes(((Get-Location).Path).ToLowerInvariant()))) -replace '-', '').Substring(0, 12).ToLowerInvariant()
$r19notes = Join-Path (Join-Path $env:ZOPS_DATA_DIR 'notes') $r19hex
[void][System.IO.Directory]::CreateDirectory($r19notes)
[System.IO.File]::WriteAllText((Join-Path (Join-Path $env:ZOPS_DATA_DIR 'notes') ($r19hex + '.json')), '{"v":1,"notes":{"alpha":"AAA","beta":"BETA-CONTENT-XYZ"}}', (New-Object System.Text.UTF8Encoding($false)))
$r19big = 'x' * 8000
# R22-1 fixture: a real git repo with one staged add ('A ') and one worktree-
# only modification (' M'); staged count must be 1, dirty 2
$gitExe = $null
$gcmd = Get-Command git.exe -ErrorAction SilentlyContinue
if ($gcmd) { $gitExe = $gcmd.Source }
if (-not $gitExe) {
    foreach ($gcand in @((Join-Path $env:LOCALAPPDATA 'Programs\Git\cmd\git.exe'), 'C:\Program Files\Git\cmd\git.exe', 'C:\Program Files (x86)\Git\cmd\git.exe', 'D:\PortableGit\cmd\git.exe')) {
        if ([System.IO.File]::Exists($gcand)) { $gitExe = $gcand; break }
    }
}
$r22ok = $false
$r22repo = Join-Path $tmp 'r22repo'
if ($gitExe) {
    try {
        [void][System.IO.Directory]::CreateDirectory($r22repo)
        $r22u8 = New-Object System.Text.UTF8Encoding($false)
        $null = & $gitExe -C $r22repo -c core.autocrlf=false init -q
        [System.IO.File]::WriteAllText((Join-Path $r22repo 'base.txt'), ('base' + [char]10), $r22u8)
        $null = & $gitExe -C $r22repo -c core.autocrlf=false add base.txt
        $null = & $gitExe -C $r22repo -c user.name=r22 -c user.email=r22@example.invalid -c commit.gpgsign=false -c core.autocrlf=false commit -q -m init
        [System.IO.File]::WriteAllText((Join-Path $r22repo 'base.txt'), ('base changed' + [char]10), $r22u8)
        [System.IO.File]::WriteAllText((Join-Path $r22repo 'staged.txt'), ('staged' + [char]10), $r22u8)
        $null = & $gitExe -C $r22repo -c core.autocrlf=false add staged.txt
        $r22ok = $true
        $reqs += (Req 130 'status' @{ path = $r22repo })
    } catch { $r22ok = $false }
}
# R25-A fixture: 5 real files + a self-junction loop; status must count 5.
# r25aOk guards against silently passing when the environment cannot make
# junctions (mklink failure -> explicit SKIP instead of a vacuous green).
$r25a = Join-Path $tmp 'r25a'
[void][System.IO.Directory]::CreateDirectory($r25a)
for ($k25 = 1; $k25 -le 5; $k25++) { [System.IO.File]::WriteAllText((Join-Path $r25a ('f' + $k25 + '.txt')), 'x', (New-Object System.Text.UTF8Encoding($false))) }
$null = & cmd /c ('mklink /J "' + (Join-Path $r25a 'self') + '" "' + (Join-Path $r25a 'self') + '"')
$r25aOk = $false
try {
    $r25j = Get-Item -LiteralPath (Join-Path $r25a 'self') -Force -ErrorAction Stop
    if (([int]$r25j.Attributes -band [int][IO.FileAttributes]::ReparsePoint) -ne 0) { $r25aOk = $true }
} catch { $r25aOk = $false }
if ($r25aOk) { $reqs += (Req 131 'status' @{ path = $r25a }) } else { Write-Output '[suite] junction unsupported here, R25-A assert will SKIP' }
# R25-D fixture: mixed EOL (CRLF line + LF line) - unrelated lines must keep
# their exact EOL bytes; expected result is "a\r\nB\nc"
$r25mix = Join-Path $tmp 'r25mix.txt'
[System.IO.File]::WriteAllText($r25mix, ('a' + [char]13 + [char]10 + 'b' + [char]10 + 'c'), (New-Object System.Text.UTF8Encoding($false)))
$reqs += (Req 132 'edit' @{ path = $r25mix; find = 'b'; replace = 'B' })
# R25-E fixture: $& in the replacement must stay literal (no group expansion)
$r25e = Join-Path $tmp 'r25e.txt'
[System.IO.File]::WriteAllText($r25e, 'abc', (New-Object System.Text.UTF8Encoding($false)))
$reqs += (Req 133 'replace' @{ path = $r25e; pattern = 'b'; replace = '$&'; apply = 1 })
# R25-C fixture: shell=bash must survive a space-containing TEMP (the server
# writes its temp .sh there). Guarded so a bash-less machine SKIPs honestly.
$bashExe = $null
$bcmd = Get-Command bash.exe -ErrorAction SilentlyContinue
if ($bcmd -and $bcmd.Source -notlike 'C:\Windows\*') { $bashExe = $bcmd.Source }
if (-not $bashExe) {
    foreach ($bc in @((Join-Path $env:LOCALAPPDATA 'Programs\Git\bin\bash.exe'), (Join-Path $env:LOCALAPPDATA 'Programs\Git\usr\bin\bash.exe'), 'C:\Program Files\Git\bin\bash.exe', 'D:\PortableGit\bin\bash.exe')) {
        if ([System.IO.File]::Exists($bc)) { $bashExe = $bc; break }
    }
}
$r25bashOk = $false
if ($bashExe) {
    $r25bashOk = $true
    $reqs += (Req 134 'run' @{ command = 'echo BASH-SPACE-OK'; shell = 'bash'; timeout_sec = 20; cwd = $tmp })
} else {
    Write-Output '[suite] bash not installed, R25-C assert will SKIP'
}
# P5 fixtures: outline .ps1 must go through the in-box AST (function + param +
# class), and a syntactically broken .ps1 must fall back to the regex scan with
# an explicit ast-failed note instead of returning nothing.
$r26ps = Join-Path $tmp 'r26ast.ps1'
$r26body = 'function Get-Thing {' + "`n" + '    param([string]$Name)' + "`n" + '    return $Name' + "`n" + '}' + "`n" + 'class Widget {' + "`n" + '    [string]$Id' + "`n" + '}' + "`n"
[System.IO.File]::WriteAllText($r26ps, $r26body, (New-Object System.Text.UTF8Encoding($false)))
$reqs += (Req 140 'outline' @{ path = $r26ps })
$r26bad = Join-Path $tmp 'r26bad.ps1'
[System.IO.File]::WriteAllText($r26bad, 'function Broken {' + "`n" + 'class Nope' + "`n", (New-Object System.Text.UTF8Encoding($false)))
$reqs += (Req 141 'outline' @{ path = $r26bad })
# MS1-5 fixtures (fix round): a lone-CR .ps1 (function on parser line 3) and an
# LF file with one mixed lone CR - the AST branch used to drop/mislabel lines.
$r28cr = Join-Path $tmp 'r28cr.ps1'
[System.IO.File]::WriteAllText($r28cr, ('# head' + [char]13 + '# next' + [char]13 + 'function Get-CrThing {' + [char]13 + '    param($v)' + [char]13 + '}' + [char]13), (New-Object System.Text.UTF8Encoding($false)))
$reqs += (Req 142 'outline' @{ path = $r28cr })
$r28mix = Join-Path $tmp 'r28mix.ps1'
[System.IO.File]::WriteAllText($r28mix, ('# a' + [char]13 + '# b' + "`n" + 'class CrMix {' + "`n" + '}' + "`n"), (New-Object System.Text.UTF8Encoding($false)))
$reqs += (Req 143 'outline' @{ path = $r28mix })
# P7: without ZOPS_PACK the tool must be absent from tools/list (main run has it
# at 17 already) and a blind call must refuse with the opt-in hint.
$reqs += (Req 150 'pack' @{ path = $tmp })
[System.IO.File]::WriteAllLines($inFile, $reqs, (New-Object System.Text.UTF8Encoding($false)))

# --- run the server (stdin/stdout/stderr via file redirect; deterministic) ---
# R25-C: give the server a TEMP path that CONTAINS A SPACE so the bash branch
# is actually exercised; restored right after spawn (the child inherited it).
$oldTemp = $env:TEMP
$oldTmp = $env:TMP
$spaceTemp = Join-Path $tmp 'r25 sp'
[void][System.IO.Directory]::CreateDirectory($spaceTemp)
$env:TEMP = $spaceTemp
$env:TMP = $spaceTemp
$cmdLine = '/c chcp 65001 >nul & ' + $psExe + ' -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "' + $server + '" < "' + $inFile + '" > "' + $outFile + '" 2> "' + $errFile + '"'
$proc = Start-Process cmd -ArgumentList $cmdLine -PassThru -WindowStyle Hidden
$env:TEMP = $oldTemp
$env:TMP = $oldTmp
if (-not $proc.WaitForExit(180000)) {
    try { $proc.Kill() } catch {}
    $dump = 'E:\Zcode Work\temp\hang-dump'
    [void][System.IO.Directory]::CreateDirectory($dump)
    try { Copy-Item $inFile (Join-Path $dump 'in.jsonl') -Force } catch {}
    try { Copy-Item $outFile (Join-Path $dump 'out.jsonl') -Force } catch {}
    try { Copy-Item $errFile (Join-Path $dump 'err.txt') -Force } catch {}
    Write-Output ('FAIL  server did not finish within 180s (possible hang); artifacts in ' + $dump)
    exit 1
}

# --- collect responses by id ---
$outText = $null
for ($try = 0; $try -lt 30; $try++) {
    try { $outText = [System.IO.File]::ReadAllText($outFile, [System.Text.Encoding]::UTF8); Write-Output ('[suite] out.jsonl readable at retry ' + $try); break } catch {
        $len = (Get-Item $outFile -ErrorAction SilentlyContinue).Length
        Write-Output ('[suite] retry ' + $try + ' locked, size ' + $len)
        Start-Sleep -Milliseconds 1000
    }
}
if ($null -eq $outText) {
    Write-Output 'FAIL  out.jsonl unreadable after 30 retries'
    $errDump = ''
    if ([System.IO.File]::Exists($errFile)) { $errDump = [System.IO.File]::ReadAllText($errFile) }
    Write-Output ('server stderr tail: ' + $errDump.Substring([Math]::Max(0, $errDump.Length - 300)))
    exit 1
}
$resp = @{}
foreach ($line in @(($outText -replace "`r`n", "`n") -split "`n")) {
    if ($line.Trim() -eq '') { continue }
    try {
        $m = ConvertFrom-Json $line
        $resp[[int]$m.id] = $m
    } catch {}
}
function Get-RespText([int]$id) {
    $m = $resp[$id]
    if ($null -eq $m) { return $null }
    return [string]$m.result.content[0].text
}
function Assert([string]$name, [bool]$cond, [string]$detail) {
    if ($cond) { $script:pass++; Write-Output ("PASS  " + $name) }
    else { $script:fail++; Write-Output ("FAIL  " + $name + " :: " + $detail) }
}

# --- assertions ---
 Assert 'initialize version 0.4.0' ($resp[1].result.serverInfo.version -eq '0.4.0') ([string]$resp[1].result.serverInfo.version)
$names = @($resp[2].result.tools | ForEach-Object { $_.name })
    Assert 'tools/list has 17 tools' ($names.Count -eq 17) ('got: ' + ($names -join ','))
    $need = @('read','grep','tree','glob','run','edit','diff','outline','status','doctor','notes','write','replace','json','port','http','stats')
$missing = @($need | Where-Object { $names -notcontains $_ })
Assert 'all expected tool names' ($missing.Count -eq 0) ('missing: ' + ($missing -join ','))

Assert 'edit 0 occurrences -> isError' ($resp[3].result.isError -eq $true) (Get-RespText 3)
Assert 'edit expected_count mismatch -> isError' ($resp[4].result.isError -eq $true) (Get-RespText 4)
$t5 = Get-RespText 5
Assert 'edit ok reports applied 1' (($resp[5].result.isError -eq $false) -and ($t5 -match 'applied 1')) ([string]$t5)
$after = [System.IO.File]::ReadAllText($plain)
Assert 'edit content actually replaced' ($after.Contains("alpha BETA`ngamma")) '[masked content check]'

Assert 'edit GB18030 file' ($resp[6].result.isError -eq $false) (Get-RespText 6)
$round = [System.Text.Encoding]::GetEncoding('GB18030').GetString([System.IO.File]::ReadAllBytes($cnFile))
Assert 'edit GB18030 content preserved' ($round.Contains($cnKey + $cnNew) -and $round.Contains($cnKeep)) '[masked GB18030 roundtrip]'
Assert 'edit GB18030 no stray bytes' ([System.IO.File]::ReadAllBytes($cnFile).Length -eq ([System.Text.Encoding]::GetEncoding('GB18030').GetByteCount($cnKey + $cnNew + [char]10 + $cnKeep))) ('len=' + [System.IO.File]::ReadAllBytes($cnFile).Length)

$t7 = Get-RespText 7
Assert 'diff identical' ([string]$t7 -match 'identical') ([string]$t7)

$t8 = Get-RespText 8
Assert 'outline file shows class+def' (($t8 -match 'class Greeter') -and ($t8 -match 'def main')) ([string]$t8)
$t9 = Get-RespText 9
Assert 'outline directory scan' ([string]$t9 -match 'sample.py') ([string]$t9)

$t10 = Get-RespText 10
Assert 'status has files+cheatsheet' (([string]$t10 -match 'files:') -and ([string]$t10 -match 'cheatsheet:')) ([string]($t10 | Select-Object -First 1))

$t11 = Get-RespText 11
Assert 'doctor shells cmd present' ([string]$t11 -match 'OK    shell cmd') ([string]$t11)
Assert 'doctor finds git (junction or PATH)' ([string]$t11 -match 'git\.exe') ([string]$t11)

$t12 = Get-RespText 12
Assert 'notes set' ($resp[12].result.isError -eq $false) ([string]$t12)
$t13 = Get-RespText 13
Assert 'notes get round trip' ([string]$t13 -match 'located at sample.py:2') ([string]$t13)
$t15 = Get-RespText 15
Assert 'notes deleted' ([string]$t15 -match "no note 'bug'") ([string]$t15)

$t16 = Get-RespText 16
Assert 'read regression' ([string]$t16 -match 'class Greeter') ([string]$t16)
$t17 = Get-RespText 17
Assert 'grep regression' ([string]$t17 -match 'Greeter') ([string]$t17)
$t18 = Get-RespText 18
Assert 'run regression' ([string]$t18 -match 'run-regression-ok') ([string]$t18)
$t19 = Get-RespText 19
Assert 'run GBK chinese output decoded' ([string]$t19 -match $cnEcho) ('[masked cn output check]')

$t21 = Get-RespText 21
Assert 'write create' (($resp[21].result.isError -eq $false) -and ($t21 -match 'created')) ([string]$t21)
Assert 'write exists without overwrite -> isError' ($resp[22].result.isError -eq $true) (Get-RespText 22)
$t23 = Get-RespText 23
Assert 'write overwrite' (($resp[23].result.isError -eq $false) -and ($t23 -match 'overwritten')) ([string]$t23)

$t26 = Get-RespText 26
Assert 'replace apply expected_files=2' (($resp[26].result.isError -eq $false) -and ([string]$t26 -match '2 file\(s\) WRITTEN')) ([string]$t26)
$raAfter = [System.IO.File]::ReadAllText($rA)
Assert 'replace content changed' ($raAfter -eq 'FOO alpha') '[masked content check]'

$t27 = Get-RespText 27
Assert 'json query value' ([string]$t27 -match 'zed') ([string]$t27)
Assert 'json broken -> isError' ($resp[28].result.isError -eq $true) ((Get-RespText 28) -match 'invalid JSON')

$t29 = Get-RespText 29
Assert 'port finds listener' ([string]$t29 -match 'pid=') ([string]$t29)
$t30 = Get-RespText 30
Assert 'http refused port -> structured ERROR' ([string]$t30 -match 'ERROR') ([string]$t30)

Assert 'run dangerous gate -> isError' ($resp[31].result.isError -eq $true) ((Get-RespText 31) -match 'blocked')
$t32 = Get-RespText 32
Assert 'run gate passes with confirm' (($resp[32].result.isError -eq $false) -and ([string]$t32 -match 'exit=')) ([string]$t32)
$t33 = Get-RespText 33
Assert 'run masks api key' (([string]$t33 -match 'REDACTED:api-key') -and ([string]$t33 -notmatch 'sk-abc123def456ghi789jklmno')) '[masked run output]'
$t34 = Get-RespText 34
Assert 'run smart filter collapses' (([string]$t34 -match '\[zops:smart\] test') -and ([string]$t34 -match 'ALL PASS')) ([string]$t34)
$t35 = Get-RespText 35
Assert 'grep masks secrets' ([string]$t35 -match 'REDACTED:api-key') '[masked grep output]'
$t36 = Get-RespText 36
Assert 'stats ledger aggregates' ([string]$t36 -match 'total: \d+ call') ([string]$t36)

Assert 'unknown tool -> isError' ($resp[37].result.isError -eq $true) (Get-RespText 37)
$t38 = Get-RespText 38
Assert 'diff shows change (git path)' ([string]$t38 -match 'NEW') ([string]$t38)

# --- 0.3.1 bug-fix regressions ---
Assert 'string id response is valid JSON with quoted id' (($outText -match '\"id\":\"s1\"') -and ($outText -match '\"jsonrpc\":\"2.0\",\"id\":\"s1\",\"result\"')) 'no quoted s1 id in output'
Assert 'invalid JSON request -> -32700' ($outText -match '\"code\":-32700') 'no parse error reply'
$t41 = Get-RespText 41
Assert 'grep finds utf16 file content' ([string]$t41 -match 'u16.txt:1:') ([string]$t41)
$t42 = Get-RespText 42
Assert 'json bool shows boolean' ([string]$t42 -match 'boolean') ([string]$t42)
$t43 = Get-RespText 43
Assert 'timeout kill stays near timeout (no dead waits)' ([string]$t43 -match 'elapsed=[0-7]\.\d') ([string]$t43)
$t44 = Get-RespText 44
Assert 'read header reflects budget truncation' ([string]$t44 -match 'showing 1-1') ([string]$t44)

# --- 0.3.1 gate-bypass / masking / BE regressions ---
Assert 'gate blocks rmdir /s /q' ($resp[45].result.isError -eq $true) (Get-RespText 45)
Assert 'gate blocks del /f /s' ($resp[46].result.isError -eq $true) (Get-RespText 46)
Assert 'gate blocks git reset -q --hard' ($resp[47].result.isError -eq $true) (Get-RespText 47)
Assert 'gate blocks Remove-Item -r -fo' ($resp[48].result.isError -eq $true) (Get-RespText 48)
$t49 = Get-RespText 49
Assert 'mask db-url credentials' (([string]$t49 -match 'REDACTED:db-url') -and ([string]$t49 -notmatch 'S3cretPass12')) '[masked db-url output]'
$t50 = Get-RespText 50
Assert 'mask bearer token' (([string]$t50 -match 'REDACTED:bearer') -and ([string]$t50 -notmatch 'ya29.a0AfH6')) '[masked bearer output]'
$t51 = Get-RespText 51
Assert 'run writes utf16be fixture' ($resp[51].result.isError -eq $false) ([string]$t51)
$t52 = Get-RespText 52
Assert 'grep finds utf16be file' ([string]$t52 -match 'u16be.txt:1:') ([string]$t52)
$t53 = Get-RespText 53
$fullPath = if ([string]$t53 -match 'full output kept at (.+)$') { $matches[1].Trim() } else { $null }
Assert 'smart full output file exists' ($null -ne $fullPath -and [System.IO.File]::Exists($fullPath)) '[no full-output path]'
$fullContent = if ($fullPath -and [System.IO.File]::Exists($fullPath)) { [System.IO.File]::ReadAllText($fullPath) } else { '' }
Assert 'smart full output file masked (no plaintext secret)' (([string]$fullContent -notmatch 'sk-live-abcdef1234567890abcdef') -and ([string]$fullContent -match 'REDACTED')) '[masked full-file check]'
$t54 = Get-RespText 54
Assert 'stats by-day shows chars' ([string]$t54 -match 'calls, \d+ chars') ([string]$t54)

# --- negative tests: legit commands must pass the gate (round-3 audit focus) ---
$t55 = Get-RespText 55
Assert 'gate passes git log -f' (([string]$t55 -match 'exit=') -and ([string]$t55 -notmatch 'blocked')) '[git log -f output]'
$t56 = Get-RespText 56
Assert 'gate passes Remove-Item -Recurse (no Force)' (([string]$t56 -match 'exit=') -and ([string]$t56 -notmatch 'blocked')) '[Remove-Item -Recurse output]'
Assert 'gate blocks Remove-Item -Recurse -Force' ($resp[57].result.isError -eq $true) (Get-RespText 57)
Assert 'gate blocks git clean -f' ($resp[58].result.isError -eq $true) (Get-RespText 58)

# --- 0.3.2 regressions (round-3 audit: R3-1/R3-2/R3-3) ---
Assert 'gate blocks rm -r -f (adjacent split)' ($resp[59].result.isError -eq $true) (Get-RespText 59)
$t60 = Get-RespText 60
Assert 'gate passes rm -r (no force)' (([string]$t60 -match 'exit=') -and ([string]$t60 -notmatch 'blocked')) '[rm -r output]'
$t61 = Get-RespText 61
Assert 'gate passes --force-with-lease' (([string]$t61 -match 'exit=') -and ([string]$t61 -notmatch 'blocked')) '[force-with-lease output]'
Assert 'run writes utf16be fixture' ($resp[62].result.isError -eq $false) (Get-RespText 62)
$t63 = Get-RespText 63
Assert 'edit utf16be file succeeds' ($resp[63].result.isError -eq $false) ([string]$t63)
$beAfter = [System.IO.File]::ReadAllText($beEdit, [System.Text.Encoding]::BigEndianUnicode)
Assert 'edit utf16be content preserved' ($beAfter -eq 'BE-line here EDITED') '[masked BE roundtrip]'
$t64 = Get-RespText 64
Assert 'replace dry-run listing intact (no pipeline unroll)' (([string]$t64 -match 'sample\.py: 2 match\(es\)') -and ([string]$t64 -match 'sample: Greeter')) ([string]$t64)
$t11b = Get-RespText 11
$tail11 = [string]$t11b
Assert 'doctor cheatsheet mentions new tools' ([string]$t11b -match 'http\(url') ('TAIL: ' + $tail11.Substring([Math]::Max(0, $tail11.Length - 260)))

# --- 0.3.4 regressions (round-7 audit P2/P3) ---
Assert 'P2-1 write overwrite:"false" refused' ($resp[70].result.isError -eq $true) (Get-RespText 70)
Assert 'P2-1 write content untouched' (([System.IO.File]::ReadAllText($rA)) -eq 'FOO alpha') '[rA content check]'
$t71 = Get-RespText 71
Assert 'P2-1 replace apply:"false" stays dry-run' (($resp[71].result.isError -eq $false) -and ([string]$t71 -notmatch 'WRITTEN')) ([string]$t71)
Assert 'P2-1 replace content untouched' (([System.IO.File]::ReadAllText($rA)) -eq 'FOO alpha') '[rA content check 2]'
Assert 'P2-2 gate blocks Remove-Item -Rec -Fo' ($resp[72].result.isError -eq $true) (Get-RespText 72)
Assert 'P2-2 gate blocks rm --recursive -f' ($resp[73].result.isError -eq $true) (Get-RespText 73)
Assert 'P2-2 gate blocks gci -r | ri -fo' ($resp[74].result.isError -eq $true) (Get-RespText 74)
Assert 'P2-2 gate blocks erase /s /q' ($resp[75].result.isError -eq $true) (Get-RespText 75)
$t76 = Get-RespText 76
Assert 'P2-5 timeout kills process tree' ([string]$t76 -match 'tree killed') ([string]$t76)
Start-Sleep -Milliseconds 800
$orphan = @(Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" -ErrorAction SilentlyContinue | Where-Object { $_.CommandLine -match 'r7sleeper' })
Assert 'P2-5 no orphan grandchild left' ($orphan.Count -eq 0) ('survivors: ' + (($orphan | ForEach-Object { $_.ProcessId }) -join ','))
$t77 = Get-RespText 77
Assert 'P3-1 deep json renders fully' ([string]$t77 -match 'deepok') ([string]$t77)
$t78 = Get-RespText 78
Assert 'P3-2 json index out of range errors' (($resp[78].result.isError -eq $true) -and ([string]$t78 -match 'out of range')) ([string]$t78)
$t79 = Get-RespText 79
Assert 'P3-4 status disk line uses scanned drive' ([string]$t79 -match ('disk ' + [regex]::Escape($tmp.Substring(0, 3)) + ' free')) ([string]$t79)
Assert 'P3-5 batch array gets -32600' ($outText -match '\"code\":-32600') 'no -32600 reply for batch'
$t80 = Get-RespText 80
Assert 'P3-6 read BOM-less utf16 decodes' (([string]$t80 -match 'nobom16') -and ([string]$t80 -notmatch '\x00')) ([string]$t80)
$t81 = Get-RespText 81
Assert 'P3-6 grep finds BOM-less utf16' ([string]$t81 -match 'u16-nobom.txt:1:') ([string]$t81)
$t82 = Get-RespText 82
Assert 'P2-4 no false-positive mask on sk- words' (([string]$t82 -match 'task-runner-scheduler-registry') -and ([string]$t82 -notmatch 'REDACTED')) ([string]$t82)

# --- 0.3.5 regressions (round-8 audit F1-F5) ---
$t83 = Get-RespText 83
Assert 'F1 fake PE skipped by grep' ([string]$t83 -match 'no matches') ([string]$t83)
Assert 'F1 fake PE untouched by replace apply' ((Get-FileHash $peFile -Algorithm SHA256).Hash -eq $peShaBefore) '[fake.bin hash]'
$t85 = Get-RespText 85
Assert 'F3 stripe sk_live_ masked' (([string]$t85 -match 'REDACTED:api-key') -and ([string]$t85 -notmatch '51Habcdefghijklmnopqrstuvwxyz')) '[masked stripe output]'
$t86 = Get-RespText 86
Assert 'F1 utf16 replace two-pass consistent' (($resp[86].result.isError -eq $false) -and ([System.Text.Encoding]::Unicode.GetString([System.IO.File]::ReadAllBytes($u16r)) -eq 'alpha16 GAMMA16')) ([string]$t86)
$t87 = Get-RespText 87
Assert 'F2 cjk BOM-less utf16 reads correctly' ([string]$t87 -match $cjkText) ([string]$t87)

# --- 0.3.6 regressions (round-9 audit F1-F3) ---
$t88 = Get-RespText 88
Assert 'F1 GB18030 extended char decodes correctly' ([string]$t88 -match $gbChar) ([string]$t88)
Assert 'F1 GB18030 replace keeps GB18030 bytes' (([System.Text.Encoding]::GetEncoding('GB18030').GetString([System.IO.File]::ReadAllBytes($gbxFile))) -eq ('X' + $gbChar + 'y')) '[gbx content check]'
$t90 = Get-RespText 90
Assert 'F2 UTF-8 with stray NUL stays readable' (([string]$t90 -match 'alpha') -and ([string]$t90 -match 'beta')) ([string]$t90)
Assert 'F2 replace applies on UTF-8 with stray NUL' (([System.Text.Encoding]::ASCII.GetString([System.IO.File]::ReadAllBytes($nulFile))) -eq ('alpha' + [char]0 + ' BETA')) '[nul8 content check]'
$t92 = Get-RespText 92
Assert 'F1 GB18030 latin-1 char decodes correctly' ([string]$t92 -match [string][char]0xE9) ([string]$t92)
$t93 = Get-RespText 93
Assert 'F1 GB18030 emoji decodes correctly' ([string]$t93 -match ([string][char]0xD83D + [string][char]0xDE00)) ([string]$t93)
$t94 = Get-RespText 94
Assert 'F2 short BOM-less utf16 reads correctly' ([string]$t94 -match 'hi') ([string]$t94)
$t95 = Get-RespText 95
Assert 'F2 GB18030 four-byte symbol decodes correctly' ([string]$t95 -match [string][char]0x2600) ([string]$t95)
$t96 = Get-RespText 96
Assert 'F2 GB18030 PUA char decodes correctly' ([string]$t96 -match $puaText) ([string]$t96)

# --- 0.4.0 regressions (glob / sampling / dedup / TOON) ---
$t97 = Get-RespText 97
Assert 'glob ** spans dirs' ((([string]$t97).Contains('g97.txt')) -and (([string]$t97).Contains('sub97\nested.txt'))) ([string]$t97)
Assert 'glob header format' ([string]$t97 -match 'match\(es\) for \*\*/\*\.txt') ([string]$t97)
$t98 = Get-RespText 98
Assert 'glob bare pattern root-only' (([string]$t98.Contains('g97.txt')) -and ([string]$t98 -notmatch 'nested')) ([string]$t98)
$t99 = Get-RespText 99
Assert 'run middle sampled note' (([string]$t99).Contains('middle sampled')) ([string]$t99)
Assert 'run sampling has L numbers' ([string]$t99 -match 'L\d+:') ([string]$t99)
Assert 'run error line kept with number' (([string]$t99).Contains('ERROR disk full')) ([string]$t99)
$t100 = Get-RespText 100
$t101 = Get-RespText 101
Assert 'dedup second identical run -> replay' ((([string]$t101).Contains('[zops:dedup] replayed cached output')) -and (([string]$t101).Contains('padline 200'))) ([string]$t101)
$t102 = Get-RespText 102
Assert 'dedup force bypasses' (([string]$t102.Contains('padline 200')) -and ([string]$t102 -notmatch 'zops:dedup')) ([string]$t102)
$t103 = Get-RespText 103
Assert 'TOON uniform array table' ((([string]$t103).Contains('TOON lossless')) -and (([string]$t103).Contains('{name,input,output}')) -and (([string]$t103).Contains('a,1,2'))) ([string]$t103)
$t104 = Get-RespText 104
Assert 'TOON non-uniform stays JSON' (([string]$t104 -notmatch 'TOON') -and ([string]$t104 -match '\{')) ([string]$t104)

# --- 0.4.1 regressions (round-14 audit R14-1..R14-9) ---
$t105 = Get-RespText 105
Assert 'R14-1 glob newest-first (hashtable sort)' ([string]$t105 -match '(?m)^newest\.txt') ([string]$t105)
Assert 'R14-2 sampling footer has no TAB' ([string]$t99 -notmatch "`t") '[t99 footer]'
$t106 = Get-RespText 106
Assert 'R14-3 TOON accepts decimal values' ([string]$t106 -match 'TOON lossless') ([string]$t106)
$t107 = Get-RespText 107
Assert 'R14-4 TOON header keys CSV-escaped' ([string]$t107 -match '"a,b"') ([string]$t107)
$t108 = Get-RespText 108
Assert 'R14-5 error-dense output still samples' (([string]$t108 -match 'middle sampled') -and ([string]$t108 -match 'ERROR') -and ([string]$t108 -match 'L\d+:')) ([string]$t108)
$t109 = Get-RespText 109
Assert 'R14-6 CRLF fallback emits no CR' ([string]$t109 -notmatch "`r") ([string]$t109)
$t111 = Get-RespText 111
Assert 'R14-7 junction loop skipped by glob' (([string]$t111 -match 'jt\.txt') -and ([string]$t111 -notmatch 'self\\')) ([string]$t111)
$t112 = Get-RespText 112
Assert 'R14-8 larger budget is a fresh dedup key' (([string]$t112 -notmatch 'zops:dedup') -and ([string]$t112 -match 'padline 200')) ([string]$t112)
Assert 'R14-9 tail window covers last real line' ([string]$t99 -match 'line 300') '[t99 tail]'

# --- 0.4.2 regressions (round-16 audit R16-1..R16-3) ---
if ($r16port -gt 0) {
    $t113 = Get-RespText 113
    $t114 = Get-RespText 114
    Assert 'R16-1 keep-alive stub call 1 -> 200' ([string]$t113 -match 'status: 200') ([string]$t113)
    Assert 'R16-1 keep-alive stub call 2 -> 200 (no timeout spike)' ([string]$t114 -match 'status: 200') ([string]$t114)
    if ($null -ne $stubProc -and -not $stubProc.HasExited) { try { $stubProc.Kill() } catch {} }
} else {
    Write-Output 'SKIP  R16-1 stub unavailable (no free loopback port)'
}
$readmeEn = [System.IO.File]::ReadAllText((Join-Path (Join-Path $PSScriptRoot '..') 'README.md'))
$readmeZh = [System.IO.File]::ReadAllText((Join-Path (Join-Path $PSScriptRoot '..') 'README.zh-CN.md'))
Assert 'notes description shows per-file store + 8000 cap' ((($outText -match 'one markdown file per note') -and ($outText -match 'value max 8000 chars')) -and (($outText -notmatch '64KB') -and ($readmeEn.Contains('8000 chars each')) -and ($readmeZh.Contains('8000')))) 'notes v2 contract not reflected in tools/list or READMEs'
Assert 'R16-3 UA version not hardcoded 0.3' (-not ([System.IO.File]::ReadAllText($server).Contains('zops-http/0.3'))) 'zops-http/0.3 literal still present'

# --- 0.3.11 regressions (polish round P-1..P-4) ---
$t115 = Get-RespText 115
Assert 'P-1 glob show_hidden:false excludes hidden' (([string]$t115 -match 'v\.txt') -and ([string]$t115 -notmatch 'h\.txt')) ([string]$t115)
$t116 = Get-RespText 116
Assert 'P-1 glob default includes hidden' ([string]$t116 -match 'h\.txt') ([string]$t116)
$t117 = Get-RespText 117
Assert 'P-2 lone CR normalized in run output' ([string]$t117 -notmatch "`r") ([string]$t117)
$t118 = Get-RespText 118
Assert 'P-2 passthrough output has no CRLF' ([string]$t118 -notmatch "`r") ([string]$t118)
$footerN = '?'
if ([string]$t108 -match 'error lines kept \((\d+)\)') { $footerN = $Matches[1] }
$errVisible = [regex]::Matches([string]$t108, 'L\d+: ERROR').Count
Assert 'P-3 footer kept-count equals displayed error lines' (($footerN -ne '?') -and ([int]$footerN -eq $errVisible) -and ($errVisible -ge 10)) ('footer: ' + $footerN + ', visible: ' + $errVisible)
# zh phrase built from codepoints - this file must stay pure ASCII
$zhIc = [string][char]0x4E0D + [char]0x533A + [char]0x5206 + [char]0x5927 + [char]0x5C0F + [char]0x5199
Assert 'P-4 replace IgnoreCase documented' (($outText -match 'case-insensitive \(fixed since 0\.3\.0') -and ($readmeEn.Contains('case-insensitive')) -and ($readmeZh.Contains($zhIc))) 'replace IgnoreCase not documented'

# --- 0.3.12 feature regressions (round-19 F1-F3) ---
Assert 'F1 legacy migration on first notes call' ([string](Get-RespText 12) -match 'migrated 2 notes from legacy store') ([string](Get-RespText 12))
$t119 = Get-RespText 119
Assert 'F1 set overwrote existing (audit line)' ([string]$t119 -match 'overwrote existing note \(3 chars\)') ([string]$t119)
$t120 = Get-RespText 120
Assert 'F1 list names only (migration not repeated)' (((([string]$t120 -match '- alpha \(') -and ([string]$t120 -match '- beta \(')) -and ([string]$t120 -notmatch 'BETA-CONTENT')) -and ([string]$t120 -notmatch 'migrated')) ([string]$t120)
$t121 = Get-RespText 121
Assert 'F1 get overwritten value' ([string]$t121 -match 'NEW-ALPHA') ([string]$t121)
$t122 = Get-RespText 122
Assert 'F1 get migrated content' ([string]$t122 -match 'BETA-CONTENT-XYZ') ([string]$t122)
$r19bak = Join-Path $r19notes 'alpha.bak'
$bakOk = ([System.IO.File]::Exists($r19bak)) -and (([System.IO.File]::ReadAllText($r19bak)) -eq 'SECOND-ALPHA')
$t126 = Get-RespText 126
Assert 'F1 delete keeps .bak + audit line' (([string]$t126 -match 'deleted existing note') -and $bakOk) ([string]$t126)
Assert 'F1 path-separator key -> isError' ($resp[124].result.isError -eq $true) (Get-RespText 124)
Assert 'F1 8000-char value writable' ($resp[125].result.isError -eq $false) (Get-RespText 125)
# --- 0.3.13 regressions (round-21: drop brief -> 17 tools + PS5.1 hardening) ---
Assert 'brief removed: unknown tool -> isError' ($resp[127].result.isError -eq $true) (Get-RespText 127)
Assert 'tools/list is 17 (no brief)' (($names.Count -eq 17) -and ($names -notcontains 'brief')) ('count: ' + $names.Count)
$r21bom = if ([System.IO.File]::Exists($r21ps)) { [System.IO.File]::ReadAllBytes($r21ps) } else { @() }
Assert 'write .ps1 non-ASCII -> UTF-8 BOM' (($r21bom.Length -ge 3) -and ($r21bom[0] -eq 0xEF) -and ($r21bom[1] -eq 0xBB) -and ($r21bom[2] -eq 0xBF)) ('len: ' + $r21bom.Length)
$t129 = Get-RespText 129
Assert 'PS51-F1 status non-git dir clean' ((([string]$t129 -match 'git: not a repository')) -and ([string]$t129 -notmatch 'fatal')) ([string]$t129)
Assert 'doctor shell powershell line carries version' ([string](Get-RespText 11) -match 'OK\s+shell powershell -> powershell 5\.') ([string](Get-RespText 11))
# R22-1 regressions (round-22)
if ($r22ok) {
    $t130 = Get-RespText 130
    Assert 'R22-1 staged count uses index column only' ([string]$t130 -match 'dirty 2 file\(s\) \(1 staged\)') ([string]$t130)
} else {
    Write-Output 'SKIP  R22-1 git fixture unavailable'
}
# --- R25 regressions (A junction stats, C bash space-TEMP, D mixed-EOL, E literal replace) ---
if ($r25aOk) {
    $t131 = Get-RespText 131
    $r25fc = if ([string]$t131 -match 'files: (\d+) scanned') { [int]$Matches[1] } else { -1 }
    Assert 'R25-A status files count excludes junction loops' ($r25fc -eq 5) ('files: ' + $r25fc + ' | ' + ([string]$t131))
} else {
    Write-Output 'SKIP  R25-A junction unsupported here'
}
if ($r25bashOk) {
    $t134 = Get-RespText 134
    Assert 'R25-C shell=bash survives space in TEMP' ([string]$t134 -match 'BASH-SPACE-OK') ([string]$t134)
} else {
    Write-Output 'SKIP  R25-C bash not installed'
}
$r25want = 'a' + [char]13 + [char]10 + 'B' + [char]10 + 'c'
$r25got = if ([System.IO.File]::Exists($r25mix)) { [System.IO.File]::ReadAllText($r25mix) } else { '' }
Assert 'R25-D mixed-EOL edit keeps unrelated EOL bytes' ($r25got -ceq $r25want) ('got char-codes: ' + (($r25got.ToCharArray() | ForEach-Object { [int]$_ }) -join ','))
$r25eText = if ([System.IO.File]::Exists($r25e)) { [System.IO.File]::ReadAllText($r25e) } else { '' }
Assert 'R25-E replace replacement is literal (dollar-amp kept)' ($r25eText -ceq 'a$&c') ('got: ' + $r25eText)

# --- P5 (milestone): .ps1 outline via in-box AST ---
$t140 = Get-RespText 140
Assert 'P5 outline .ps1 AST catches function+param+class' (((([string]$t140 -match 'Get-Thing') -and ([string]$t140 -match 'param\(')) -and ([string]$t140 -match 'class Widget')) -and ([string]$t140 -notmatch 'ast-failed')) ([string]$t140)
$t141 = Get-RespText 141
Assert 'P5 outline .ps1 parse-error falls back to regex with note' ((([string]$t141 -match 'ast-failed') -and ([string]$t141 -match 'function Broken'))) ([string]$t141)
# --- MS1-5 (fix round): AST outline line numbers on lone-CR / mixed-EOL files ---
$t142 = Get-RespText 142
Assert 'MS1-5 outline lone-CR .ps1 keeps parser line numbers' ((((($t142 -match '(?m)^3: function Get-CrThing') -and ($t142 -match '(?m)^4: param\(\$v\)')) -and ($t142 -notmatch 'no definitions matched'))) -and ($t142 -notmatch 'ast-failed')) ([string]$t142)
$t143 = Get-RespText 143
Assert 'MS1-5 outline mixed-CR .ps1 class line not mislabeled' ((((($t143 -match '(?m)^3: class CrMix') -and ($t143 -notmatch '(?m)^3: \}')) -and ($t143 -notmatch 'no definitions matched'))) -and ($t143 -notmatch 'ast-failed')) ([string]$t143)

# --- P4 (milestone): read-only mode gate, second server run with ZOPS_READONLY=1 ---
$roIn = Join-Path $tmp 'ro-in.jsonl'
$roOut = Join-Path $tmp 'ro-out.jsonl'
$roErr = Join-Path $tmp 'ro-err.txt'
$reqsRo = @()
$reqsRo += '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2024-11-05"}}'
$reqsRo += '{"jsonrpc":"2.0","id":2,"method":"tools/list"}'
$reqsRo += (Req 3 'edit' @{ path = $plain; find = 'alpha'; replace = 'nope' })
$roNew = Join-Path $tmp 'ro-created.txt'
$reqsRo += (Req 4 'write' @{ path = $roNew; content = 'should not exist' })
$reqsRo += (Req 5 'replace' @{ path = $tmp; pattern = 'gamma'; replace = 'G'; include = 'plain.txt'; apply = 1 })
$reqsRo += (Req 6 'replace' @{ path = $tmp; pattern = 'alpha'; replace = 'X'; include = 'plain.txt' })
$reqsRo += (Req 7 'notes' @{ action = 'set'; key = 'ro-test'; value = 'x' })
$reqsRo += (Req 8 'notes' @{ action = 'list' })
[System.IO.File]::WriteAllLines($roIn, $reqsRo, (New-Object System.Text.UTF8Encoding($false)))
$oldRo = $env:ZOPS_READONLY
$env:ZOPS_READONLY = '1'
$cmdRo = '/c chcp 65001 >nul & ' + $psExe + ' -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "' + $server + '" < "' + $roIn + '" > "' + $roOut + '" 2> "' + $roErr + '"'
$procRo = Start-Process cmd -ArgumentList $cmdRo -PassThru -WindowStyle Hidden
if ($null -ne $oldRo -and $oldRo -ne '') { $env:ZOPS_READONLY = $oldRo } else { Remove-Item Env:\ZOPS_READONLY -ErrorAction SilentlyContinue }
if (-not $procRo.WaitForExit(60000)) { try { $procRo.Kill() } catch {} }
$roText = ''
for ($roTry = 0; $roTry -lt 10; $roTry++) {
    try { $roText = [System.IO.File]::ReadAllText($roOut, [System.Text.Encoding]::UTF8); break } catch { Start-Sleep -Milliseconds 500 }
}
$respRo = @{}
foreach ($line in @(($roText -replace "`r`n", "`n") -split "`n")) {
    if ($line.Trim() -eq '') { continue }
    try { $m = ConvertFrom-Json $line; $respRo[[int]$m.id] = $m } catch {}
}
function Get-RoText([int]$id) {
    $m = $respRo[$id]
    if ($null -eq $m) { return $null }
    return [string]$m.result.content[0].text
}
$roReady = ($respRo.Count -ge 7)
Assert 'P4 ro-mode server answered all requests' ($roReady) ('responses: ' + $respRo.Count)
Assert 'P4 ro edit refused' ((($respRo[3].result.isError -eq $true)) -and ((Get-RoText 3) -match 'read-only')) (Get-RoText 3)
Assert 'P4 ro write refused and file not created' ((($respRo[4].result.isError -eq $true)) -and ((Get-RoText 4) -match 'read-only') -and (-not [System.IO.File]::Exists($roNew))) (Get-RoText 4)
Assert 'P4 ro replace apply refused' ((($respRo[5].result.isError -eq $true)) -and ((Get-RoText 5) -match 'read-only')) (Get-RoText 5)
$tRo6 = Get-RoText 6
Assert 'P4 ro replace dry-run still allowed' ((($respRo[6].result.isError -eq $false)) -and (([string]$tRo6 -match 'DRY-RUN'))) ([string]$tRo6)
Assert 'P4 ro notes set refused' ((($respRo[7].result.isError -eq $true)) -and ((Get-RoText 7) -match 'read-only')) (Get-RoText 7)
$tRo8 = Get-RoText 8
Assert 'P4 ro notes list still allowed' ((($respRo[8].result.isError -eq $false)) -and (([string]$tRo8 -match 'zops:notes'))) ([string]$tRo8)
$roTools = @($respRo[2].result.tools | ForEach-Object { $_.name + '|' + $_.description })
$roMarked = @($roTools | Where-Object { $_ -match 'READ-ONLY MODE' } | ForEach-Object { (($_ -split '\|')[0]).Trim() })
$roMarkedSorted = (@($roMarked | Sort-Object)) -join ','
Assert 'P4 ro tools/list marks the 4 write tools' ((($roTools.Count -eq 17) -and ($roMarkedSorted -ceq 'edit,notes,replace,write'))) ('count: ' + $roTools.Count + ' sorted: ' + $roMarkedSorted)

# --- P7 (milestone): conditional pack tool, third server run with ZOPS_PACK=1 ---
Assert 'P7 pack disabled without opt-in -> isError' ((($resp[150].result.isError -eq $true)) -and ((Get-RespText 150) -match 'pack is disabled')) (Get-RespText 150)
$pkRoot = Join-Path $tmp 'pkrepo'
[void][System.IO.Directory]::CreateDirectory((Join-Path $pkRoot 'ignored'))
$u8n = New-Object System.Text.UTF8Encoding($false)
[System.IO.File]::WriteAllText((Join-Path $pkRoot '.gitignore'), ('ignored/' + "`n" + '*.log' + "`n" + '# cmt'), $u8n)
[System.IO.File]::WriteAllText((Join-Path $pkRoot 'a.txt'), 'PACKMARKER123 alpha content', $u8n)
[System.IO.File]::WriteAllText((Join-Path $pkRoot 'b.py'), ('def beta():' + "`n" + '    return 1'), $u8n)
$pkIgnFile = Join-Path (Join-Path $pkRoot 'ignored') 'skipme.txt'
[System.IO.File]::WriteAllText($pkIgnFile, 'IGNOREDSHOULDNOTAPPEAR', $u8n)
[System.IO.File]::WriteAllText((Join-Path $pkRoot 'app.log'), 'LOGSHOULDNOTAPPEAR', $u8n)
[System.IO.File]::WriteAllText((Join-Path $pkRoot 'id_rsa'), 'KEYSHOULDNOTAPPEAR', $u8n)
$pkBytes = New-Object byte[] 64
$pkBytes[0] = 77; $pkBytes[1] = 90
[System.IO.File]::WriteAllBytes((Join-Path $pkRoot 'fake.bin'), $pkBytes)
$pkIn = Join-Path $tmp 'pk-in.jsonl'
$pkOut = Join-Path $tmp 'pk-out.jsonl'
$pkErr = Join-Path $tmp 'pk-err.txt'
$pkD1 = Join-Path $tmp 'pk-digest.md'
$pkD2 = Join-Path $tmp 'pk-struct.md'
$pkD3 = Join-Path $tmp 'pk-ovr.md'
# MS1-3/MS1-6 fixture: slash directory pattern ('sub/build') and a bare-name
# pattern ('out') that must not swallow the ordinary file 'checkout'
$pkRoot2 = Join-Path $tmp 'pkrepo2'
[void][System.IO.Directory]::CreateDirectory((Join-Path $pkRoot2 'sub'))
[System.IO.File]::WriteAllText((Join-Path $pkRoot2 '.gitignore'), ('sub/build' + "`n" + 'out' + "`n"), $u8n)
[System.IO.File]::WriteAllText((Join-Path $pkRoot2 'sub\build'), 'SLASHDIR-CONTENT', $u8n)
[System.IO.File]::WriteAllText((Join-Path $pkRoot2 'checkout'), 'CHECKOUT-CONTENT', $u8n)
[System.IO.File]::WriteAllText((Join-Path $pkRoot2 'out'), 'OUTFILE-CONTENT', $u8n)
[System.IO.File]::WriteAllText((Join-Path $pkRoot2 'z.txt'), 'ZCONTENT-MS1', $u8n)
$pkD4 = Join-Path $tmp 'pk-digest4.md'
# MS1-2 fixture: forward-slash out path inside the repo (used to self-embed)
$pkSlashOut = ($pkRoot -replace '\\', '/') + '/pk-slash.md'
$reqsPk = @()
$reqsPk += '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2024-11-05"}}'
$reqsPk += '{"jsonrpc":"2.0","id":2,"method":"tools/list"}'
$reqsPk += (Req 3 'pack' @{ path = $pkRoot; out = $pkD1; mode = 'full' })
$reqsPk += (Req 4 'pack' @{ path = $pkRoot; out = $pkD2; mode = 'structure' })
$reqsPk += (Req 5 'pack' @{ path = $pkRoot; out = $pkD3 })
$reqsPk += (Req 6 'pack' @{ path = $pkRoot; out = $pkD3 })
# MS1-1: no out at all -> documented default <root>\<leaf>.zops-pack.md
$reqsPk += (Req 7 'pack' @{ path = $pkRoot })
# MS1-2: slash-style out written twice (2nd with overwrite) must not embed itself
$reqsPk += (Req 8 'pack' @{ path = $pkRoot; out = $pkSlashOut })
$reqsPk += (Req 9 'pack' @{ path = $pkRoot; out = $pkSlashOut; overwrite = 1 })
# MS1-3 + MS1-6: gitignore semantics on pkrepo2
$reqsPk += (Req 10 'pack' @{ path = $pkRoot2; out = $pkD4 })
[System.IO.File]::WriteAllLines($pkIn, $reqsPk, $u8n)
$oldPk = $env:ZOPS_PACK
$env:ZOPS_PACK = '1'
$cmdPk = '/c chcp 65001 >nul & ' + $psExe + ' -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "' + $server + '" < "' + $pkIn + '" > "' + $pkOut + '" 2> "' + $pkErr + '"'
$procPk = Start-Process cmd -ArgumentList $cmdPk -PassThru -WindowStyle Hidden
if ($null -ne $oldPk -and $oldPk -ne '') { $env:ZOPS_PACK = $oldPk } else { Remove-Item Env:\ZOPS_PACK -ErrorAction SilentlyContinue }
if (-not $procPk.WaitForExit(60000)) { try { $procPk.Kill() } catch {} }
$pkText = ''
for ($pkTry = 0; $pkTry -lt 10; $pkTry++) {
    try { $pkText = [System.IO.File]::ReadAllText($pkOut, [System.Text.Encoding]::UTF8); break } catch { Start-Sleep -Milliseconds 500 }
}
$respPk = @{}
foreach ($line in @(($pkText -replace "`r`n", "`n") -split "`n")) {
    if ($line.Trim() -eq '') { continue }
    try { $m = ConvertFrom-Json $line; $respPk[[int]$m.id] = $m } catch {}
}
$pkNames = @($respPk[2].result.tools | ForEach-Object { $_.name })
Assert 'P7 pack tools/list adds pack (18)' ((($pkNames.Count -eq 18) -and ($pkNames -contains 'pack'))) ('count: ' + $pkNames.Count)
$pkDigest = ''
if ([System.IO.File]::Exists($pkD1)) { $pkDigest = [System.IO.File]::ReadAllText($pkD1, [System.Text.Encoding]::UTF8) }
Assert 'P7 pack full digest: header + token estimate + embedded content' ((($respPk[3].result.isError -eq $false)) -and ($pkDigest.Contains('zops pack digest')) -and ($pkDigest.Contains('estimated tokens')) -and ($pkDigest.Contains('PACKMARKER123'))) ('err: ' + [string]$respPk[3].result.content[0].text)
$pkDigest2 = ''
if ([System.IO.File]::Exists($pkD2)) { $pkDigest2 = [System.IO.File]::ReadAllText($pkD2, [System.Text.Encoding]::UTF8) }
Assert 'P7 pack skips gitignored+credentials+binary (counted)' ((($pkDigest.Contains('files: 3 included')) -and ($pkDigest.Contains('2 gitignored')) -and ($pkDigest.Contains('1 credential-shaped')) -and ($pkDigest.Contains('1 binary'))) -and (-not ($pkDigest.Contains('IGNOREDSHOULDNOTAPPEAR') -or $pkDigest.Contains('LOGSHOULDNOTAPPEAR') -or $pkDigest.Contains('KEYSHOULDNOTAPPEAR') -or $pkDigest.Contains('fake.bin')))) ('digest head: ' + $pkDigest.Substring(0, [Math]::Min(300, $pkDigest.Length)))
Assert 'P7 pack structure mode lists paths without content' ((($respPk[4].result.isError -eq $false)) -and ($pkDigest2.Contains('## FILE a.txt')) -and (-not $pkDigest2.Contains('PACKMARKER123'))) ('digest2 head: ' + $pkDigest2.Substring(0, [Math]::Min(300, $pkDigest2.Length)))
$tPk6 = $null
if ($null -ne $respPk[6]) { $tPk6 = [string]$respPk[6].result.content[0].text }
Assert 'P7 pack refuses overwrite without flag' ((($respPk[5].result.isError -eq $false)) -and (($respPk[6].result.isError -eq $true)) -and ($tPk6 -match 'digest file exists')) ([string]$tPk6)

# --- MS1-1/2/3/6 (fix round): pack out-arg and gitignore matching regressions ---
$tPk7 = $null
if ($null -ne $respPk[7]) { $tPk7 = [string]$respPk[7].result.content[0].text }
$pkDefault = Join-Path $pkRoot 'pkrepo.zops-pack.md'
$pkDefTxt = ''
if ([System.IO.File]::Exists($pkDefault)) { $pkDefTxt = [System.IO.File]::ReadAllText($pkDefault, [System.Text.Encoding]::UTF8) }
Assert 'MS1-1 pack without out writes <root>\<leaf>.zops-pack.md' ((((($respPk[7]) -and ($respPk[7].result.isError -eq $false)) -and ($pkDefTxt.Contains('## FILE a.txt'))) -and ($tPk7 -match 'pkrepo\.zops-pack\.md')) -and (-not $pkDefTxt.Contains('## FILE pkrepo.zops-pack.md'))) ('err7: ' + [string]$tPk7)
$pkSelfPath = Join-Path $pkRoot 'pk-slash.md'
$pkSelf = ''
if ([System.IO.File]::Exists($pkSelfPath)) { $pkSelf = [System.IO.File]::ReadAllText($pkSelfPath, [System.Text.Encoding]::UTF8) }
$tPk9 = $null
if ($null -ne $respPk[9]) { $tPk9 = [string]$respPk[9].result.content[0].text }
Assert 'MS1-2 slash-style out normalizes and never self-embeds' ((((($respPk[8].result.isError -eq $false) -and ($respPk[9].result.isError -eq $false)) -and ($pkSelf.Contains('## FILE a.txt'))) -and (-not $pkSelf.Contains('## FILE pk-slash.md'))) -and ($tPk9 -match [regex]::Escape($pkSelfPath))) ('err9: ' + [string]$tPk9 + ' self: ' + $pkSelf.Substring(0, [Math]::Min(200, $pkSelf.Length)))
$pkD4Txt = ''
if ([System.IO.File]::Exists($pkD4)) { $pkD4Txt = [System.IO.File]::ReadAllText($pkD4, [System.Text.Encoding]::UTF8) }
Assert 'MS1-3 slash gitignore pattern sub/build ignored' (((($respPk[10].result.isError -eq $false)) -and (-not $pkD4Txt.Contains('SLASHDIR-CONTENT'))) -and (-not $pkD4Txt.Contains('## FILE sub\build'))) ('digest4: ' + $pkD4Txt.Substring(0, [Math]::Min(200, $pkD4Txt.Length)))
Assert 'MS1-6 bare out ignores the file out but keeps checkout' ((((($pkD4Txt.Contains('CHECKOUT-CONTENT')) -and ($pkD4Txt.Contains('## FILE checkout'))) -and (-not $pkD4Txt.Contains('OUTFILE-CONTENT'))) -and (-not $pkD4Txt.Contains('## FILE out'))) -and ($pkD4Txt.Contains('files: 3 included'))) ('digest4: ' + $pkD4Txt.Substring(0, [Math]::Min(200, $pkD4Txt.Length)))

# --- MS1-4 (fix round): RO notes list with a legacy store must be zero-write ---
$ro2Data = Join-Path $tmp 'ro2data'
[void][System.IO.Directory]::CreateDirectory((Join-Path $ro2Data 'notes'))
$ro2Legacy = Join-Path (Join-Path $ro2Data 'notes') ($r19hex + '.json')
[System.IO.File]::WriteAllText($ro2Legacy, '{"v":1,"notes":{"mk":"MK-LEGACY"}}', $u8n)
$ro2Ws = Join-Path (Join-Path $ro2Data 'notes') $r19hex
$ro2In = Join-Path $tmp 'ro2-in.jsonl'
$ro2Out = Join-Path $tmp 'ro2-out.jsonl'
$ro2Err = Join-Path $tmp 'ro2-err.txt'
$reqsRo2 = @()
$reqsRo2 += '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2024-11-05"}}'
$reqsRo2 += (Req 2 'notes' @{ action = 'list' })
[System.IO.File]::WriteAllLines($ro2In, $reqsRo2, $u8n)
$oldRo2 = $env:ZOPS_READONLY
$oldData2 = $env:ZOPS_DATA_DIR
$env:ZOPS_READONLY = '1'
$env:ZOPS_DATA_DIR = $ro2Data
$cmdRo2 = '/c chcp 65001 >nul & ' + $psExe + ' -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "' + $server + '" < "' + $ro2In + '" > "' + $ro2Out + '" 2> "' + $ro2Err + '"'
$procRo2 = Start-Process cmd -ArgumentList $cmdRo2 -PassThru -WindowStyle Hidden
if ($null -ne $oldRo2 -and $oldRo2 -ne '') { $env:ZOPS_READONLY = $oldRo2 } else { Remove-Item Env:\ZOPS_READONLY -ErrorAction SilentlyContinue }
if ($null -ne $oldData2 -and $oldData2 -ne '') { $env:ZOPS_DATA_DIR = $oldData2 } else { Remove-Item Env:\ZOPS_DATA_DIR -ErrorAction SilentlyContinue }
if (-not $procRo2.WaitForExit(60000)) { try { $procRo2.Kill() } catch {} }
$ro2Text = ''
for ($ro2Try = 0; $ro2Try -lt 10; $ro2Try++) {
    try { $ro2Text = [System.IO.File]::ReadAllText($ro2Out, [System.Text.Encoding]::UTF8); break } catch { Start-Sleep -Milliseconds 500 }
}
$respRo2 = @{}
foreach ($line in @(($ro2Text -replace "`r`n", "`n") -split "`n")) {
    if ($line.Trim() -eq '') { continue }
    try { $m = ConvertFrom-Json $line; $respRo2[[int]$m.id] = $m } catch {}
}
$tRo2 = $null
if ($null -ne $respRo2[2]) { $tRo2 = [string]$respRo2[2].result.content[0].text }
Assert 'MS1-4 ro notes list allowed with legacy store' ((((($respRo2.Count -ge 2)) -and ($respRo2[2].result.isError -eq $false))) -and ($tRo2 -match 'zops:notes')) ('responses: ' + $respRo2.Count)
Assert 'MS1-4 ro notes list zero-write (no dir, no md, no rename)' ((((-not [System.IO.Directory]::Exists($ro2Ws)) -and [System.IO.File]::Exists($ro2Legacy)) -and (-not [System.IO.File]::Exists($ro2Legacy + '.bak-legacy-notes'))) -and (-not [System.IO.File]::Exists((Join-Path $ro2Ws 'mk.md')))) ('wsdir exists: ' + [System.IO.Directory]::Exists($ro2Ws) + ' legacy intact: ' + [System.IO.File]::Exists($ro2Legacy) + ' bak: ' + [System.IO.File]::Exists($ro2Legacy + '.bak-legacy-notes'))
Assert 'MS1-4 ro notes list discloses unmigrated legacy' ($tRo2 -match 'legacy notes store present, not migrated') ([string]$tRo2)

# --- P6 (milestone): docs-vs-server drift asserts (KEEP THESE LAST) ---
$readmePath = Join-Path (Split-Path $PSScriptRoot -Parent) 'README.md'
$rl = @([System.IO.File]::ReadAllLines($readmePath))
$inToolsSec = $false
$rdNames = @()
foreach ($l in $rl) {
    if ($l -match '^##\s') { $inToolsSec = ($l -match '^##\s+The\s+17\s+tools'); continue }
    if ($inToolsSec -and $l -match '^\|\s*`([a-z0-9]+)`\s*\|') { $rdNames += $Matches[1] }
}
$sortedRd = (@($rdNames | Sort-Object)) -join ','
$sortedSrv = (@($names | Sort-Object)) -join ','
Assert 'P6 README tools table == tools/list set' ((($rdNames.Count -eq 17) -and ($sortedRd -ceq $sortedSrv))) ('readme: ' + $sortedRd + ' | server: ' + $sortedSrv)
$rdCount = 0
foreach ($l in $rl) { if ($l -match '(\d+)\s+end-to-end assertions') { $rdCount = [int]$Matches[1]; break } }
Assert 'P6 README assertion count matches suite' (($pass + $fail + 1) -eq $rdCount) ('readme says ' + $rdCount + '; this assert makes the executed total ' + ($pass + $fail + 1))

Set-Location ([System.IO.Path]::GetTempPath())
if ($fail -gt 0) {
    Write-Output ''
    Write-Output '--- server stderr ---'
    if ([System.IO.File]::Exists($errFile)) { Write-Output ([System.IO.File]::ReadAllText($errFile)) }
}

try { [System.IO.Directory]::Delete($tmp, $true) } catch {}
Write-Output ''
Write-Output ('zops stdio tests: ' + $pass + ' passed, ' + $fail + ' failed')
if ($fail -gt 0) { exit 1 } else { exit 0 }
