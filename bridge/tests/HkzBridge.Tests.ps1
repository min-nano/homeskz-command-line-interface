# Pester 5 tests for the bridge. Run on Windows:
#   Invoke-Pester -Path bridge/tests
# They never operate HomesKZ: app.open only gets arguments it rejects, and the UI
# tools use a fake hkz-ui.ps1 written to TestDrive, or the real one pointed at a
# window title that does not exist.

BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\HkzBridge.psm1') -Force

    function Get-Args([string]$Json) { ConvertFrom-Json -InputObject $Json }

    function New-Request([string]$Spool, [string]$Id, [string]$Body) {
        [System.IO.File]::WriteAllText((Join-Path $Spool "$Id.req.json"), $Body)
    }

    function Read-Response([string]$Spool, [string]$Id) {
        ConvertFrom-Json -InputObject ([System.IO.File]::ReadAllText((Join-Path $Spool "$Id.res.json")))
    }
}

Describe 'Invoke-HkzTool' {
    It 'answers ping' {
        $r = Invoke-HkzTool 'ping' (Get-Args '{}')
        $r.ok | Should -BeTrue
        $r.result.protocol | Should -Be 0
        $r.result.homeskz_running | Should -BeOfType [bool]
    }

    It 'lists every tool with kind and status' {
        $r = Invoke-HkzTool 'tools' $null
        $r.ok | Should -BeTrue
        $names = @($r.result.tools | ForEach-Object { $_.name })
        $names | Should -Contain 'ui.press'
        $names | Should -Contain 'calc.run'
        foreach ($t in $r.result.tools) {
            $t.kind | Should -BeIn @('read', 'ui', 'app')
            $t.status | Should -BeIn @('available', 'todo')
        }
    }

    It 'rejects an unknown tool' {
        (Invoke-HkzTool 'nope' $null).error.code | Should -Be 'unknown_tool'
    }

    It 'answers not_implemented for <_>' -ForEach @('ifc.import', 'calc.run', 'report.export_pdf', 'ifc.export') {
        (Invoke-HkzTool $_ (Get-Args '{}')).error.code | Should -Be 'not_implemented'
    }

    It 'rejects app.open argument <json>' -ForEach @(
        @{ json = '{}' }
        @{ json = '{"path": 1}' }
        @{ json = '{"path": "C:\\a\\b.HK5 "}' }
        @{ json = '{"path": "b.HK5"}' }
        @{ json = '{"path": "C:\\a\\b.txt"}' }
        @{ json = '{"path": "C:\\no\\such\\file.HK5"}' }
    ) {
        (Invoke-HkzTool 'app.open' (Get-Args $json)).error.code | Should -Be 'invalid_args'
    }

    It 'rejects UI arguments <tool> <json>' -ForEach @(
        @{ tool = 'ui.tab'; json = '{}' }
        @{ tool = 'ui.press'; json = '{"name": ""}' }
        @{ tool = 'ui.press_at'; json = '{"panel": "10x20", "width": "1"}' }
        @{ tool = 'ui.press_at'; json = '{"panel": "10,20", "width": 1}' }
        @{ tool = 'ui.menu'; json = '{"path": []}' }
        @{ tool = 'ui.menu'; json = '{"path": ["a>b"]}' }
        @{ tool = 'ui.read'; json = '{"window": ""}' }
        @{ tool = 'ui.press_at'; json = '{"panel": "10x20", "width": 1, "offset": "1;2"}' }
        @{ tool = 'ui.set_text'; json = '{"name": "a"}' }
        @{ tool = 'ui.select'; json = '{"name": "a", "item": ""}' }
    ) {
        (Invoke-HkzTool $tool (Get-Args $json)).error.code | Should -Be 'invalid_args'
    }

    It 'passes on the error of hkz-ui.ps1 when no HomesKZ2 window matches' {
        $r = Invoke-HkzTool 'ui.read' (Get-Args '{"window": "hkz-test-no-such-window"}')
        $r.ok | Should -BeFalse
        $r.error.code | Should -Be 'tool_failed'
    }
}

Describe 'app.open command line' {
    It 'is exactly "<exe>" "<path>" with no trailing space' {
        $si = & (Get-Module HkzBridge) { New-HkzStartInfo 'C:\HomesKZ\HomesKZ2.exe' 'C:\work\a b.HK5' }
        $si.FileName | Should -Be 'C:\HomesKZ\HomesKZ2.exe'
        $si.Arguments | Should -BeExactly '"C:\work\a b.HK5"'
    }
}

Describe 'hkz-ui.ps1' {
    It 'prints one line of JSON with an error and exits 1 when no window matches' {
        $exe = (Get-Process -Id $PID).Path
        $out = @(& $exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot '..\hkz-ui.ps1') read -Window 'hkz-test-no-such-window')
        $LASTEXITCODE | Should -Be 1
        $out.Count | Should -Be 1
        (ConvertFrom-Json -InputObject $out[0]).error.code | Should -Be 'tool_failed'
    }
}

Describe 'hkz-ui.ps1 delegation' {
    BeforeAll {
        $fake = Join-Path $TestDrive 'fake-ui.ps1'
        Set-Content -LiteralPath $fake -Encoding Ascii -Value @'
param([string]$Command, [string]$Name, [string]$Panel, [int]$Width, [string]$Offset, [string]$Path, [string]$Text, [string]$Item, [string]$Window)
[Console]::OutputEncoding = New-Object System.Text.UTF8Encoding $false
if ($Name -eq 'missing') {
    [Console]::Out.WriteLine('{"error":{"code":"tool_failed","message":"no such button"}}')
    exit 1
}
if ($Name -eq 'hang') { Start-Sleep -Seconds 30 }
[Console]::Out.WriteLine((ConvertTo-Json -Compress -InputObject @{ command = $Command; name = $Name; panel = $Panel; width = $Width; offset = $Offset; path = $Path; text = $Text; item = $Item; window = $Window }))
'@
        # Point the module at the fake script through the same path Start-HkzBridge uses.
        & (Get-Module HkzBridge) { param($p) $script:Settings.UiScript = $p } $fake
    }
    AfterAll {
        & (Get-Module HkzBridge) { $script:Settings.UiScript = Join-Path $PSScriptRoot 'hkz-ui.ps1' }
    }

    It 'passes press -Name' {
        $r = Invoke-HkzTool 'ui.press' (Get-Args '{"name": "OK"}')
        $r.ok | Should -BeTrue
        $r.result.command | Should -Be 'press'
        $r.result.name | Should -Be 'OK'
    }

    It 'passes press-at -Panel -Width' {
        $r = Invoke-HkzTool 'ui.press_at' (Get-Args '{"panel": "640x480", "width": 120}')
        $r.result.command | Should -Be 'press-at'
        $r.result.panel | Should -Be '640x480'
        $r.result.width | Should -Be 120
    }

    It 'passes press-at -Offset' {
        (Invoke-HkzTool 'ui.press_at' (Get-Args '{"panel": "640x480", "width": 110, "offset": "12,34"}')).result.offset | Should -Be '12,34'
    }

    It 'passes set-text -Text unchanged: <text>' -ForEach @(
        @{ text = 'C:\hkz-work\box.ifc' }
        @{ text = 'a b' }
        @{ text = '' }
        @{ text = 'say "hi"\' }
        @{ text = "$([char]0x65E5)$([char]0x672C) \\server\share\" }
    ) {
        $json = ConvertTo-Json -Compress -InputObject @{ name = 'File'; text = $text }
        $r = Invoke-HkzTool 'ui.set_text' (Get-Args $json)
        $r.ok | Should -BeTrue
        $r.result.text | Should -BeExactly $text
    }

    It 'passes select -Item' {
        (Invoke-HkzTool 'ui.select' (Get-Args '{"name": "Level", "item": "RF"}')).result.item | Should -Be 'RF'
    }

    It 'stops hkz-ui.ps1 when it does not finish in time' {
        & (Get-Module HkzBridge) { $script:Settings.UiTimeoutSeconds = 2 }
        try {
            $r = Invoke-HkzTool 'ui.press' (Get-Args '{"name": "hang"}')
            $r.error.code | Should -Be 'tool_failed'
            $r.error.message | Should -Match 'did not finish'
        } finally {
            & (Get-Module HkzBridge) { $script:Settings.UiTimeoutSeconds = 45 }
        }
    }

    It 'passes -Window when window is given' {
        $r = Invoke-HkzTool 'ui.press' (Get-Args '{"name": "OK", "window": "IFC"}')
        $r.result.window | Should -Be 'IFC'
    }

    It 'joins the menu path with >' {
        (Invoke-HkzTool 'ui.menu' (Get-Args '{"path": ["File", "Open"]}')).result.path | Should -Be 'File>Open'
    }

    It 'turns a failing exit into the error it printed' {
        $r = Invoke-HkzTool 'ui.press' (Get-Args '{"name": "missing"}')
        $r.ok | Should -BeFalse
        $r.error.code | Should -Be 'tool_failed'
        $r.error.message | Should -Be 'no such button'
    }
}

Describe 'spool' {
    BeforeEach {
        $spool = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $spool | Out-Null
    }

    It 'claims, answers and removes a request' {
        New-Request $spool 'a1' '{"protocol":0,"tool":"ping","args":{}}'
        Invoke-HkzSpoolOnce $spool | Should -Be 1
        (Read-Response $spool 'a1').ok | Should -BeTrue
        (@(Get-ChildItem -LiteralPath $spool -Name) -join ',') | Should -Be 'a1.res.json'
    }

    It 'accepts a request with a UTF-8 BOM' {
        [System.IO.File]::WriteAllText((Join-Path $spool 'b.req.json'), '{"protocol":0,"tool":"ping","args":{}}', (New-Object System.Text.UTF8Encoding $true))
        Invoke-HkzSpoolOnce $spool | Should -Be 1
        (Read-Response $spool 'b').ok | Should -BeTrue
    }

    It 'answers bad_request to <body>' -ForEach @(
        @{ body = 'not json' }
        @{ body = '[]' }
        @{ body = '{"protocol":0}' }
        @{ body = '{"protocol":99,"tool":"ping"}' }
    ) {
        New-Request $spool 'c' $body
        Invoke-HkzSpoolOnce $spool | Should -Be 1
        (Read-Response $spool 'c').error.code | Should -Be 'bad_request'
    }

    It 'ignores files whose id is not allowed' {
        New-Request $spool 'bad.id' '{"protocol":0,"tool":"ping"}'
        Invoke-HkzSpoolOnce $spool | Should -Be 0
        Test-Path (Join-Path $spool 'bad.id.req.json') | Should -BeTrue
    }

    It 'answers interrupted for a request left running by a previous bridge' {
        Set-Content -LiteralPath (Join-Path $spool 'd.run') -Value '{}'
        Set-Content -LiteralPath (Join-Path $spool 'e.res.tmp') -Value 'x'
        Clear-HkzSpool $spool
        (Read-Response $spool 'd').error.code | Should -Be 'interrupted'
        Test-Path (Join-Path $spool 'd.run') | Should -BeFalse
        Test-Path (Join-Path $spool 'e.res.tmp') | Should -BeFalse
    }

    It 'holds the lock exclusively' {
        $lock = Lock-HkzSpool $spool
        try {
            { Lock-HkzSpool $spool } | Should -Throw
        } finally {
            $lock.Dispose()
        }
    }
}
