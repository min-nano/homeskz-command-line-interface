# Pester 5 tests of the HomesKZ module. Run in Windows PowerShell 5.1:
#   Invoke-Pester -Path HomesKZ/tests
# They never operate HomesKZ2: Open-HkzProject only gets arguments it rejects,
# and the screen operations are tried on a form of the test itself.

BeforeAll {
    $root = Join-Path $PSScriptRoot '..'
    Import-Module (Join-Path $root 'HomesKZ.psd1') -Force
    $script:Module = Get-Module HomesKZ
}

Describe 'module' {
    It 'exports the task commands only' {
        @(Get-Command -Module HomesKZ | ForEach-Object Name | Sort-Object) |
            Should -Be @('Add-HkzAdditionalLoad', 'Add-HkzAnchorBolt', 'Add-HkzBeam', 'Add-HkzBoardWall', 'Add-HkzColumn', 'Add-HkzDimensionPoint', 'Add-HkzFoundationBeam', 'Add-HkzHorizontalBrace', 'Add-HkzParapet', 'Add-HkzRoof', 'Close-HkzProject', 'Export-HkzAllowableStressReport', 'Export-HkzBeamReport', 'Export-HkzIfc', 'Export-HkzPermitReport', 'Export-HkzReport', 'Get-HkzBeam', 'Get-HkzColumn', 'Get-HkzFoundation', 'Get-HkzGridLine', 'Get-HkzIfcBeam', 'Import-HkzIfc', 'Invoke-HkzAllowableStressCalc', 'Invoke-HkzAutoInput', 'Invoke-HkzBeamCalc', 'Invoke-HkzCalc', 'Merge-HkzFoundationSlab', 'Move-HkzOpening', 'Open-HkzProject', 'Remove-HkzAnchorBolt', 'Remove-HkzAtticStorage', 'Remove-HkzBeam', 'Remove-HkzBearingWall', 'Remove-HkzFoundationBeam', 'Remove-HkzParapet', 'Resize-HkzOpening', 'Save-HkzProject', 'Set-HkzBeamLevel', 'Set-HkzBeamMinDepth', 'Set-HkzBrace', 'Set-HkzClearHeight', 'Set-HkzColumnBuckling', 'Set-HkzDesignerInfo', 'Set-HkzExternalForce', 'Set-HkzFoundation', 'Set-HkzFoundationSpec', 'Set-HkzLoadSetting', 'Set-HkzRoofSetting', 'Set-HkzSiteCondition', 'Split-HkzFoundationSlab', 'Switch-HkzBeamJoint', 'Undo-HkzEdit')
    }

    It 'has a valid manifest' {
        { Test-ModuleManifest (Join-Path $PSScriptRoot '..\HomesKZ.psd1') -ErrorAction Stop } | Should -Not -Throw
    }

    It 'keeps <_> UTF-8 with BOM' -ForEach @('HomesKZ.psm1', 'HomesKZ.psd1', 'Native.cs', 'tests\HomesKZ.Tests.ps1') {
        $bytes = [System.IO.File]::ReadAllBytes((Join-Path (Join-Path $PSScriptRoot '..') $_))
        $bytes[0..2] | Should -Be @(0xEF, 0xBB, 0xBF)
    }
}

Describe 'relative paths (#100)' {
    BeforeAll {
        # Absolute, wherever the process itself is.
        $script:Folder = (Get-Item -LiteralPath $TestDrive).FullName
        Set-Content -LiteralPath (Join-Path $script:Folder 'house.ifc') -Value 'x'
        Push-Location -LiteralPath $script:Folder
    }
    AfterAll { Pop-Location }

    It 'takes <path> from the current folder' -ForEach @(
        @{ path = 'house.ifc'; want = 'house.ifc' }
        @{ path = '.\house.ifc'; want = 'house.ifc' }
        @{ path = '.\not yet [1].pdf'; want = 'not yet [1].pdf' }
    ) {
        $full = & $script:Module { param($p) function Test-Resolve { [CmdletBinding()] param($p) Resolve-HkzPath $PSCmdlet $p }; Test-Resolve $p } $path
        $full | Should -Be (Join-Path $script:Folder $want)
    }

    It 'leaves an absolute path as it is' {
        $p = Join-Path $script:Folder 'a.pdf'
        & $script:Module { param($p) function Test-Resolve { [CmdletBinding()] param($p) Resolve-HkzPath $PSCmdlet $p }; Test-Resolve $p } $p | Should -Be $p
    }

    It 'rejects a path that is not a file' {
        { Export-HkzReport 'Variable:\report.pdf' -ProcessId 1 } | Should -Throw -ExceptionType ([System.ArgumentException])
    }

    It '<name> goes on to HomesKZ2' -ForEach @(
        @{ name = 'Export-HkzReport'; path = '.\out.pdf' }
        @{ name = 'Export-HkzPermitReport'; path = 'out.pdf' }
        @{ name = 'Export-HkzBeamReport'; path = 'out.pdf' }
        @{ name = 'Export-HkzAllowableStressReport'; path = 'out.pdf' }
        @{ name = 'Export-HkzIfc'; path = '.\out.ifc' }
        @{ name = 'Save-HkzProject'; path = 'out.HK5' }
        @{ name = 'Import-HkzIfc'; path = '.\house.ifc' }
    ) {
        { & $name $path -ProcessId 1 } | Should -Throw '*HomesKZ2 が起動していません*'
    }

    It 'names the file in full when it is not there' {
        { Open-HkzProject '.\no.HK5' } | Should -Throw "*$([WildcardPattern]::Escape((Join-Path $script:Folder 'no.HK5')))*"
    }
}

Describe '-WhatIf and -Confirm (#59)' {
    It 'every command but Get- and Open- has -WhatIf' {
        $without = @(Get-Command -Module HomesKZ | Where-Object { -not $_.Parameters.ContainsKey('WhatIf') } | ForEach-Object Name | Sort-Object)
        $without | Should -Be @('Get-HkzBeam', 'Get-HkzColumn', 'Get-HkzFoundation', 'Get-HkzGridLine', 'Get-HkzIfcBeam', 'Open-HkzProject')
    }

    It '<name> does not look for HomesKZ2 with -WhatIf' -ForEach @(
        @{ name = 'Remove-HkzBearingWall'; params = @{ Storey = 1; GridX = 41.5; GridY = 28 } }
        @{ name = 'Save-HkzProject'; params = @{} }
        @{ name = 'Close-HkzProject'; params = @{ DiscardChanges = $true } }
        @{ name = 'Set-HkzLoadSetting'; params = @{ DeadLoadPattern = @{ '屋根' = 'x' } } }
    ) {
        & $name @params -ProcessId 1 -WhatIf | Should -BeNullOrEmpty
    }

    It 'still checks the arguments with -WhatIf' {
        { Export-HkzReport -Path 'report.txt' -ProcessId 1 -WhatIf } | Should -Throw -ExceptionType ([System.ArgumentException])
    }

    It 'does not delete the old file with -WhatIf' {
        $pdf = Join-Path $TestDrive 'whatif.pdf'
        Set-Content -LiteralPath $pdf -Value 'x'
        Export-HkzReport -Path $pdf -Force -ProcessId 1 -WhatIf
        Get-Content -LiteralPath $pdf | Should -Be 'x'
    }

    It 'asks nothing without -Confirm' {
        # ConfirmImpact is Medium, below the default of $ConfirmPreference (High).
        { Remove-HkzBearingWall -Storey 1 -GridX 41.5 -GridY 28 -ProcessId 1 } | Should -Throw '*HomesKZ2 が起動していません*'
    }

    It 'writes the arguments given, without the common ones' {
        $bound = [ordered]@{ Storey = 1; Point = @(10, 12.5); ProcessId = 5; Force = [switch]$true; WhatIf = [switch]$true; MinDepth = @{ '軒桁' = 120 }; Path = 'x' }
        & $script:Module { param($b) Format-HkzArgument $b } $bound | Should -Be '（-Storey 1 -Point 10, 12.5 -Force -MinDepth 軒桁=120）'
        & $script:Module { param($b) Format-HkzArgument $b } @{ ProcessId = 5 } | Should -Be ''
    }
}

Describe 'names of the points (#61)' {
    It 'every command that takes a point names it -GridX and -GridY' {
        foreach ($c in @(Get-Command -Module HomesKZ)) {
            @($c.Parameters.Keys | Where-Object { $_ -in @('FromX', 'FromY', 'ToX', 'ToY', 'X', 'Y') }) | Should -BeNullOrEmpty -Because $c.Name
            if ($c.Parameters.ContainsKey('ToGridX')) { $c.Parameters.ContainsKey('GridX') | Should -BeTrue -Because $c.Name }
        }
    }

    It '<_> still takes -FromX, -FromY, -ToX and -ToY' -ForEach @('Add-HkzBoardWall', 'Add-HkzBeam', 'Add-HkzRoof', 'Add-HkzParapet') {
        $p = (Get-Command $_).Parameters
        $p['GridX'].Aliases | Should -Contain 'FromX'
        $p['GridY'].Aliases | Should -Contain 'FromY'
        $p['ToGridX'].Aliases | Should -Contain 'ToX'
        $p['ToGridY'].Aliases | Should -Contain 'ToY'
    }
}

Describe 'Export-HkzReport' {
    It 'rejects the path <path>' -ForEach @(
        @{ path = 'no-such-folder\report.pdf' }
        @{ path = 'C:\a\b.txt' }
        @{ path = 'C:\no\such\folder\report.pdf' }
    ) {
        { Export-HkzReport -Path $path } | Should -Throw -ExceptionType ([System.ArgumentException])
    }

    It 'does not replace a file without -Force' {
        $pdf = Join-Path $TestDrive 'exists.pdf'
        Set-Content -LiteralPath $pdf -Value 'x'
        { Export-HkzReport -Path $pdf } | Should -Throw '*-Force*'
        Test-Path -LiteralPath $pdf | Should -BeTrue
    }

    It 'does not touch HomesKZ2 with -Force when the file cannot be replaced' {
        $pdf = Join-Path $TestDrive 'locked.pdf'
        Set-Content -LiteralPath $pdf -Value 'x'
        $fs = [System.IO.File]::Open($pdf, 'Open', 'ReadWrite', 'None')
        try { { Export-HkzReport -Path $pdf -Force -ProcessId 1 } | Should -Throw -ExceptionType ([System.ArgumentException]) }
        finally { $fs.Dispose() }
    }
    It 'keeps the file with -Force when HomesKZ2 cannot write a new one' {
        $pdf = Join-Path $TestDrive 'keep.pdf'
        Set-Content -LiteralPath $pdf -Value 'x'
        { Export-HkzReport -Path $pdf -Force -ProcessId 1 } | Should -Throw '*HomesKZ2 が起動していません*'
        Get-Content -LiteralPath $pdf | Should -Be 'x'
    }
}

Describe 'commands that need HomesKZ2' {
    BeforeAll {
        # No main window of a process that is not HomesKZ2.
        $script:NoSuch = 1
    }

    It '<_> fails without a HomesKZ2 main window' -ForEach @('Invoke-HkzCalc', 'Import-HkzIfc', 'Close-HkzProject') {
        $params = @{ ProcessId = $script:NoSuch }
        if ($_ -eq 'Import-HkzIfc') {
            $ifc = Join-Path $TestDrive 'a.ifc'
            Set-Content -LiteralPath $ifc -Value 'ISO-10303-21;'
            $params.Path = $ifc
        }
        { & $_ @params } | Should -Throw '*HomesKZ2 が起動していません*'
    }
}

Describe 'calculations' {
    It '<cmd> takes -Calculation <calc>' -ForEach @(
        @{ cmd = 'Invoke-HkzCalc'; calc = '偏心率' }
        @{ cmd = 'Invoke-HkzCalc'; calc = '四分割法' }
        @{ cmd = 'Invoke-HkzCalc'; calc = '偏心率・四分割法' }
        @{ cmd = 'Invoke-HkzCalc'; calc = '柱小径' }
        @{ cmd = 'Invoke-HkzCalc'; calc = '接合部' }
        @{ cmd = 'Invoke-HkzCalc'; calc = '耐震等級' }
        @{ cmd = 'Export-HkzReport'; calc = '接合部' }
        @{ cmd = 'Export-HkzReport'; calc = '耐震等級' }
        @{ cmd = 'Invoke-HkzCalc'; calc = '性能表示壁量計算' }
        @{ cmd = 'Invoke-HkzCalc'; calc = '床倍率' }
        @{ cmd = 'Export-HkzReport'; calc = '性能表示偏心率・四分割法' }
        @{ cmd = 'Export-HkzReport'; calc = '性能表示接合部' }
    ) {
        $params = @{ Calculation = $calc; ProcessId = 1 }
        if ($cmd -eq 'Export-HkzReport') { $params.Path = Join-Path $TestDrive "$calc.pdf" }
        { & $cmd @params } | Should -Throw '*HomesKZ2 が起動していません*'
    }

    It 'tells the screens of the calculations apart' {
        $calcs = & $script:Module { $script:Calculations }
        # The screen of 接合部 has ［判定］ too: it must not be taken for 壁量計算.
        $calcs['壁量計算'].HasNot | Should -Contain $calcs['接合部'].Has[1]
        # 接合部 has no image button: it is reached from 壁量計算, whose tab has ［柱頭柱脚］.
        $calcs['接合部'].Image | Should -BeNullOrEmpty
        $calcs['接合部'].Via | Should -Be '壁量計算'
        $calcs['耐震等級'].Judge | Should -Be '耐震等級チェック'
        $calcs['耐震等級'].Print | Should -Not -BeNullOrEmpty
    }

    It 'tells the screens of the two tabs apart by the tab (#7)' {
        $calcs = & $script:Module { $script:Calculations }
        foreach ($k in $calcs.Keys) { $calcs[$k].Tab | Should -BeIn @('建築基準法', '住宅性能表示') }
        # The same buttons on both tabs: only the tab tells them.
        $calcs['性能表示偏心率'].Button | Should -Be $calcs['偏心率'].Button
        $calcs['性能表示偏心率'].Tab | Should -Not -Be $calcs['偏心率'].Tab
        $calcs['性能表示接合部'].Tab | Should -Be '住宅性能表示'
        $calcs['床倍率'].Table | Should -Be '床倍率判定表'
    }

    It 'rejects an unknown calculation' {
        { Invoke-HkzCalc -Calculation '許容応力度計算' -ProcessId 1 } | Should -Throw -ExceptionType ([System.Management.Automation.ParameterBindingException])
    }

    It '<_> knows the screen of every calculation it accepts' -ForEach @('Invoke-HkzCalc', 'Export-HkzReport') {
        $set = (Get-Command $_).Parameters['Calculation'].Attributes | Where-Object { $_ -is [System.Management.Automation.ValidateSetAttribute] }
        $known = & $script:Module { @($script:Calculations.Keys) }
        @($set.ValidValues | Sort-Object) | Should -Be @($known | Sort-Object)
    }

    It 'chooses the 判定方法 <radio> for <calc>' -ForEach @(
        @{ calc = '偏心率'; radio = '偏心率' }
        @{ calc = '四分割法'; radio = '四分割法' }
        @{ calc = '偏心率・四分割法'; radio = '両方' }
    ) {
        $c = & $script:Module { param($k) $script:Calculations[$k] } $calc
        $c.Radio | Should -Be $radio
        $c.Table | Should -Be '壁の配置判定表'
    }
}

Describe 'Save-HkzProject' {
    It 'rejects the path <path>' -ForEach @(
        @{ path = 'no-such-folder\a.HK5' }
        @{ path = 'C:\a\b.txt' }
        @{ path = 'C:\no\such\folder\a.HK5' }
    ) {
        { Save-HkzProject -Path $path -ProcessId 1 } | Should -Throw -ExceptionType ([System.ArgumentException])
    }

    It 'fails without a HomesKZ2 main window' {
        { Save-HkzProject -Path (Join-Path $TestDrive 'a.HK5') -ProcessId 1 } | Should -Throw '*HomesKZ2 が起動していません*'
    }
}

Describe 'input check of 許容応力度計算 (#21)' {
    It 'reads the cell text <text>' -ForEach @(
        @{ text = "68`r`n"; want = '68' }
        @{ text = "耐力壁・準耐力壁等が入力されていません。`r`n"; want = '耐力壁・準耐力壁等が入力されていません。' }
        @{ text = "`"火打構面の範囲が入力されていません。`r`n【柱・水平面】モードの「火打構面」ボタンから`"`r`n"; want = "火打構面の範囲が入力されていません。`r`n【柱・水平面】モードの「火打構面」ボタンから" }
        @{ text = "`"a `"`"b`"`"`r`nc`"`r`n"; want = "a `"b`"`r`nc" }
        @{ text = "`"A`" と `"B`" が一致しません`r`n"; want = '"A" と "B" が一致しません' }
    ) {
        & $script:Module { param($t) ConvertFrom-HkzCellText $t } $text | Should -BeExactly $want
    }

    It 'writes one line for each item' {
        $items = @(
            [pscustomobject]@{ Number = 1; Text = '耐力壁・準耐力壁等が入力されていません。'; Place = '1階X方向／1階Y方向' }
            [pscustomobject]@{ Number = 5; Text = "火打構面の範囲が入力されていません。`r`n【柱・水平面】モード"; Place = '1階' }
            [pscustomobject]@{ Number = 10; Text = '屋根勾配が一致しません。'; Place = '' }
            [pscustomobject]@{ Number = 12; Text = '梁が不足しています。'; Place = "2階床/1階`n小屋梁伏図" }
        )
        & $script:Module { param($i) Format-HkzCheckItem $i } $items | Should -Be @(
            '1 耐力壁・準耐力壁等が入力されていません。（1階X方向／1階Y方向）'
            '5 火打構面の範囲が入力されていません。 【柱・水平面】モード（1階）'
            '10 屋根勾配が一致しません。'
            '12 梁が不足しています。（2階床/1階 小屋梁伏図）'
        )
    }

    It 'takes the two tables, not the frame around one' {
        $kids = @(
            [pscustomobject]@{ Hwnd = [IntPtr]10; Parent = [IntPtr]1; Visible = $true; Rect = @(10, 40, 712, 160) }
            [pscustomobject]@{ Hwnd = [IntPtr]11; Parent = [IntPtr]1; Visible = $true; Rect = @(0, 230, 734, 170) }
            [pscustomobject]@{ Hwnd = [IntPtr]12; Parent = [IntPtr]11; Visible = $true; Rect = @(10, 250, 712, 100) }
            [pscustomobject]@{ Hwnd = [IntPtr]13; Parent = [IntPtr]1; Visible = $true; Rect = @(10, 420, 80, 24) }
        )
        $g = @(& $script:Module { param($k) Select-HkzCheckGrid $k } $kids)
        @($g | ForEach-Object { [int64]$_.Hwnd }) | Should -Be @(10, 12)
    }

    It 'takes the table of 【不備】 also when it shows only that there is none' {
        $kids = @(
            [pscustomobject]@{ Hwnd = [IntPtr]20; Parent = [IntPtr]1; Visible = $true; Rect = @(10, 40, 712, 52) }
            [pscustomobject]@{ Hwnd = [IntPtr]21; Parent = [IntPtr]1; Visible = $true; Rect = @(0, 120, 734, 197) }
            [pscustomobject]@{ Hwnd = [IntPtr]22; Parent = [IntPtr]21; Visible = $true; Rect = @(10, 140, 712, 127) }
            [pscustomobject]@{ Hwnd = [IntPtr]23; Parent = [IntPtr]1; Visible = $true; Rect = @(10, 330, 476, 70) }
        )
        $g = @(& $script:Module { param($k) Select-HkzCheckGrid $k } $kids)
        @($g | ForEach-Object { [int64]$_.Hwnd }) | Should -Be @(20, 22)
    }

    It 'reads no table when there is no item' {
        $r = & $script:Module { Read-HkzCheckItemList ([pscustomobject]@{ Hwnd = [IntPtr]::Zero; Title = 'x' }) 0 0 }
        @($r.Errors).Count | Should -Be 0
        @($r.Cautions).Count | Should -Be 0
    }

    It 'puts text on the clipboard and reads it back' {
        $saved = [HomesKZ.Native]::ClipboardText()
        if ($null -eq $saved) { Set-ItResult -Inconclusive -Because 'the clipboard cannot be opened here'; return }
        try {
            [HomesKZ.Native]::SetClipboardText('柱頭柱脚 "x"') | Should -BeTrue
            [HomesKZ.Native]::ClipboardText() | Should -BeExactly '柱頭柱脚 "x"'
            [HomesKZ.Native]::SetClipboardText('') | Should -BeTrue
            [HomesKZ.Native]::ClipboardText() | Should -BeExactly ''
        } finally { $null = [HomesKZ.Native]::SetClipboardText($saved) }
    }
}

Describe 'folder tree of Save-HkzProject' {
    BeforeAll {
        $script:Tree = @(
            @{ Name = 'デスクトップ'; Depth = 0 }
            @{ Name = 'PC'; Depth = 1 }
            @{ Name = 'ローカル ディスク (C:)'; Depth = 2 }
            @{ Name = 'HomesKZ'; Depth = 3 }
            @{ Name = 'sub'; Depth = 4 }
            @{ Name = 'hkz-work'; Depth = 3 }
            @{ Name = 'sub'; Depth = 4 }
            @{ Name = 'DVD (D:)'; Depth = 2 }
            @{ Name = 'sub'; Depth = 3 }
        ) | ForEach-Object { [pscustomobject]$_ }
    }

    It 'finds <names> at <index>' -ForEach @(
        @{ names = @('ローカル ディスク (C:)'); index = 2 }
        @{ names = @('ローカル ディスク (C:)', 'hkz-work', 'SUB'); index = 6 }
        @{ names = @('ローカル ディスク (C:)', 'HomesKZ', 'sub'); index = 4 }
        @{ names = @('ローカル ディスク (C:)', 'sub'); index = -1 }
        @{ names = @('ローカル ディスク (C:)', 'hkz-work', 'none'); index = -1 }
        @{ names = @('DVD (D:)', 'sub'); index = 8 }
    ) {
        & $script:Module { param($t, $n) Find-HkzFolderItem $t $n } $script:Tree $names | Should -Be $index
    }

    It 'is not found while the depth of an item is unknown, and takes a drive only at depth 2' {
        $t = @(
            @{ Name = 'x (C:)'; Depth = 1 }
            @{ Name = 'PC'; Depth = 1 }
            @{ Name = 'x (C:)'; Depth = 2 }
            @{ Name = ''; Depth = -1 }
            @{ Name = 'work'; Depth = 3 }
        ) | ForEach-Object { [pscustomobject]$_ }
        & $script:Module { param($t, $n) Find-HkzFolderItem $t $n } $t @('x (C:)', 'work') | Should -Be -1
        $t[3].Depth = 3
        & $script:Module { param($t, $n) Find-HkzFolderItem $t $n } $t @('x (C:)', 'work') | Should -Be 4
    }
}

Describe 'Export-HkzPermitReport' {
    It 'rejects the path <path>' -ForEach @(
        @{ path = 'no-such-folder\permit.pdf' }
        @{ path = 'C:\a\b.ifc' }
        @{ path = 'C:\no\such\folder\permit.pdf' }
    ) {
        { Export-HkzPermitReport -Path $path -ProcessId 1 } | Should -Throw -ExceptionType ([System.ArgumentException])
    }

    It 'fails without a HomesKZ2 main window' {
        { Export-HkzPermitReport -Path (Join-Path $TestDrive 'permit.pdf') -Include '柱の小径' -ProcessId 1 } | Should -Throw '*HomesKZ2 が起動していません*'
    }

    It 'takes -AllowUnset (#27)' {
        { Export-HkzPermitReport -Path (Join-Path $TestDrive 'permit.pdf') -AllowUnset -ProcessId 1 } | Should -Throw '*HomesKZ2 が起動していません*'
    }
}

Describe 'input of 許容応力度計算' {
    It '<name> fails without a HomesKZ2 main window' -ForEach @(
        @{ name = 'Set-HkzLoadSetting'; params = @{ DeadLoadPattern = @{ '屋根' = '屋根（瓦）' } } }
        @{ name = 'Set-HkzExternalForce'; params = @{ AverageHeight = 3.5 } }
        @{ name = 'Set-HkzRoofSetting'; params = @{ RoofingSpec = 'test'; UpliftCapacity = 2000 } }
        @{ name = 'Set-HkzFoundationSpec'; params = @{ ShearRebarTie = 'フックあり' } }
        @{ name = 'Set-HkzFoundationSpec'; params = @{ BearingCapacity = 50; SlabRebarShort = 'D16'; SlabRebarShortPitch = 200 } }
        @{ name = 'Set-HkzFoundationSpec'; params = @{ ShearRebarTie = 'フックあり'; AboveGroundHeight = 400; SlabThickness = 250; SlabAboveGround = 50; CoverAboveGround = 50; CoverInGround = 70; BeamWidth = 150; EmbedmentDepth = 300 } }
        @{ name = 'Set-HkzExternalForce'; params = @{ TerrainCategory = 2 } }
        @{ name = 'Set-HkzRoofSetting'; params = @{ Pitch = 4 } }
        @{ name = 'Set-HkzRoofSetting'; params = @{ VergeEnd = '存在しない'; VergeTop = '存在する' } }
        @{ name = 'Set-HkzSiteCondition'; params = @{ SeismicZone = 1.0; WindSpeed = 34; SnowDepth = 30 } }
        @{ name = 'Set-HkzSiteCondition'; params = @{ SeismicZone = 1.2 } }
        @{ name = 'Invoke-HkzAutoInput'; params = @{ Target = '屋根' } }
        @{ name = 'Add-HkzHorizontalBrace'; params = @{ Storey = 1; Point = @(10, 10, 12, 10, 12, 12, 10, 12) } }
        @{ name = 'Add-HkzAdditionalLoad'; params = @{ Storey = 1; Kind = 'Line'; Load = 5000; Member = 3; SeismicLayer = 'A'; Point = @(10, 10, 12, 10) } }
        @{ name = 'Add-HkzAdditionalLoad'; params = @{ Storey = 1; Kind = 'Point'; Load = 3000; Member = 2; SeismicLayer = 'C'; Point = @(10, 10) } }
        @{ name = 'Set-HkzDesignerInfo'; params = @{ Line1 = '（仮称）設計事務所'; PostalCode = '000-0000' } }
        @{ name = 'Set-HkzClearHeight'; params = @{ Storey1 = 2800 } }
        @{ name = 'Set-HkzClearHeight'; params = @{ Storey3 = 2700 } }
        @{ name = 'Add-HkzAdditionalLoad'; params = @{ Storey = 3; Kind = 'Point'; Load = 3000; Member = 1; SeismicLayer = 'A'; Point = @(10, 10) } }
        @{ name = 'Invoke-HkzAutoInput'; params = @{ Target = '構造区画' } }
        @{ name = 'Invoke-HkzAutoInput'; params = @{ Target = '基礎伏図'; Replace = $true } }
        @{ name = 'Invoke-HkzAutoInput'; params = @{ Target = '梁伏図' } }
        @{ name = 'Invoke-HkzAutoInput'; params = @{ Target = '梁伏図'; Plan = '3階床' } }
        @{ name = 'Invoke-HkzAutoInput'; params = @{ Target = '梁伏図'; Plan = '3階小屋' } }
    ) {
        { & $name @params -ProcessId 1 } | Should -Throw '*HomesKZ2 が起動していません*'
    }

    It 'rejects <name> with <why>' -ForEach @(
        @{ name = 'Set-HkzLoadSetting'; why = 'no part'; params = @{ DeadLoadPattern = @{} } }
        @{ name = 'Set-HkzExternalForce'; why = 'a height of 0'; params = @{ AverageHeight = 0 } }
        @{ name = 'Set-HkzFoundationSpec'; why = 'an unknown tie'; params = @{ ShearRebarTie = 'なし' } }
        @{ name = 'Set-HkzFoundationSpec'; why = 'no setting'; params = @{} }
        @{ name = 'Set-HkzFoundationSpec'; why = 'a bar that is not D..'; params = @{ SlabRebarLong = '13' } }
        @{ name = 'Set-HkzFoundationSpec'; why = 'a size of 0'; params = @{ SlabThickness = 0 } }
        @{ name = 'Set-HkzExternalForce'; why = 'no setting'; params = @{} }
        @{ name = 'Set-HkzExternalForce'; why = 'a terrain category of 5'; params = @{ TerrainCategory = 5 } }
        @{ name = 'Set-HkzRoofSetting'; why = 'no setting'; params = @{} }
        @{ name = 'Set-HkzSiteCondition'; why = 'no setting'; params = @{} }
        @{ name = 'Set-HkzSiteCondition'; why = 'a zone factor of 3'; params = @{ SeismicZone = 3 } }
        @{ name = 'Set-HkzSiteCondition'; why = 'a zone factor with 3 decimals'; params = @{ SeismicZone = 0.125 } }
        @{ name = 'Add-HkzAdditionalLoad'; why = 'storey 4'; params = @{ Storey = 4; Kind = 'Point'; Load = 1; Member = 1; SeismicLayer = 'A'; Point = @(10, 10) } }
        @{ name = 'Add-HkzHorizontalBrace'; why = 'two corners'; params = @{ Storey = 1; Point = @(10, 10, 12, 10) } }
        @{ name = 'Add-HkzHorizontalBrace'; why = 'an odd count'; params = @{ Storey = 1; Point = @(10, 10, 12, 10, 12) } }
        @{ name = 'Add-HkzAdditionalLoad'; why = 'one point for a line'; params = @{ Storey = 1; Kind = 'Line'; Load = 5000; Member = 1; SeismicLayer = 'A'; Point = @(10, 10) } }
        @{ name = 'Add-HkzAdditionalLoad'; why = 'two points for a point load'; params = @{ Storey = 1; Kind = 'Point'; Load = 5000; Member = 1; SeismicLayer = 'A'; Point = @(10, 10, 12, 10) } }
        @{ name = 'Add-HkzAdditionalLoad'; why = 'a load of 0'; params = @{ Storey = 1; Kind = 'Point'; Load = 0; Member = 1; SeismicLayer = 'A'; Point = @(10, 10) } }
        @{ name = 'Add-HkzAdditionalLoad'; why = 'a member 4'; params = @{ Storey = 1; Kind = 'Point'; Load = 1; Member = 4; SeismicLayer = 'A'; Point = @(10, 10) } }
        @{ name = 'Set-HkzDesignerInfo'; why = 'a line feed'; params = @{ Line1 = "a`nb" } }
        @{ name = 'Set-HkzClearHeight'; why = 'no storey'; params = @{} }
        @{ name = 'Set-HkzDesignerInfo'; why = 'both -ShowInFooter and -HideInFooter'; params = @{ ShowInFooter = $true; HideInFooter = $true } }
        @{ name = 'Invoke-HkzAutoInput'; why = 'an unknown target'; params = @{ Target = '伏図' } }
        @{ name = 'Invoke-HkzAutoInput'; why = '-Plan without 梁伏図'; params = @{ Target = '構造区画'; Plan = '3階床' } }
    ) {
        $err = $null
        try { & $name @params -ProcessId 1 } catch { $err = $_ }
        $err | Should -Not -BeNullOrEmpty
        "$err" | Should -Not -BeLike '*HomesKZ2 が起動していません*'
    }

    It 'tells the framing plans, which have the same buttons, by the status bar (#65)' {
        $screens = & $script:Module { $script:InputScreens }
        foreach ($plan in '2階床', '3階床', '3階小屋') { $screens["${plan}伏図"].Status | Should -Be "【${plan}伏図】" }
    }

    It 'never shows the input screens with a text button' {
        & $script:Module { @($script:InputScreens.Values | Where-Object { $_.Button }).Count } | Should -Be 0
    }
}

Describe '梁せい計算 and 許容応力度計算' {
    It '<name> fails without a HomesKZ2 main window' -ForEach @(
        @{ name = 'Invoke-HkzBeamCalc'; file = $null; params = @{} }
        @{ name = 'Invoke-HkzAllowableStressCalc'; file = $null; params = @{ CautionsChecked = $true } }
        @{ name = 'Export-HkzBeamReport'; file = 'beam.pdf'; params = @{} }
        @{ name = 'Export-HkzBeamReport'; file = 'list.pdf'; params = @{ Report = '計算結果一覧表' } }
        @{ name = 'Export-HkzAllowableStressReport'; file = 'stress.pdf'; params = @{} }
    ) {
        if ($file) { $params['Path'] = Join-Path $TestDrive $file }
        { & $name @params -ProcessId 1 } | Should -Throw '*HomesKZ2 が起動していません*'
    }

    It '<name> rejects the path <path>' -ForEach @(
        @{ name = 'Export-HkzBeamReport'; path = 'no-such-folder\beam.pdf' }
        @{ name = 'Export-HkzBeamReport'; path = 'C:\no\such\folder\beam.pdf' }
        @{ name = 'Export-HkzAllowableStressReport'; path = 'C:\a\b.ifc' }
    ) {
        { & $name -Path $path -ProcessId 1 } | Should -Throw -ExceptionType ([System.ArgumentException])
    }

    It 'rejects -All with 計算結果一覧表' {
        { Export-HkzBeamReport -Path (Join-Path $TestDrive 'beam.pdf') -Report 計算結果一覧表 -All -ProcessId 1 } | Should -Throw -ExceptionType ([System.ArgumentException])
    }

    It 'does not choose the 検討方法 of 柱の小径 for the columns' {
        & $script:Module { (Get-HkzColumnScreen).Radio } | Should -BeNullOrEmpty
        & $script:Module { $script:Calculations['柱小径'].Radio } | Should -Not -BeNullOrEmpty
    }

    It 'does not replace a part of an earlier split 計算書 without -Force' {
        $dir = Join-Path $TestDrive 'split1'
        $null = New-Item -ItemType Directory -Path $dir
        Set-Content -LiteralPath (Join-Path $dir 'beam_2.pdf') -Value 'x'
        { Export-HkzBeamReport -Path (Join-Path $dir 'beam.pdf') -ProcessId 1 } | Should -Throw '*beam_2.pdf*-Force*'
    }

    It 'keeps the parts with -Force when HomesKZ2 cannot write a new one' {
        $dir = Join-Path $TestDrive 'split2'
        $null = New-Item -ItemType Directory -Path $dir
        Set-Content -LiteralPath (Join-Path $dir 'beam_2.pdf') -Value 'x'
        { Export-HkzBeamReport -Path (Join-Path $dir 'beam.pdf') -Force -ProcessId 1 } | Should -Throw '*HomesKZ2 が起動していません*'
        Get-Content -LiteralPath (Join-Path $dir 'beam_2.pdf') | Should -Be 'x'
    }

    It 'ignores the parts for 計算結果一覧表' {
        $dir = Join-Path $TestDrive 'split3'
        $null = New-Item -ItemType Directory -Path $dir
        Set-Content -LiteralPath (Join-Path $dir 'list_2.pdf') -Value 'x'
        { Export-HkzBeamReport -Path (Join-Path $dir 'list.pdf') -Report 計算結果一覧表 -ProcessId 1 } | Should -Throw '*HomesKZ2 が起動していません*'
    }

    It 'finds the parts of a split PDF in order' {
        $dir = Join-Path $TestDrive 'split4'
        $null = New-Item -ItemType Directory -Path $dir
        foreach ($n in @('beam.pdf', 'beam_1.pdf', 'beam_2.pdf', 'beam_10.pdf', 'beam_3.PDF', 'beam_x.pdf', 'beam_2.txt', 'other_2.pdf', 'beam_2_2.pdf', 'beam_02.pdf')) { Set-Content -LiteralPath (Join-Path $dir $n) -Value 'x' }
        $found = @(& $script:Module { param($p) Get-HkzSplitPdf $p } (Join-Path $dir 'beam.pdf'))
        @($found | ForEach-Object { Split-Path $_ -Leaf }) | Should -Be @('beam_2.pdf', 'beam_3.PDF', 'beam_10.pdf')
    }

    It 'finds no parts of a single PDF' {
        @(& $script:Module { param($p) Get-HkzSplitPdf $p } (Join-Path $TestDrive 'none.pdf')).Count | Should -Be 0
    }

    It 'does not show the beam screen with a text button' {
        & $script:Module { $script:BeamScreen.Button } | Should -BeNullOrEmpty
    }
}

Describe 'Export-HkzIfc' {
    It 'rejects the path <path>' -ForEach @(
        @{ path = 'no-such-folder\out.ifc' }
        @{ path = 'C:\a\b.pdf' }
        @{ path = 'C:\no\such\folder\out.ifc' }
    ) {
        { Export-HkzIfc -Path $path -ProcessId 1 } | Should -Throw -ExceptionType ([System.ArgumentException])
    }

    It 'does not replace a file without -Force' {
        $ifc = Join-Path $TestDrive 'exists.ifc'
        Set-Content -LiteralPath $ifc -Value 'x'
        { Export-HkzIfc -Path $ifc -ProcessId 1 } | Should -Throw '*-Force*'
        Get-Content -LiteralPath $ifc | Should -Be 'x'
    }

    It 'takes -AllowUncalculated and fails without a HomesKZ2 main window' {
        { Export-HkzIfc -Path (Join-Path $TestDrive 'u.ifc') -AllowUncalculated -ProcessId 1 } | Should -Throw '*HomesKZ2 が起動していません*'
    }

    It 'keeps the file with -Force when HomesKZ2 cannot write a new one' {
        $ifc = Join-Path $TestDrive 'keep.ifc'
        Set-Content -LiteralPath $ifc -Value 'x'
        { Export-HkzIfc -Path $ifc -Force -ProcessId 1 } | Should -Throw '*HomesKZ2 が起動していません*'
        Get-Content -LiteralPath $ifc | Should -Be 'x'
    }
}

Describe 'messages that name a file' {
    It 'finds the path on a line of its own' {
        & $script:Module { Test-HkzMessagePath "PDFファイルを出力しました。`r`n`r`n■出力先ファイル`r`nC:\work\out\..\out\a.pdf" 'C:\work\out\a.pdf' } | Should -BeTrue
    }

    It 'finds a path wrapped every 25 characters' {
        & $script:Module { Test-HkzMessagePath "IFCファイルの出力が完了しました。`r`n`r`nC:\hkz-work\long-folder-n`r`name-for-wrap-test\abcdefg`r`nhijklmnopqrstuvwxyz012345`r`n6789.ifc`r`n" 'C:\hkz-work\long-folder-name-for-wrap-test\abcdefghijklmnopqrstuvwxyz0123456789.ifc' } | Should -BeTrue
    }

    It 'does not take another file' {
        & $script:Module { Test-HkzMessagePath "IFCファイルの出力が完了しました。`n`nC:\work\b.ifc`n" 'C:\work\a.ifc' } | Should -BeFalse
    }
}

# Only one command operates HomesKZ2 at a time (#11). Another process holds the lock here.
Describe 'lock' {
    BeforeAll {
        $script:Ready = Join-Path $TestDrive 'held'
        $script:Holder = Start-Job -ArgumentList (& $script:Module { $script:LockName }), $script:Ready -ScriptBlock {
            param($name, $ready)
            $m = New-Object System.Threading.Mutex($true, $name)
            Set-Content -LiteralPath $ready -Value 'x'
            Start-Sleep -Seconds 30
            $m.ReleaseMutex()
        }
        for ($i = 0; $i -lt 100 -and -not (Test-Path -LiteralPath $script:Ready); $i++) { Start-Sleep -Milliseconds 200 }
    }
    AfterAll { $script:Holder | Stop-Job -PassThru | Remove-Job -Force }

    It 'is held by the other process' {
        Test-Path -LiteralPath $script:Ready | Should -BeTrue
    }

    It '<_> fails at once while another command holds it' -ForEach @('Invoke-HkzCalc', 'Close-HkzProject') {
        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        { & $_ -ProcessId 1 } | Should -Throw '*別の HomesKZ のコマンドが操作中*'
        $sw.Elapsed.TotalSeconds | Should -BeLessThan 5
    }

    It 'checks the arguments before the lock' {
        { Export-HkzReport -Path 'report.txt' } | Should -Throw -ExceptionType ([System.ArgumentException])
    }
}

Describe 'lock when free' {
    It 'is taken and released by a command' {
        { Invoke-HkzCalc -ProcessId 1 } | Should -Throw '*HomesKZ2 が起動していません*'
        $m = & $script:Module { Enter-HkzLock }
        & $script:Module { param($x) Exit-HkzLock $x } $m
    }
}

Describe 'Open-HkzProject' {
    BeforeAll {
        # Only its name matters: the argument checks never open it.
        $script:Existing = Join-Path $TestDrive 'exists.hk5'
        Set-Content -LiteralPath $script:Existing -Value 'not a project'
    }

    It 'rejects the path <path>' -ForEach @(
        @{ path = 'C:\a\b.HK5 ' }
        @{ path = ' C:\a\b.HK5' }
        @{ path = 'b.HK5' }
        @{ path = 'C:\a\b.txt' }
        @{ path = 'C:\no\such\file.HK5' }
    ) {
        { Open-HkzProject -Path $path -Exe 'C:\Windows\notepad.exe' } | Should -Throw -ExceptionType ([System.ArgumentException])
    }

    It 'fails when HomesKZ2.exe is not found' {
        { Open-HkzProject -Path $script:Existing -Exe 'C:\no\such\HomesKZ2.exe' } | Should -Throw '*HomesKZ2.exe が見つかりません*'
    }

    It 'tells why it cannot run outside a desktop: <why>' -ForEach @(
        @{ why = 'not interactive'; interactive = $false; session = 1; like = '*画面の無い状態*' }
        @{ why = 'session 0'; interactive = $true; session = 0; like = '*セッション 0*' }
    ) {
        & $script:Module { param($i, $s) Test-HkzDesktop $i $s } $interactive $session | Should -BeLike $like
    }

    It 'runs on the desktop of a signed-in user' {
        & $script:Module { Test-HkzDesktop $true 1 } | Should -BeNullOrEmpty
    }

    It 'starts HomesKZ2 with exactly "<exe>" "<path>" and no trailing space' {
        $si = & $script:Module { New-HkzStartInfo 'C:\HomesKZ\HomesKZ2.exe' 'C:\work\a b.HK5' }
        $si.FileName | Should -Be 'C:\HomesKZ\HomesKZ2.exe'
        $si.Arguments | Should -BeExactly '"C:\work\a b.HK5"'
        $si.UseShellExecute | Should -BeFalse
        $si.WorkingDirectory | Should -Be 'C:\HomesKZ'
    }
}

Describe 'Import-HkzIfc' {
    It 'rejects the path <path>' -ForEach @(
        @{ path = 'box.ifc' }
        @{ path = 'C:\a\b.HK5' }
        @{ path = 'C:\no\such\file.ifc' }
    ) {
        { Import-HkzIfc -Path $path } | Should -Throw -ExceptionType ([System.ArgumentException])
    }

    It 'needs every height' {
        $ifc = Join-Path $TestDrive 'a.ifc'
        Set-Content -LiteralPath $ifc -Value 'ISO-10303-21;'
        { Import-HkzIfc -Path $ifc -Levels @{ '土台天端' = 'FD' } } | Should -Throw -ExceptionType ([System.ArgumentException])
    }

    It 'needs every height of <storeys> storeys' -ForEach @(
        @{ storeys = 2; levels = @{ '土台天端' = 'FD'; '1階床' = '1F'; '1階小屋梁天端' = 'RF' } }
        @{ storeys = 3; levels = @{ '土台天端' = 'FD'; '1階床' = '1F'; '2階床梁天端' = '2B'; '2階床' = '2F'; '2階小屋梁天端' = 'RF' } }
    ) {
        $ifc = Join-Path $TestDrive 'a.ifc'
        Set-Content -LiteralPath $ifc -Value 'ISO-10303-21;'
        { Import-HkzIfc -Path $ifc -Storeys $storeys -Levels $levels } | Should -Throw -ExceptionType ([System.ArgumentException])
    }

    It 'has default heights for <_> storeys' -ForEach @(1, 2, 3) {
        $ifc = Join-Path $TestDrive 'a.ifc'
        Set-Content -LiteralPath $ifc -Value 'ISO-10303-21;'
        { Import-HkzIfc -Path $ifc -Storeys $_ -ProcessId 1 } | Should -Throw '*HomesKZ2 が起動していません*'
    }

    It 'reads <storeys> storeys from <file> without -Storeys' -ForEach @(
        @{ file = 'box.ifc'; storeys = 1 }
        @{ file = 'box2.ifc'; storeys = 2 }
        @{ file = 'box3.ifc'; storeys = 3 }
    ) {
        $path = Join-Path $PSScriptRoot "fixtures\$file"
        & $script:Module { param($p) Resolve-HkzIfcStorey @(Get-HkzIfcStoreyName $p) $null } $path | Should -Be $storeys
    }

    It 'decodes the storey names of the IFC' {
        $ifc = Join-Path $TestDrive 'names.ifc'
        Set-Content -LiteralPath $ifc -Value "#1=IFCBUILDINGSTOREY('a',#2,'\X2\00310046\X0\','d,e',$,#3,$,$,.ELEMENT.,450.);"
        & $script:Module { param($p) @(Get-HkzIfcStoreyName $p) } $ifc | Should -Be '1F'
    }

    It 'takes the number of storeys from -Levels' {
        & $script:Module { Resolve-HkzIfcStorey @() @{ '3階小屋梁天端' = 'R' } } | Should -Be 3
        & $script:Module { Resolve-HkzIfcStorey @('FD', '1F', 'RF') @{ '2階小屋梁天端' = 'R' } } | Should -Be 2
    }

    It 'does not guess when only some storeys are there: <names>' -ForEach @(
        @{ names = @('FD', '1F', '2F', 'RF') }
        @{ names = @('FD', '1F', '2B', '2F', '3F', 'RF') }
    ) {
        { & $script:Module { param($n) Resolve-HkzIfcStorey $n $null } $names } | Should -Throw '*-Storeys*'
    }

    It 'warns of the storeys that are left out' {
        $path = Join-Path $PSScriptRoot 'fixtures\box3.ifc'
        $w = $null
        try { Import-HkzIfc -Path $path -Storeys 1 -ProcessId 1 -WarningVariable w -WarningAction SilentlyContinue } catch { "$_" | Should -BeLike '*HomesKZ2 が起動していません*' }
        "$w" | Should -BeLike '*2B, 2F, 3B, 3F*'
    }

    It 'names the storeys of the IFC when the default names are not there (#97)' {
        $f = Join-Path $TestDrive 'names.ifc'
        Set-Content -LiteralPath $f -Value @("#1=IFCBUILDINGSTOREY('a',$,'\X2\571F53F0\X0\',$,$,$,$,$,$,400.);", "#2=IFCBUILDINGSTOREY('b',$,'1FL',$,$,$,$,$,$,450.);")
        { Import-HkzIfc -Path $f -WhatIf } | Should -Throw '*土台, 1FL*-Levels*' -ExceptionType ([System.ArgumentException])
        # Given, they are not looked for: HomesKZ2 tells.
        { Import-HkzIfc -Path $f -Levels @{ '土台天端' = '土台'; '1階床' = '1FL'; '1階小屋梁天端' = 'x' } -ProcessId 1 } | Should -Throw '*HomesKZ2 が起動していません*'
    }

    It 'takes -IntoCurrentPlan (#3)' {
        $ifc = Join-Path $TestDrive 'a.ifc'
        Set-Content -LiteralPath $ifc -Value 'ISO-10303-21;'
        { Import-HkzIfc -Path $ifc -IntoCurrentPlan -ProcessId 1 } | Should -Throw '*HomesKZ2 が起動していません*'
        & $script:Module { $script:IfcIntoCurrent } | Should -Be '現在のデータの選択中のプランに読み込む'
    }
}

Describe 'the spacing of the grid lines of an IFC (#86)' {
    It 'reads the spacings of <file>' -ForEach @(
        @{ file = 'box.ifc'; u = @(9100); v = @(7280) }
        @{ file = 'many3.ifc'; u = @(3640, 3640, 3640, 3640); v = @(3640, 3640, 3640) }
    ) {
        $r = & $script:Module { param($p) Get-HkzIfcGridSpacing $p } (Join-Path $PSScriptRoot "fixtures\$file")
        $r.U | Should -Be $u
        $r.V | Should -Be $v
    }

    It 'reads a file in metres as mm' {
        $f = Join-Path $TestDrive 'metre.ifc'
        $n = 10
        $refs = @{ U = @(); V = @() }
        $lines = foreach ($k in 'U', 'V') {
            foreach ($d in '0.', '0.91', '1.82', '2.275') {
                $a, $b = if ($k -eq 'U') { "($d,-1.)", "($d,5.)" } else { "(-1.,$d)", "(5.,$d)" }
                "#$n=IFCCARTESIANPOINT($a);"; "#$($n + 1)=IFCCARTESIANPOINT($b);"
                "#$($n + 2)=IFCPOLYLINE((#$n,#$($n + 1)));"; "#$($n + 3)=IFCGRIDAXIS('a',#$($n + 2),.T.);"
                $refs[$k] += "#$($n + 3)"; $n += 4
            }
        }
        Set-Content -LiteralPath $f -Value ($lines + "#5=IFCGRID('g',`$,`$,`$,`$,`$,`$,($($refs.U -join ',')),($($refs.V -join ',')),`$);")
        $r = & $script:Module { param($p) Get-HkzIfcGridSpacing $p } $f
        $r.U | Sort-Object | Should -Be @(455, 910, 910)
        $r.V | Sort-Object | Should -Be @(455, 910, 910)
    }

    It 'reads none from a file without a grid' {
        $f = Join-Path $TestDrive 'nogrid.ifc'
        Set-Content -LiteralPath $f -Value 'ISO-10303-21;'
        $r = & $script:Module { param($p) Get-HkzIfcGridSpacing $p } $f
        $r.U.Count | Should -Be 0
        $r.V.Count | Should -Be 0
    }

    It 'warns when a spacing is not 910 mm, before it looks for HomesKZ2' {
        $w = $null
        try { Import-HkzIfc -Path (Join-Path $PSScriptRoot 'fixtures\box.ifc') -ProcessId 1 -WarningVariable w -WarningAction SilentlyContinue } catch { $null = $_ }
        @($w | Where-Object { "$_" -like '*910 mm でない所があります（7280, 9100 mm）*' }).Count | Should -Be 1
    }
}

Describe 'the scaling of the display (#6)' {
    It 'keeps a new PowerShell not DPI-aware, also after UI Automation is used' {
        $psd1 = Join-Path (Split-Path -Parent $PSScriptRoot) 'HomesKZ.psd1'
        $out = powershell -NoProfile -ExecutionPolicy Bypass -Command "Import-Module '$psd1'; `$null = [System.Windows.Automation.AutomationElement]::RootElement.Current.Name; [HomesKZ.Native]::DpiUnaware; [HomesKZ.Native]::KeepDpiUnaware()"
        @($out) | Should -Be @('True', 'True')
    }
}

Describe 'Set-HkzBeamMinDepth (#69)' {
    It 'looks for HomesKZ2 with <value>' -ForEach @(@{ value = 120 }, @{ value = '120mm' }, @{ value = '無し' }) {
        { Set-HkzBeamMinDepth -MinDepth @{ '軒桁' = $value; '胴差' = 120 } -ProcessId 1 } | Should -Throw '*HomesKZ2 が起動していません*'
    }

    It 'refuses <why>' -ForEach @(
        @{ why = 'no part'; depth = @{} }
        @{ why = 'a part without a depth'; depth = @{ '垂木' = 120 } }
        @{ why = 'an unknown part'; depth = @{ '梁' = 120 } }
        @{ why = 'another value'; depth = @{ '軒桁' = '未設定' } }
    ) {
        { Set-HkzBeamMinDepth -MinDepth $depth -ProcessId 1 } | Should -Throw -ExceptionType ([System.ArgumentException])
    }
}

Describe 'Switch-HkzBeamJoint (#81)' {
    It 'looks for HomesKZ2, and has no 1階床' {
        { Switch-HkzBeamJoint -Plan 3階床 -GridX 41 -GridY 28 -ProcessId 1 } | Should -Throw '*HomesKZ2 が起動していません*'
        { Switch-HkzBeamJoint -Plan 1階床 -GridX 41 -GridY 28 -ProcessId 1 } | Should -Throw
    }
}

Describe 'Import-HkzIfc -Beams' {
    It 'rejects a file without beams before it looks for HomesKZ2' {
        { Import-HkzIfc (Join-Path $PSScriptRoot 'fixtures\box.ifc') -Beams -ProcessId 1 } | Should -Throw '*IfcBeam がありません*'
    }

    It 'rejects a file with two grids before it looks for HomesKZ2' {
        $f = Join-Path $TestDrive 'grids.ifc'
        $text = [System.IO.File]::ReadAllText((Join-Path $PSScriptRoot 'fixtures\box.ifc'))
        $grid = [regex]::Match($text, '(?m)^#\d+=IFCGRID\(.*$').Value.TrimEnd("`r")
        $grid | Should -Not -BeNullOrEmpty
        [System.IO.File]::WriteAllText($f, $text.Replace($grid, "$grid`n" + ($grid -replace '^#\d+', '#999999')))
        { Import-HkzIfc $f -ProcessId 1 } | Should -Throw '*IfcGrid が 2 個*'
    }

    It 'gives HomesKZ2 a copy whose rows left unread are the beams only' {
        $path = Join-Path $PSScriptRoot 'fixtures\many3.ifc'
        $r = & $script:Module { param($p, $d) New-HkzBeamIfc $p $d } $path "$TestDrive"
        $r.Beams | Should -Be 27
        $r.Unnamed | Should -Be 27
        $before = & $script:Module { param($p) Read-HkzStepFile $p } $path
        $after = & $script:Module { param($p) Read-HkzStepFile $p } $r.Path
        $after.Count | Should -Be $before.Count
        foreach ($id in $before.Keys) {
            $b = $before[$id]; $a = $after[$id]
            if ($b.Type -cin @('IFCSLAB', 'IFCCOVERING', 'IFCMEMBER')) {
                $a.Type | Should -Be 'IFCBUILDINGELEMENTPROXY'
                $x = & $script:Module { param($t) ConvertFrom-HkzStepArgument $t } $b.Args
                $y = & $script:Module { param($t) ConvertFrom-HkzStepArgument $t } $a.Args
                $y.Count | Should -Be 9
                $y[8] | Should -BeNullOrEmpty
                ($y[0..7] -join '|') | Should -Be ($x[0..7] -join '|')
            } elseif ($a.Type -cne $b.Type -or $a.Args -cne $b.Args) { throw "$id changed" }
        }
    }

    It 'keeps the elements whose name, or that of their type, tells HomesKZ2 the part' {
        $f = Join-Path $TestDrive 'named.ifc'
        $d = Join-Path $TestDrive 'named'
        $null = New-Item -ItemType Directory -Path $d
        $lines = @(
            'ISO-10303-21;', 'HEADER;', 'ENDSEC;', 'DATA;'
            "#1=IFCMEMBER('a',#90,'\X2\6BCD5C4B\X0\',`$,`$,#91,#92,`$);"           # 母屋
            "#2=IFCMEMBER('b',#90,'\X2\57826728\X0\',`$,`$,#91,#92,`$);"           # 垂木
            "#3=IFCMEMBER('c',#90,'M1',`$,`$,#91,#92,`$);"                            # its type: 母屋
            "#4=IFCSLAB('d',#90,'\X2\5C4B6839\X0\',`$,`$,#91,#92,`$,.ROOF.);"      # 屋根
            "#5=IFCMEMBER('e',#90,'\X2\6BCD5C4B\X0\',`$,`$,#91,#92,`$);"           # its type: T
            "#6=IFCBEAM('f',#90,'\X2\5C0F5C4B6881\X0\',`$,`$,#91,#92,`$);"         # 小屋梁
            "#7=IFCBEAM('g',#90,'B1',`$,`$,#91,#92,`$);"
            "#8=IFCMEMBERTYPE('h',#90,'\X2\6BCD5C4B\X0\',`$,`$,`$,`$,`$,`$,.PURLIN.);"
            "#9=IFCMEMBERTYPE('i',#90,'T',`$,`$,`$,`$,`$,`$,.PURLIN.);"
            "#10=IFCRELDEFINESBYTYPE('j',#90,`$,`$,(#3),#8);"
            "#11=IFCRELDEFINESBYTYPE('k',#90,`$,`$,(#5),#9);"
        )
        [System.IO.File]::WriteAllText($f, ($lines -join "`n"))
        $r = & $script:Module { param($p, $d) New-HkzBeamIfc $p $d } $f $d
        $r.Beams | Should -Be 2
        $r.Unnamed | Should -Be 1
        $r.Rows | Should -Be 1
        $r.Dropped.Count | Should -Be 0
        $after = & $script:Module { param($p) Read-HkzStepFile $p } $r.Path
        @(1..7 | ForEach-Object { $after["#$_"].Type }) | Should -Be @('IFCMEMBER', 'IFCBUILDINGELEMENTPROXY', 'IFCMEMBER', 'IFCSLAB', 'IFCBUILDINGELEMENTPROXY', 'IFCBEAM', 'IFCBEAM')
    }

    It 'tells the names left out that HomesKZ2 may read, and the rows of the beams' {
        $f = Join-Path $TestDrive 'dropped.ifc'
        $d = Join-Path $TestDrive 'dropped'
        $null = New-Item -ItemType Directory -Path $d
        $lines = @(
            'ISO-10303-21;', 'HEADER;', "FILE_SCHEMA(('IFC2X3'));", 'ENDSEC;', 'DATA;'
            "#1=IFCMEMBER('a',#90,'\X2\88C552A0\X0\',`$,`$,#91,#92,`$);"           # 装加 (not tried)
            "#2=IFCCOVERING('b',#90,'C1',`$,`$,#91,#92,`$,.ROOFING.);"
            "#3=IFCBEAM('c',#90,'B1',`$,`$,#91,#92,`$);"
            "#4=IFCBEAM('d',#90,'B2',`$,`$,#91,#92,`$);"
            "#5=IFCBEAM('e',#90,'B3',`$,`$,#91,#92,`$);"
            "#6=IFCBEAMTYPE('f',#90,'TB1',`$,`$,`$,`$,`$,`$,.BEAM.);"
            "#7=IFCRELDEFINESBYTYPE('g',#90,`$,`$,(#3,#4),#6);"
        )
        [System.IO.File]::WriteAllText($f, ($lines -join "`n"))
        $r = & $script:Module { param($p, $d) New-HkzBeamIfc $p $d } $f $d
        $r.Dropped | Should -Be @([string][char]0x88C5 + [char]0x52A0)
        $r.Unnamed | Should -Be 3
        $r.Rows | Should -Be 2
        # A name on two storeys: a row under each.
        [System.IO.File]::WriteAllText($f, (($lines + @(
                        "#8=IFCRELCONTAINEDINSPATIALSTRUCTURE('h',#90,`$,`$,(#3),#80);"
                        "#9=IFCRELCONTAINEDINSPATIALSTRUCTURE('i',#90,`$,`$,(#4,#5),#81);")) -join "`n"))
        $r = & $script:Module { param($p, $d) New-HkzBeamIfc $p $d } $f $d
        $r.Rows | Should -Be 3
        # The same names as raw Shift_JIS bytes are not decoded: told too.
        $sjis = [byte[]](0x95, 0xEA, 0x89, 0xAE)
        $enc = [System.Text.Encoding]::GetEncoding(28591)
        [System.IO.File]::WriteAllText($f, ($lines -join "`n").Replace('\X2\88C552A0\X0\', $enc.GetString($sjis)), $enc)
        $r = & $script:Module { param($p, $d) New-HkzBeamIfc $p $d } $f $d
        $r.Dropped.Count | Should -Be 1
    }

    It 'takes <name> of <type> as a part: <kept>' -ForEach @(
        @{ type = 'IFCMEMBER'; name = '大引'; kept = $true }
        @{ type = 'IFCMEMBER'; name = '軒桁'; kept = $true }
        @{ type = 'IFCBEAM'; name = '胴差'; kept = $true }
        @{ type = 'IFCBEAM'; name = '大引'; kept = $true }
        @{ type = 'IFCCOVERING'; name = '屋根'; kept = $true }
        @{ type = 'IFCCOVERING'; name = '天井'; kept = $false }
        @{ type = 'IFCSLAB'; name = '野地板'; kept = $false }
        @{ type = 'IFCMEMBER'; name = '頭つなぎ'; kept = $false }
    ) {
        $f = Join-Path $TestDrive 'part.ifc'
        $d = Join-Path $TestDrive 'part'
        $null = New-Item -ItemType Directory -Path $d -Force
        $last = if ($type -in 'IFCSLAB', 'IFCCOVERING') { ',$' } else { '' }
        [System.IO.File]::WriteAllText($f, "ISO-10303-21;`nHEADER;`nENDSEC;`nDATA;`n#1=$type('a',#2,'$name',`$,`$,#3,#4,`$$last);")
        $r = & $script:Module { param($p, $d) New-HkzBeamIfc $p $d } $f $d
        $after = & $script:Module { param($p) Read-HkzStepFile $p } $r.Path
        $after['#1'].Type | Should -Be $(if ($kept) { $type } else { 'IFCBUILDINGELEMENTPROXY' })
        $r.Unnamed | Should -Be 0
        $r.Dropped.Count | Should -Be 0
    }

    It 'expects one row for the beams of one name in a storey' {
        $f = Join-Path $TestDrive 'same.ifc'
        $d = Join-Path $TestDrive 'same'
        $null = New-Item -ItemType Directory -Path $d
        [System.IO.File]::WriteAllText($f, "ISO-10303-21;`nHEADER;`nENDSEC;`nDATA;`n#1=IFCBEAM('a',#2,'B1',`$,`$,#3,#4,`$);`n#5=IFCBEAM('b',#2,'B1',`$,`$,#3,#4,`$);")
        $r = & $script:Module { param($p, $d) New-HkzBeamIfc $p $d } $f $d
        $r.Unnamed | Should -Be 2
        $r.Rows | Should -Be 1
    }

    It 'keeps the bytes of a file with a byte order mark' {
        $f = Join-Path $TestDrive 'bom.ifc'
        $d = Join-Path $TestDrive 'bom'
        $null = New-Item -ItemType Directory -Path $d
        $name = [string][char]0x571F + [char]0x53F0   # 土台
        [System.IO.File]::WriteAllText($f, "ISO-10303-21;`nHEADER;`nENDSEC;`nDATA;`n#1=IFCBEAM('a',#2,'$name',`$,`$,#3,#4,`$);", (New-Object System.Text.UTF8Encoding $true))
        $r = & $script:Module { param($p, $d) New-HkzBeamIfc $p $d } $f $d
        $r.Unnamed | Should -Be 0
        [Convert]::ToBase64String([System.IO.File]::ReadAllBytes($r.Path)) | Should -BeExactly ([Convert]::ToBase64String([System.IO.File]::ReadAllBytes($f)))
    }

    It 'rejects a schema other than IFC2X3' {
        $f = Join-Path $TestDrive 'ifc4.ifc'
        [System.IO.File]::WriteAllText($f, "ISO-10303-21;`nHEADER;`nFILE_SCHEMA(('IFC4'));`nENDSEC;`nDATA;`n#1=IFCBEAM('a',#2,'B1',`$,`$,#3,#4,`$,.BEAM.);")
        { & $script:Module { param($p, $d) New-HkzBeamIfc $p $d } $f $TestDrive } | Should -Throw '*IFC2X3*'
    }

    It 'keeps names with quotes, brackets and bytes that are not ASCII' {
        $enc = [System.Text.Encoding]::GetEncoding(28591)
        $f = Join-Path $TestDrive 'src.ifc'
        $d = Join-Path $TestDrive 'copy'
        $null = New-Item -ItemType Directory -Path $d
        $name = "a''b);,(" + [char]0x8F + [char]0xB0
        $head = "ISO-10303-21;`nHEADER;`nENDSEC;`nDATA;`n"
        [System.IO.File]::WriteAllText($f, $head + "#1=IFCSLAB('g',#2,'$name',`$,`$,#3,#4,`$,.FLOOR.);`n#5=IFCBEAM('h',#2,'x',`$,`$,#3,#4,`$);", $enc)
        $r = & $script:Module { param($p, $d) New-HkzBeamIfc $p $d } $f $d
        $r.Beams | Should -Be 1
        [System.IO.File]::ReadAllText($r.Path, $enc) | Should -BeExactly ($head + "#1=IFCBUILDINGELEMENTPROXY('g',#2,'$name',`$,`$,#3,#4,`$,`$);`n#5=IFCBEAM('h',#2,'x',`$,`$,#3,#4,`$);")
    }
}

Describe 'window lookup' {
    It 'finds no window of a process that is not HomesKZ2' {
        @(& $script:Module { Get-HkzTopWindow -ProcessId $PID }).Count | Should -Be 0
    }

    It 'gives up after the timeout and says so' {
        { & $script:Module { Wait-HkzWindow -Title 'no such window' -TimeoutSeconds 1 } } | Should -Throw '*HomesKZ2 の窓（タイトル*'
    }
}

# The handling of HomesKZ2's messages, with the window helpers mocked.
Describe 'messages' {
    BeforeAll {
        $script:Pressed = [System.Collections.ArrayList]::new()
        & $script:Module { $script:RepeatWaitMs = 600 }
        Mock -ModuleName HomesKZ Get-HkzChild { [pscustomobject]@{ Visible = $true; Class = 'WindowsForms10.BUTTON.app.0'; Enabled = $true; Text = 'OK' } }
        Mock -ModuleName HomesKZ Invoke-HkzButton { [void]$script:Pressed.Add("$($Window.Hwnd) $Name") }
        function New-Message([int]$Hwnd, [string]$Text, [string]$Title = 'ホームズ君「構造EX」') {
            [pscustomobject]@{ Hwnd = [IntPtr]$Hwnd; Title = $Title; ProcessId = 1; Text = $Text }
        }
    }
    AfterAll { & $script:Module { $script:RepeatWaitMs = 3000 } }
    BeforeEach { $script:Pressed.Clear(); $script:Shown = 0 }

    It 'closes the same message shown again after OK' {
        Mock -ModuleName HomesKZ Get-HkzMessage { $script:Shown++; if ($script:Shown -le 2) { New-Message (100 + $script:Shown) '一括印刷を完了しました。' } }
        & $script:Module { param($m) Close-HkzMessage $m } (New-Message 100 '一括印刷を完了しました。')
        @($script:Pressed) | Should -Be @('100 OK', '101 OK', '102 OK')
    }

    It 'leaves another message shown after OK' {
        Mock -ModuleName HomesKZ Get-HkzMessage { New-Message 200 '許容応力度計算が未計算です。' }
        & $script:Module { param($m) Close-HkzMessage $m } (New-Message 100 '一括印刷を完了しました。')
        @($script:Pressed) | Should -Be @('100 OK')
    }

    It 'does not wait for a repeat of a message without its text' {
        Mock -ModuleName HomesKZ Get-HkzMessage { New-Message 101 '' }
        & $script:Module { Close-HkzMessage ([pscustomobject]@{ Hwnd = [IntPtr]100; Title = 'ホームズ君' }) }
        @($script:Pressed) | Should -Be @('100 OK')
        Should -Invoke -ModuleName HomesKZ Get-HkzMessage -Times 0 -Exactly
    }

    It 'takes a message box titled like the main window for a message, not for the main window' {
        Mock -ModuleName HomesKZ Get-HkzTopWindow {
            [pscustomobject]@{ Hwnd = [IntPtr]5; Title = 'ホームズ君「構造EX」 Ver5.20 - 物件'; ProcessId = 1 }
            [pscustomobject]@{ Hwnd = [IntPtr]6; Title = 'ホームズ君「構造EX」 Ver5.20'; ProcessId = 1 }
        }
        Mock -ModuleName HomesKZ Test-HkzDialogClass { [int]$Hwnd -eq 6 }
        Mock -ModuleName HomesKZ Get-HkzChild {
            [pscustomobject]@{ Visible = $true; Class = 'Static'; Enabled = $true; Text = '条件が未設定です。' }
            [pscustomobject]@{ Visible = $true; Class = 'Button'; Enabled = $true; Text = 'OK' }
        }
        [int](& $script:Module { Get-HkzMainWindow }).Hwnd | Should -Be 5
        @(& $script:Module { Get-HkzMessage 1 } | ForEach-Object { [int]$_.Hwnd }) | Should -Be @(6)
    }

    It 'waits while one HomesKZ2 has two main windows, not for two HomesKZ2' {
        $script:asked = 0
        Mock -ModuleName HomesKZ Start-Sleep { }
        Mock -ModuleName HomesKZ Test-HkzDialogClass { $false }
        Mock -ModuleName HomesKZ Get-HkzTopWindow {
            $script:asked++
            $t = 'ホームズ君「構造EX」 Ver5.20 - [a]'
            [pscustomobject]@{ Hwnd = [IntPtr]5; Title = $t; ProcessId = 7 }
            if ($script:asked -lt 3) { [pscustomobject]@{ Hwnd = [IntPtr]6; Title = $t; ProcessId = 7 } }
        }
        [int](& $script:Module { Get-HkzMainWindow }).Hwnd | Should -Be 5
        Mock -ModuleName HomesKZ Get-HkzTopWindow {
            foreach ($id in 7, 8) { [pscustomobject]@{ Hwnd = [IntPtr]$id; Title = 'ホームズ君「構造EX」 Ver5.20 - [a]'; ProcessId = $id } }
        }
        { & $script:Module { Get-HkzMainWindow } } | Should -Throw '*HomesKZ2 が 2 個動いています*'
    }

    It 'closes and leaves out 一括印刷を完了しました left from before, unless asked for it' {
        Mock -ModuleName HomesKZ Get-HkzTopWindow {
            [pscustomobject]@{ Hwnd = [IntPtr]7; Title = 'ホームズ君「構造EX」'; ProcessId = 1 }
            [pscustomobject]@{ Hwnd = [IntPtr]8; Title = 'ホームズ君'; ProcessId = 1 }
        }
        Mock -ModuleName HomesKZ Get-HkzChild {
            $text = if ([int]$Hwnd -eq 7) { '一括印刷を完了しました。' } else { '許容応力度計算が未計算です。' }
            [pscustomobject]@{ Visible = $true; Class = 'WindowsForms10.STATIC.app.0'; Enabled = $true; Text = $text }
            [pscustomobject]@{ Visible = $true; Class = 'WindowsForms10.BUTTON.app.0'; Enabled = $true; Text = 'OK' }
        }
        @(& $script:Module { Get-HkzMessage 1 } | ForEach-Object Text) | Should -Be @('許容応力度計算が未計算です。')
        @($script:Pressed) | Should -Be @('7 OK')
        $script:Pressed.Clear()
        @(& $script:Module { Get-HkzMessage 1 -IncludeRepeated }).Count | Should -Be 2
        @($script:Pressed).Count | Should -Be 0
    }

    It 'answers the notice of 1/2 of 壁量 and leaves other messages' {
        Mock -ModuleName HomesKZ Get-HkzMessage {
            if ($script:Shown++ -eq 0) {
                New-Message 9 "いずれかの階・方向で耐力壁の壁量が必要壁量の`r`n1/2を下回っています。 確認してください。"
                New-Message 10 '許容応力度計算が未計算です。'
            }
        }
        $texts = @(& $script:Module { Close-HkzNotice 1 @{ $script:WallNotice = 'OK' } 300 })
        $texts.Count | Should -Be 1
        $texts[0] | Should -BeLike '*1/2*'
        @($script:Pressed) | Should -Be @('9 OK')
    }

    It 'answers the notice of 1/2 before a report and its save dialog' {
        $m = New-Message 11 "いずれかの階・方向で耐力壁の壁量が`r`n必要壁量の1/2を下回っています。"
        & $script:Module { param($m) Resolve-HkzNotice $m $script:ReportNotices } $m | Should -Not -BeNullOrEmpty
        @($script:Pressed) | Should -Be @('11 OK')
    }

    It 'closes a completion notice left from before, and no other message' {
        Mock -ModuleName HomesKZ Get-HkzMessage {
            if ($script:Shown++ -eq 0) {
                New-Message 7 '一括印刷を完了しました。'
                New-Message 8 '許容応力度計算が未計算です。'
            }
        }
        & $script:Module { Clear-HkzStaleMessage 1 }
        @($script:Pressed) | Should -Be @('7 OK')
    }

    It 'throws an unexpected message while waiting, without waiting for the timeout (#12)' {
        Mock -ModuleName HomesKZ Get-HkzTopWindow { }
        Mock -ModuleName HomesKZ Get-HkzMessage { New-Message 12 '性能表示の判定画面が未確認です。' }
        Mock -ModuleName HomesKZ Close-HkzMessage { [void]$script:Pressed.Add("$($Message.Hwnd) closed") }
        $watch = [System.Diagnostics.Stopwatch]::StartNew()
        { & $script:Module { Wait-HkzWindow -Title '印刷選択' -TimeoutSeconds 30 } } | Should -Throw '*HomesKZ2 のメッセージ: 性能表示の判定画面が未確認です。*'
        $watch.Elapsed.TotalSeconds | Should -BeLessThan 10
        @($script:Pressed) | Should -Be @('12 closed')
    }

    It 'closes the window waited for when it comes after the message was closed (#12)' {
        $script:Closed = [System.Collections.ArrayList]::new()
        Mock -ModuleName HomesKZ Get-HkzTopWindow { if ($script:Pressed.Count -gt 0) { [pscustomobject]@{ Hwnd = [IntPtr]30; Title = '印刷選択'; ProcessId = 1 } } }
        Mock -ModuleName HomesKZ Get-HkzMessage { if ($script:Pressed.Count -eq 0) { New-Message 13 '認定番号は表記されません。' } }
        Mock -ModuleName HomesKZ Close-HkzMessage { [void]$script:Pressed.Add("$($Message.Hwnd) closed") }
        Mock -ModuleName HomesKZ Close-HkzWindow { [void]$script:Closed.Add($Window.Title) }
        { & $script:Module { Wait-HkzWindow -Title '印刷選択' -TimeoutSeconds 30 } } | Should -Throw '*認定番号は表記されません。*'
        @($script:Closed) | Should -Be @('印刷選択')
    }

    It 'does not close the window waited for after a question was cancelled (#12)' {
        $script:Closed = [System.Collections.ArrayList]::new()
        Mock -ModuleName HomesKZ Get-HkzChild {
            [pscustomobject]@{ Visible = $true; Class = 'WindowsForms10.BUTTON.app.0'; Enabled = $true; Text = 'OK' }
            [pscustomobject]@{ Visible = $true; Class = 'WindowsForms10.BUTTON.app.0'; Enabled = $true; Text = 'キャンセル' }
        }
        Mock -ModuleName HomesKZ Get-HkzTopWindow { if ($script:Pressed.Count -gt 0) { [pscustomobject]@{ Hwnd = [IntPtr]31; Title = '印刷選択'; ProcessId = 1 } } }
        Mock -ModuleName HomesKZ Get-HkzMessage { if ($script:Pressed.Count -eq 0) { New-Message 17 'このまま帳票を出力してよろしいですか？' } }
        Mock -ModuleName HomesKZ Close-HkzMessage { [void]$script:Pressed.Add("$($Message.Hwnd) closed") }
        Mock -ModuleName HomesKZ Close-HkzWindow { [void]$script:Closed.Add($Window.Title) }
        { & $script:Module { Wait-HkzWindow -Title '印刷選択' -TimeoutSeconds 30 } } | Should -Throw '*よろしいですか*'
        @($script:Pressed) | Should -Be @('17 closed')
        @($script:Closed).Count | Should -Be 0
    }

    It 'leaves a message to the timeout with -AllowMessage' {
        Mock -ModuleName HomesKZ Get-HkzTopWindow { }
        Mock -ModuleName HomesKZ Get-HkzMessage { New-Message 14 '許容応力度計算が未計算です。' }
        { & $script:Module { Wait-HkzWindow -Title '印刷選択' -TimeoutSeconds 3 -AllowMessage } } | Should -Throw '*HomesKZ2 の窓（タイトル*'
        @($script:Pressed).Count | Should -Be 0
    }

    It 'throws when the start screen finds no license (#13)' {
        Mock -ModuleName HomesKZ Get-HkzChild { [pscustomobject]@{ Visible = $true; Class = 'WindowsForms10.STATIC.app.0'; Enabled = $true; Text = "選択可能なライセンスが`r`n見つかりませんでした。" } }
        { & $script:Module { Test-HkzLicense ([pscustomobject]@{ Hwnd = [IntPtr]15; Title = 'ホームズ君「構造EX」 へようこそ' }) } } | Should -Throw '*ライセンスを見つけられませんでした*'
        Mock -ModuleName HomesKZ Get-HkzChild { [pscustomobject]@{ Visible = $true; Class = 'WindowsForms10.STATIC.app.0'; Enabled = $true; Text = 'Ver.5.20' } }
        { & $script:Module { Test-HkzLicense ([pscustomobject]@{ Hwnd = [IntPtr]15; Title = 'ホームズ君「構造EX」 へようこそ' }) } } | Should -Not -Throw
    }

    It 'stops on a line-broken text of -StopOn (#13)' {
        Mock -ModuleName HomesKZ Get-HkzTopWindow { [pscustomobject]@{ Hwnd = [IntPtr]16; Title = 'ホームズ君「構造EX」 へようこそ'; ProcessId = 1 } }
        Mock -ModuleName HomesKZ Get-HkzChild { [pscustomobject]@{ Visible = $true; Class = 'WindowsForms10.STATIC.app.0'; Enabled = $true; Text = "選択可能なライセンスが`r`n見つかりませんでした。" } }
        { & $script:Module { Wait-HkzWindow -Label 'データを開きました。' -TimeoutSeconds 30 -StopOn @($script:NoLicenseText) } } | Should -Throw '*ライセンス*'
    }
}

# The Win32 helpers on a WinForms form of the test (the same kind of windows as
# HomesKZ2's dialogs): labels and fields are created in reverse order, as there.
Describe 'Native' {
    BeforeAll {
        Add-Type -AssemblyName System.Windows.Forms
        $script:Form = New-Object System.Windows.Forms.Form
        $script:Form.ShowInTaskbar = $false
        $script:Form.Opacity = 0
        function Add-Control($c, [int]$x, [int]$y, [int]$w) { $c.SetBounds($x, $y, $w, 20); $script:Form.Controls.Add($c); $c }
        $script:Combo = Add-Control (New-Object System.Windows.Forms.ComboBox) 120 60 120
        [void]$script:Combo.Items.AddRange(@('FD(GLから400mm)', '1F(GLから450mm)'))
        $script:Below = Add-Control (New-Object System.Windows.Forms.TextBox) 10 110 120
        $script:Right = Add-Control (New-Object System.Windows.Forms.TextBox) 120 10 120
        $script:ComboLabel = Add-Control (New-Object System.Windows.Forms.Label) 10 60 100
        $script:BelowLabel = Add-Control (New-Object System.Windows.Forms.Label) 10 85 100
        $script:RightLabel = Add-Control (New-Object System.Windows.Forms.Label) 10 10 100
        $script:Form.Show()
        [System.Windows.Forms.Application]::DoEvents()
    }
    AfterAll { $script:Form.Close(); $script:Form.Dispose() }

    It 'finds the edit box to the right of a label' {
        [HomesKZ.Native]::FieldNear($script:RightLabel.Handle, $false) | Should -Be $script:Right.Handle
    }

    It 'finds the edit box below a label' {
        [HomesKZ.Native]::FieldNear($script:BelowLabel.Handle, $false) | Should -Be $script:Below.Handle
    }

    It 'finds the combo box next to a label' {
        [HomesKZ.Native]::FieldNear($script:ComboLabel.Handle, $true) | Should -Be $script:Combo.Handle
    }

    It 'reads the items of a combo box' {
        [HomesKZ.Native]::ComboItems($script:Combo.Handle) | Should -Be @('FD(GLから400mm)', '1F(GLから450mm)')
    }

    It 'sets and reads the text of an edit box' {
        [HomesKZ.Native]::SetText($script:Right.Handle, 'C:\hkz-work\箱.ifc')
        [HomesKZ.Native]::Text($script:Right.Handle) | Should -BeExactly 'C:\hkz-work\箱.ifc'
    }

    It 'types Japanese characters into an edit box (#28)' {
        $name = 'C:\hkz-work\（仮称）　テスト邸新築工事_20261215_確認申請_6.pdf'
        [HomesKZ.Native]::SetText($script:Below.Handle, '')
        [HomesKZ.Native]::SendChars($script:Below.Handle, $name)
        [HomesKZ.Native]::Text($script:Below.Handle) | Should -BeExactly $name
    }

    It 'counts the pixels that differ between two images' {
        [HomesKZ.Native]::ImageDiff([byte[]]@(1, 2, 3, 255, 4, 5, 6, 255), [byte[]]@(1, 2, 3, 0, 4, 5, 7, 255)) | Should -Be 1
        [HomesKZ.Native]::ImageDiff([byte[]]@(1, 2, 3, 4), [byte[]]@(1, 2, 3, 4, 5, 6, 7, 8)) | Should -Be -1
        [HomesKZ.Native]::ImageDiff($null, [byte[]]@(1, 2, 3, 4)) | Should -Be -1
    }

    It 'sums the colors of an image around a point without the fourth byte' {
        # 2 x 2 pixels.
        $img = [byte[]]@(1, 2, 3, 255, 4, 5, 6, 255, 7, 8, 9, 255, 10, 11, 12, 255)
        [HomesKZ.Native]::ImageSum($img, 2, 0, 0, 1) | Should -Be 78
        [HomesKZ.Native]::ImageSum($img, 2, 1, 0, 0) | Should -Be 15
    }

    It 'reads the image of a window and tells when it changes' {
        # A form of its own, not layered (the form above is transparent), off the screen.
        $f = New-Object System.Windows.Forms.Form
        $f.ShowInTaskbar = $false
        $f.StartPosition = 'Manual'
        $f.SetBounds(-3000, -3000, 200, 100)
        $box = New-Object System.Windows.Forms.TextBox
        $box.SetBounds(10, 10, 150, 20)
        $f.Controls.Add($box)
        try {
            $f.Show()
            [System.Windows.Forms.Application]::DoEvents()
            $a = [HomesKZ.Native]::ClientImage($box.Handle)
            # The runner of CI has no desktop that paints (PrintWindow fails
            # there): then the reason must be given. On a desktop (the VM of
            # docs/survey.md, scripts/e2e-vm.ps1) the image is read.
            if ($null -eq $a) {
                [HomesKZ.Native]::LastImageError | Should -Not -BeNullOrEmpty
                Set-ItResult -Inconclusive -Because "PrintWindow does not paint here: $([HomesKZ.Native]::LastImageError)"
                return
            }
            [HomesKZ.Native]::LastImageError | Should -BeNullOrEmpty
            $a.Length | Should -Be ($box.ClientSize.Width * $box.ClientSize.Height * 4)
            [HomesKZ.Native]::ImageDiff($a, [HomesKZ.Native]::ClientImage($box.Handle)) | Should -Be 0
            $box.Text = 'WWWWWWWWWWWW'
            [System.Windows.Forms.Application]::DoEvents()
            [HomesKZ.Native]::ImageDiff($a, [HomesKZ.Native]::ClientImage($box.Handle)) | Should -BeGreaterThan 0
        } finally { $f.Close(); $f.Dispose() }
    }
}

Describe 'paper settings of 印刷選択 (#8)' {
    BeforeAll {
        Add-Type -AssemblyName System.Windows.Forms
        $script:Paper = New-Object System.Windows.Forms.Form
        $script:Paper.ShowInTaskbar = $false
        $script:Paper.Opacity = 0
        $script:Paper.SetBounds(0, 0, 420, 200)
        function Add-PaperControl($c, [int]$x, [int]$y, [int]$w, [string[]]$Items, [string]$Text) {
            $c.SetBounds($x, $y, $w, 20)
            if ($Items) { [void]$c.Items.AddRange($Items); $c.DropDownStyle = 'DropDownList'; $c.SelectedIndex = 0 }
            if ($Text) { $c.Text = $Text }
            $script:Paper.Controls.Add($c); $c
        }
        $null = Add-PaperControl (New-Object System.Windows.Forms.Label) 10 10 150 -Text '平面図の用紙設定'
        $script:PlanLayout = Add-PaperControl (New-Object System.Windows.Forms.ComboBox) 10 32 120 -Items @('用紙　縦', '用紙　横', '用紙　横　階別', '用紙　縦　階別')
        $script:PlanSize = Add-PaperControl (New-Object System.Windows.Forms.ComboBox) 140 32 60 -Items @('A4', 'A3')
        $script:PlanScale = Add-PaperControl (New-Object System.Windows.Forms.ComboBox) 210 32 80 -Items @('自動', '1/50', '1/100', '1/200')
        $null = Add-PaperControl (New-Object System.Windows.Forms.Label) 10 70 150 -Text '立面図の用紙設定'
        $script:ElevLayout = Add-PaperControl (New-Object System.Windows.Forms.ComboBox) 10 92 120 -Items @('用紙　縦', '用紙　横')
        $script:ElevSize = Add-PaperControl (New-Object System.Windows.Forms.ComboBox) 140 92 60 -Items @('A4', 'A3')
        $script:Paper.Show()
        [System.Windows.Forms.Application]::DoEvents()
        $script:PaperWindow = [pscustomobject]@{ Hwnd = $script:Paper.Handle; Title = '印刷選択' }
    }
    AfterAll { $script:Paper.Close(); $script:Paper.Dispose() }

    It 'finds the combo boxes of each group by their items' {
        $plan = & $script:Module { param($w) Get-HkzPaperComboSet $w '平面図の用紙設定' } $script:PaperWindow
        $plan.Layout | Should -Be $script:PlanLayout.Handle
        $plan.Size | Should -Be $script:PlanSize.Handle
        $plan.Scale | Should -Be $script:PlanScale.Handle
        @($plan.Duplicate).Count | Should -Be 0
        $elev = & $script:Module { param($w) Get-HkzPaperComboSet $w '立面図の用紙設定' } $script:PaperWindow
        $elev.Layout | Should -Be $script:ElevLayout.Handle
        $elev.Size | Should -Be $script:ElevSize.Handle
        $elev.ContainsKey('Scale') | Should -BeFalse
        & $script:Module { param($w) Get-HkzPaperComboSet $w '基礎詳細図の用紙設定' } $script:PaperWindow | Should -BeNullOrEmpty
    }

    # The item is chosen already, so that no message is sent from another
    # thread to this form (whose thread waits): this tells which item is meant.
    It 'takes <want> for <item>' -ForEach @(
        @{ want = '横階別'; item = '用紙　横　階別'; combo = 'PlanLayout' }
        @{ want = '縦'; item = '用紙　縦'; combo = 'PlanLayout' }
        @{ want = 'A3'; item = 'A3'; combo = 'PlanSize' }
        @{ want = '1/100'; item = '1/100'; combo = 'PlanScale' }
    ) {
        $c = Get-Variable -Scope Script -Name $combo -ValueOnly
        $c.SelectedItem = $item
        [System.Windows.Forms.Application]::DoEvents()
        { & $script:Module { param($h, $w) Set-HkzComboItem $h $w 'x' } $c.Handle $want } | Should -Not -Throw
        $c.SelectedItem | Should -Be $item
    }

    It 'rejects an item the combo box does not have, with the items' {
        { & $script:Module { param($h) Set-HkzComboItem $h '1/75' '平面図の縮尺' } $script:PlanScale.Handle } | Should -Throw '*1/50, 1/100*'
    }

    It 'rejects <why> before HomesKZ2 is touched' -ForEach @(
        @{ why = 'an unknown layout'; params = @{ PlanLayout = '斜め' } }
        @{ why = 'an unknown paper'; params = @{ PlanPaperSize = 'B4' } }
        @{ why = 'a scale that is not 1/n'; params = @{ PlanScale = '100' } }
        @{ why = 'a layout of the elevations by storey'; params = @{ ElevationLayout = '横階別' } }
    ) {
        { Export-HkzReport -Path (Join-Path $TestDrive 'p.pdf') -ProcessId 1 @params } | Should -Throw -ExceptionType ([System.Management.Automation.ParameterBindingException])
    }
}

Describe 'drawings (#24)' {
    It '<name> fails without a HomesKZ2 main window' -ForEach @(
        @{ name = 'Get-HkzGridLine'; params = @{} }
        @{ name = 'Remove-HkzBearingWall'; params = @{ Storey = 1; GridX = 41; GridY = 28 } }
        @{ name = 'Remove-HkzBearingWall'; params = @{ Storey = 2; GridX = 41.5; GridY = 28; Face = '上' } }
        @{ name = 'Set-HkzBrace'; params = @{ Storey = 1; GridX = 41; GridY = 28; Type = 'ダブル' } }
        @{ name = 'Undo-HkzEdit'; params = @{} }
        @{ name = 'Get-HkzBeam'; params = @{ Plan = '2階床'; GridX = 41.5; GridY = 28 } }
        @{ name = 'Get-HkzBeam'; params = @{ Plan = '3階小屋'; GridX = 41.5; GridY = 28 } }
        @{ name = 'Set-HkzBeamLevel'; params = @{ Plan = '3階床'; GridX = 41.5; GridY = 28; Offset = -100 } }
        @{ name = 'Set-HkzBeamLevel'; params = @{ Plan = '2階床'; GridX = 41.5; GridY = 28; Offset = -100 } }
        @{ name = 'Get-HkzColumn'; params = @{ Storey = 1; GridX = 41; GridY = 28 } }
        @{ name = 'Set-HkzColumnBuckling'; params = @{ Storey = 1; GridX = 41; GridY = 28; Length = 2700 } }
        @{ name = 'Set-HkzColumnBuckling'; params = @{ Storey = 1; GridX = 41; GridY = 28; Auto = $true } }
        @{ name = 'Add-HkzColumn'; params = @{ Storey = 2; GridX = 41; GridY = 28 } }
        @{ name = 'Remove-HkzAtticStorage'; params = @{ Storey = 2; GridX = 41; GridY = 28 } }
        @{ name = 'Add-HkzBoardWall'; params = @{ Storey = 1; GridX = 41; GridY = 28; ToGridX = 43; ToGridY = 28; Face = '下'; Row = 1 } }
        @{ name = 'Move-HkzOpening'; params = @{ Storey = 1; GridX = 45; GridY = 40; ToGridX = 44.85; ToGridY = 40 } }
        @{ name = 'Resize-HkzOpening'; params = @{ Storey = 1; GridX = 44.1; GridY = 40; ToGridX = 44.3; ToGridY = 40 } }
        @{ name = 'Add-HkzDimensionPoint'; params = @{ Storey = 1; GridX = 38; GridY = 40; Distance = 455; Direction = '上' } }
    ) {
        { & $name @params -ProcessId 1 } | Should -Throw '*HomesKZ2 が起動していません*'
    }

    It 'rejects <name> with <why>' -ForEach @(
        @{ name = 'Remove-HkzBearingWall'; why = 'storey 4'; params = @{ Storey = 4; GridX = 41; GridY = 28 } }
        @{ name = 'Remove-HkzBearingWall'; why = 'an unknown face'; params = @{ Storey = 1; GridX = 41; GridY = 28; Face = '表' } }
        @{ name = 'Set-HkzBrace'; why = 'an unknown type'; params = @{ Storey = 1; GridX = 41; GridY = 28; Type = 'たすき' } }
        @{ name = 'Get-HkzBeam'; why = 'the plan 基礎'; params = @{ Plan = '基礎'; GridX = 41.5; GridY = 28 } }
        @{ name = 'Set-HkzBeamLevel'; why = 'an offset out of range'; params = @{ Plan = '2階床'; GridX = 41.5; GridY = 28; Offset = 10000 } }
        @{ name = 'Set-HkzColumnBuckling'; why = 'both -Length and -Auto'; params = @{ Storey = 1; GridX = 41; GridY = 28; Length = 2700; Auto = $true } }
        @{ name = 'Set-HkzColumnBuckling'; why = 'a length of 0'; params = @{ Storey = 1; GridX = 41; GridY = 28; Length = 0 } }
        @{ name = 'Add-HkzColumn'; why = 'storey 0'; params = @{ Storey = 0; GridX = 41; GridY = 28 } }
        @{ name = 'Add-HkzBoardWall'; why = 'a slanted wall'; params = @{ Storey = 1; GridX = 41; GridY = 28; ToGridX = 43; ToGridY = 29; Face = '下'; Row = 1 } }
        @{ name = 'Add-HkzBoardWall'; why = 'a wall of no length'; params = @{ Storey = 1; GridX = 41; GridY = 28; ToGridX = 41; ToGridY = 28; Face = '下'; Row = 1 } }
        @{ name = 'Add-HkzBoardWall'; why = 'the side 左 of a wall across'; params = @{ Storey = 1; GridX = 41; GridY = 28; ToGridX = 43; ToGridY = 28; Face = '左'; Row = 1 } }
        @{ name = 'Add-HkzBoardWall'; why = 'the side 上 of a wall down'; params = @{ Storey = 1; GridX = 41; GridY = 28; ToGridX = 41; ToGridY = 30; Face = '上'; Row = 1 } }
        @{ name = 'Add-HkzBoardWall'; why = 'row 0'; params = @{ Storey = 1; GridX = 41; GridY = 28; ToGridX = 43; ToGridY = 28; Face = '下'; Row = 0 } }
        @{ name = 'Add-HkzDimensionPoint'; why = 'a distance of 0'; params = @{ Storey = 1; GridX = 38; GridY = 40; Distance = 0; Direction = '上' } }
    ) {
        $err = $null
        try { & $name @params -ProcessId 1 } catch { $err = $_ }
        $err | Should -Not -BeNullOrEmpty
        "$err" | Should -Not -BeLike '*HomesKZ2 が起動していません*'
    }

    It 'puts grid (<x>, <y>) at <px>, <py> of the drawing' -ForEach @(
        @{ x = 39; y = 26; px = 0; py = 0 }
        @{ x = 41; y = 28; px = 69; py = 69 }
        @{ x = 41.5; y = 30; px = 86; py = 138 }
    ) {
        $view = [pscustomobject]@{ Left = 39; Top = 26; PixelsPerGrid = 910 / 100 * 96 / 25.4; Width = 860; Height = 526 }
        & $script:Module { param($v, $a, $b) Get-HkzPlanPoint $v $a $b } $view $x $y | Should -Be @($px, $py)
    }

    It 'does not click outside the drawing shown' {
        $view = [pscustomobject]@{ Left = 39; Top = 26; PixelsPerGrid = 910 / 100 * 96 / 25.4; Width = 860; Height = 526 }
        { & $script:Module { param($v) Get-HkzPlanPoint $v 38 28 } $view } | Should -Throw '*not in the part*'
        { & $script:Module { param($v) Get-HkzPlanPoint $v 41 42 } $view } | Should -Throw '*not in the part*'
    }
}

Describe 'roofs and parapets by hand (#67)' {
    It '<name> fails without a HomesKZ2 main window' -ForEach @(
        @{ name = 'Add-HkzRoof'; params = @{ Storey = 3; GridX = 10; GridY = 10; ToGridX = 16.5; ToGridY = 16 } }
        @{ name = 'Add-HkzRoof'; params = @{ Storey = 1; GridX = 16; GridY = 16; ToGridX = 10; ToGridY = 10; Pitch = 4.5; Rise = '左' } }
        @{ name = 'Add-HkzParapet'; params = @{ Storey = 3; GridX = 10; GridY = 10; ToGridX = 16; ToGridY = 10; Height = 1150 } }
        @{ name = 'Remove-HkzParapet'; params = @{ Storey = 3; GridX = 13; GridY = 10 } }
    ) {
        { & $name @params -ProcessId 1 } | Should -Throw '*HomesKZ2 が起動していません*'
    }

    It 'rejects <name> with <why>' -ForEach @(
        @{ name = 'Add-HkzRoof'; why = 'corners on one line'; params = @{ Storey = 3; GridX = 10; GridY = 10; ToGridX = 16; ToGridY = 10 } }
        @{ name = 'Add-HkzRoof'; why = 'half a grid of width'; params = @{ Storey = 3; GridX = 10; GridY = 10; ToGridX = 10.5; ToGridY = 16 } }
        @{ name = 'Add-HkzRoof'; why = 'a corner off the half grid'; params = @{ Storey = 3; GridX = 10.25; GridY = 10; ToGridX = 16; ToGridY = 16 } }
        @{ name = 'Add-HkzRoof'; why = 'a pitch of 0.3'; params = @{ Storey = 3; GridX = 10; GridY = 10; ToGridX = 16; ToGridY = 16; Pitch = 0.3 } }
        @{ name = 'Add-HkzParapet'; why = 'one point'; params = @{ Storey = 3; GridX = 10; GridY = 10; ToGridX = 10; ToGridY = 10; Height = 1150 } }
        @{ name = 'Add-HkzParapet'; why = 'a height of 0'; params = @{ Storey = 3; GridX = 10; GridY = 10; ToGridX = 16; ToGridY = 10; Height = 0 } }
        @{ name = 'Add-HkzParapet'; why = 'a point off the half grid'; params = @{ Storey = 3; GridX = 10; GridY = 10; ToGridX = 16; ToGridY = 10.1; Height = 1150 } }
    ) {
        $err = $null
        try { & $name @params -ProcessId 1 } catch { $err = $_ }
        $err | Should -Not -BeNullOrEmpty
        "$err" | Should -Not -BeLike '*HomesKZ2 が起動していません*'
    }
}

Describe 'Add-HkzFoundationBeam and Remove-HkzFoundationBeam (#105)' {
    It '<name> rejects the points <x1>,<y1> - <x2>,<y2>' -ForEach @(
        @{ name = 'Add-HkzFoundationBeam'; x1 = 10.25; y1 = 12; x2 = 12; y2 = 12 }
        @{ name = 'Add-HkzFoundationBeam'; x1 = 10; y1 = 12; x2 = 10; y2 = 12 }
        @{ name = 'Remove-HkzFoundationBeam'; x1 = 10; y1 = 12; x2 = 10; y2 = 12.25 }
        @{ name = 'Remove-HkzFoundationBeam'; x1 = 10; y1 = 12; x2 = 10; y2 = 12 }
    ) {
        { & $name -GridX $x1 -GridY $y1 -ToGridX $x2 -ToGridY $y2 -ProcessId 1 } | Should -Throw -ExceptionType ([System.ArgumentException])
    }

    It 'looks for the button through Find-HkzRetry without hiding it' {
        Mock -ModuleName HomesKZ Get-HkzMainWindow { [pscustomobject]@{ Hwnd = [IntPtr]::Zero } }
        { & $script:Module { Start-HkzFoundationInput 1 { throw 'no such button' } '基礎梁入力' } } | Should -Throw '*no such button*'
    }

    It '<_> takes a slanted beam and half grid points, then looks for HomesKZ2' -ForEach 'Add-HkzFoundationBeam', 'Remove-HkzFoundationBeam' {
        { & $_ -GridX 10.5 -GridY 12 -ToGridX 12 -ToGridY 13 -ProcessId 1 } | Should -Throw '*HomesKZ2 が起動していません*'
    }
}

Describe 'Get-HkzFoundation and Set-HkzFoundation (#105)' {
    It 'needs a value to set' {
        { Set-HkzFoundation -GridX 12.5 -GridY 12 -ProcessId 1 } | Should -Throw '*少なくとも 1 つ*' -ExceptionType ([System.ArgumentException])
    }

    It 'rejects values of a beam and of a slab together' {
        { Set-HkzFoundation -GridX 12.5 -GridY 12 -BeamWidth 180 -SlabAboveGround 50 -ProcessId 1 } | Should -Throw '*一緒に指定できません*' -ExceptionType ([System.ArgumentException])
    }

    It 'rejects -UseCalculated with <name>' -ForEach @(
        @{ name = 'TopRebar'; params = @{ TopRebar = '2-D13' } }
        @{ name = 'SlabRebarLongPitch'; params = @{ SlabRebarLongPitch = 200 } }
    ) {
        { Set-HkzFoundation -GridX 12.5 -GridY 12 -UseCalculated @params -ProcessId 1 } | Should -Throw "*-$name*" -ExceptionType ([System.ArgumentException])
    }

    It 'rejects the main bars <bars>' -ForEach @(
        @{ bars = @('D13') }
        @{ bars = @('0-D13') }
        @{ bars = @('21-D13') }
        @{ bars = @('2-D13', '2-D13', '2-D13') }
    ) {
        { Set-HkzFoundation -GridX 12.5 -GridY 12 -TopRebar $bars -ProcessId 1 } | Should -Throw -ErrorId 'ParameterArgumentValidationError*'
    }

    It 'takes values of one kind, then looks for HomesKZ2' {
        { Set-HkzFoundation -GridX 12.5 -GridY 12 -BeamWidth 180 -TopRebar 3-D16, 2-D13 -ProcessId 1 } | Should -Throw '*HomesKZ2 が起動していません*'
        { Set-HkzFoundation -GridX 12.7 -GridY 13.2 -SlabThickness 180 -SlabRebarShort D13 -ProcessId 1 } | Should -Throw '*HomesKZ2 が起動していません*'
        { Get-HkzFoundation -GridX 12.7 -GridY 13.2 -ProcessId 1 } | Should -Throw '*HomesKZ2 が起動していません*'
    }
}

Describe 'Merge-HkzFoundationSlab and Split-HkzFoundationSlab (#105)' {
    It 'rejects one point for the two slabs' {
        { Merge-HkzFoundationSlab -GridX 11.5 -GridY 13.5 -ToGridX 11.5 -ToGridY 13.5 -ProcessId 1 } | Should -Throw -ExceptionType ([System.ArgumentException])
    }

    It 'takes points off the grid, then looks for HomesKZ2' {
        { Merge-HkzFoundationSlab -GridX 11.3 -GridY 13.5 -ToGridX 14.5 -ToGridY 13.5 -ProcessId 1 } | Should -Throw '*HomesKZ2 が起動していません*'
        { Split-HkzFoundationSlab -GridX 11.3 -GridY 13.5 -ProcessId 1 } | Should -Throw '*HomesKZ2 が起動していません*'
    }
}

Describe 'Add-HkzAnchorBolt and Remove-HkzAnchorBolt (#105)' {
    It 'places a bolt <mm> mm to <to> of 12,10 at <at>' -ForEach @(
        @{ to = '上'; mm = 455; at = @(12, 9.5) }
        @{ to = '下'; mm = 910; at = @(12, 11) }
        @{ to = '左'; mm = 455; at = @(11.5, 10) }
        @{ to = '右'; mm = 0; at = @(12, 10) }
    ) {
        & $script:Module { param($d, $m) Get-HkzBoltPlace 12 10 $d $m } $to $mm | Should -Be $at
    }

    It 'rejects a point that is not whole or half' {
        { Add-HkzAnchorBolt -GridX 12.25 -GridY 12 -Direction 右 -Distance 200 -Kind M12 -ProcessId 1 } | Should -Throw -ExceptionType ([System.ArgumentException])
    }

    It 'refuses a drawing on which the beams cannot be told apart' {
        { & $script:Module { Assert-HkzBoltScale 17.2 } } | Should -Throw '*縮尺*' -ExceptionType ([System.ArgumentException])
        { & $script:Module { Assert-HkzBoltScale 34.4 } } | Should -Not -Throw
    }

    It 'rejects a direction without a distance' {
        { Remove-HkzAnchorBolt -GridX 12 -GridY 12 -Direction 右 -ProcessId 1 } | Should -Throw '*-Distance*' -ExceptionType ([System.ArgumentException])
    }

    It 'takes good arguments, then looks for HomesKZ2' {
        { Add-HkzAnchorBolt -GridX 12.5 -GridY 12 -Direction 右 -Distance 200 -Kind M12 -ProcessId 1 } | Should -Throw '*HomesKZ2 が起動していません*'
        { Remove-HkzAnchorBolt -GridX 12.22 -GridY 12 -ProcessId 1 } | Should -Throw '*HomesKZ2 が起動していません*'
    }
}

Describe 'Add-HkzBeam and Remove-HkzBeam (#79)' {
    It 'rejects the points <x1>,<y1> - <x2>,<y2>' -ForEach @(
        @{ x1 = 41.25; y1 = 28; x2 = 43; y2 = 28 }
        @{ x1 = 41; y1 = 28; x2 = 41; y2 = 28 }
    ) {
        { Add-HkzBeam -Plan 2階床 -GridX $x1 -GridY $y1 -ToGridX $x2 -ToGridY $y2 -ProcessId 1 } | Should -Throw -ExceptionType ([System.ArgumentException])
    }

    It 'takes half grid points, then looks for HomesKZ2' {
        { Add-HkzBeam -Plan 2階床 -GridX 41.5 -GridY 28 -ToGridX 41.5 -ToGridY 30.5 -ProcessId 1 } | Should -Throw '*HomesKZ2 が起動していません*'
        { Remove-HkzBeam -Plan 3階小屋 -GridX 41.5 -GridY 28 -ProcessId 1 } | Should -Throw '*HomesKZ2 が起動していません*'
    }

    It 'looks for the beam <x1>,<y1> - <x2>,<y2> at <at>' -ForEach @(
        @{ x1 = 45; y1 = 36; x2 = 45; y2 = 37; at = @(45, 36.25) }
        @{ x1 = 45; y1 = 36; x2 = 41; y2 = 36; at = @(44.75, 36) }
        @{ x1 = 1; y1 = 1; x2 = 1.5; y2 = 1; at = @(1.25, 1) }
    ) {
        & $script:Module { param($a, $b, $c, $d) Get-HkzBeamCheckPoint $a $b $c $d } $x1 $y1 $x2 $y2 | Should -Be $at
    }
}

Describe 'the image of a table without its last column' {
    It 'counts the pixels left of the column only' {
        $a = New-Object byte[] 32   # 4 x 2 pixels
        $b = New-Object byte[] 32
        $b[4] = 1; $b[12] = 1; $b[16] = 1   # (1, 0), (3, 0), (0, 1)
        [HomesKZ.Native]::ImageDiffLeft($a, $b, 4, 3) | Should -Be 2
        [HomesKZ.Native]::ImageDiffLeft($a, $null, 4, 3) | Should -Be -1
    }
}

Describe 'the check point of a slanted beam' {
    It 'is away from the grid lines on <x1>,<y1> - <x2>,<y2>' -ForEach @(
        @{ x1 = 44; y1 = 36; x2 = 45; y2 = 37 }
        @{ x1 = 41; y1 = 28; x2 = 45; y2 = 28.5 }
        @{ x1 = 45; y1 = 37; x2 = 44.5; y2 = 34 }
    ) {
        $at = & $script:Module { param($a, $b, $c, $d) Get-HkzBeamCheckPoint $a $b $c $d } $x1 $y1 $x2 $y2
        foreach ($v in $at) { [Math]::Abs($v * 2 - [Math]::Round($v * 2)) / 2 | Should -BeGreaterThan 0.205 }   # 7 px at 1/100
    }
}

Describe 'Get-HkzIfcBeam' {
    BeforeAll { $script:Beams = @(Get-HkzIfcBeam (Join-Path $PSScriptRoot 'fixtures\beams.ifc')) }

    It 'reads every beam' {
        $script:Beams.Count | Should -Be 2
    }

    It 'decodes the name and its part' {
        $script:Beams[0].Name | Should -Be '木梁:軒桁:1_1_0'
        $script:Beams[0].Part | Should -Be '軒桁'
        $script:Beams[1].Name | Should -Be 'B'
        $script:Beams[1].Part | Should -BeNullOrEmpty
    }

    It 'gives the ends as grid numbers (Y down)' {
        $script:Beams[0].StartX | Should -Be 41.558
        $script:Beams[0].StartY | Should -Be 28
        $script:Beams[0].EndX | Should -Be 44.121
        $script:Beams[1].EndY | Should -Be 25.437
    }

    It 'takes the vertical side of the section as the depth' {
        $script:Beams[0].Width | Should -Be 150
        $script:Beams[0].Depth | Should -Be 105
        $script:Beams[1].Width | Should -Be 105
        $script:Beams[1].Depth | Should -Be 150
    }

    It 'gives the top level from the center of the section' {
        $script:Beams[0].Top | Should -Be 3531.5
        $script:Beams[1].Top | Should -Be 3554
        $script:Beams[1].Bottom | Should -Be 3404
    }

    It 'scales a file in metres, also with white space before its header' {
        $f = Join-Path $TestDrive 'm.ifc'
        $text = [System.IO.File]::ReadAllText((Join-Path $PSScriptRoot 'fixtures\beams.ifc')).Replace('.MILLI.', '$')
        [System.IO.File]::WriteAllText($f, "`r`n" + $text)
        $m = @(Get-HkzIfcBeam $f)
        $m.Count | Should -Be 2
        $m[0].Length | Should -Be ($script:Beams[0].Length * 1000)
    }

    It 'reads the beams of scripts/New-HkzTestIfc.ps1 (a section along the beam)' {
        $b = @(Get-HkzIfcBeam (Join-Path $PSScriptRoot 'fixtures\many3.ifc'))
        $b.Count | Should -Be 27
        @($b | ForEach-Object Width | Sort-Object -Unique) | Should -Be 120
        @($b | ForEach-Object Depth | Sort-Object -Unique) | Should -Be 240
        @($b | ForEach-Object Top | Sort-Object -Unique) | Should -Be @(3200, 5950, 8700)
    }

    It 'reads the foundation beams of scripts/New-HkzTestIfc.ps1 -Foundation as sections along the beam (#105)' {
        $f = Join-Path $TestDrive 'foundation.ifc'
        & (Join-Path $PSScriptRoot '..\..\scripts\New-HkzTestIfc.ps1') -Path $f -SpanX (@(910) * 6) -SpanY (@(910) * 6) -Foundation
        # The footings are read as beams: IfcFooting has one attribute more (PredefinedType).
        $text = [System.IO.File]::ReadAllText($f) -replace "IFCFOOTING\((.*),\.STRIP_FOOTING\.\)", 'IFCBEAM($1)'
        [System.IO.File]::WriteAllText($f, $text)
        $b = @(Get-HkzIfcBeam $f)
        $b.Count | Should -Be 6
        @($b | ForEach-Object Top | Sort-Object -Unique) | Should -Be 400
        $mid = @($b | Where-Object { $_.Name -eq 'Foundation Mid' })[0]
        @($mid.Width, $mid.Depth, $mid.Length) | Should -Be @(180, 650, 5460)
        $slant = @($b | Where-Object { $_.Name -eq 'Foundation Slant' })[0]
        @($slant.Width, $slant.Depth) | Should -Be @(150, 550)
        [Math]::Abs($slant.Length - 910 * [Math]::Sqrt(2)) | Should -BeLessThan 0.1
    }

    It 'rejects a file that is not IFC' {
        $f = Join-Path $TestDrive 'x.ifc'
        Set-Content -LiteralPath $f -Value 'x'
        { Get-HkzIfcBeam $f } | Should -Throw -ExceptionType ([System.ArgumentException])
    }

    It 'parses strings with quotes and typed values' {
        $v = & $script:Module { ConvertFrom-HkzStepArgument "'it''s; a',#1,(1.,2.),`$,.T.,IFCLABEL('x')" }
        $v[0] | Should -Be "it's; a"
        $v[1] | Should -Be '#1'
        $v[2] | Should -Be @(1, 2)
        $v[3] | Should -BeNullOrEmpty
        $v[4] | Should -Be '.T.'
        $v[5] | Should -Be 'x'
    }
}

Describe 'the help of the commands (#58, #98)' {
    It 'is complete and in Japanese: <name>' -ForEach @(
        (Import-PowerShellDataFile (Join-Path $PSScriptRoot '..\HomesKZ.psd1')).FunctionsToExport | ForEach-Object { @{ name = $_ } }
    ) {
        $japanese = '[\u3040-\u30ff\u4e00-\u9fff]'
        $help = Get-Help $name -Full
        $help.Synopsis | Should -Match $japanese
        ($help.description | Out-String) | Should -Match $japanese
        ($help.returnValues | Out-String).Trim() | Should -Not -BeNullOrEmpty
        $examples = @($help.examples.example)
        $examples.Count | Should -BeGreaterThan 0
        foreach ($e in $examples) { $e.code | Should -Match ([regex]::Escape($name)) }
        # -WhatIf and -Confirm are explained by PowerShell.
        $common = @([System.Management.Automation.Cmdlet]::CommonParameters) + 'WhatIf', 'Confirm'
        foreach ($p in @((Get-Command $name).Parameters.Keys | Where-Object { $common -notcontains $_ })) {
            $text = (Get-Help $name -Parameter $p).description | Out-String
            $text | Should -Match $japanese -Because "-$p is described"
        }
    }

    It 'gives examples that parse and use parameters that exist: <name>' -ForEach @(
        (Import-PowerShellDataFile (Join-Path $PSScriptRoot '..\HomesKZ.psd1')).FunctionsToExport | ForEach-Object { @{ name = $_ } }
    ) {
        foreach ($e in @((Get-Help $name -Full).examples.example)) {
            $errors = $null
            $ast = [System.Management.Automation.Language.Parser]::ParseInput($e.code, [ref]$null, [ref]$errors)
            $errors | Should -BeNullOrEmpty -Because $e.code
            foreach ($c in $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] -and $n.GetCommandName() -ceq $name }, $true)) {
                foreach ($p in @($c.CommandElements | Where-Object { $_ -is [System.Management.Automation.Language.CommandParameterAst] })) {
                    (Get-Command $name).Parameters.Keys | Should -Contain $p.ParameterName -Because $e.code
                }
            }
        }
    }
}

Describe 'the messages of the errors (#98)' {
    It 'puts a Japanese sentence before the detail of a screen that is not as expected' {
        (& $script:Module { New-HkzScreenError 'expected 1 button' }).Message | Should -BeLike 'HomesKZ2 の画面を操作できませんでした。*expected 1 button*'
    }

    # In "$nameが", PowerShell takes が as a part of the name: write "$name が" or "${name}が".
    It 'takes no Japanese character into the name of a variable' {
        $file = Join-Path $PSScriptRoot '..\HomesKZ.psm1'
        $ast = [System.Management.Automation.Language.Parser]::ParseFile((Resolve-Path $file).ProviderPath, [ref]$null, [ref]$null)
        $bad = foreach ($v in $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.VariableExpressionAst] -and $n.VariablePath.UserPath -match '[^\x00-\x7f]' }, $true)) { "$($v.Extent.StartLineNumber): $($v.Extent.Text)" }
        $bad | Should -BeNullOrEmpty
    }

    It 'has Japanese in every error and warning, but the details of New-HkzScreenError' {
        $file = Join-Path $PSScriptRoot '..\HomesKZ.psm1'
        $ast = [System.Management.Automation.Language.Parser]::ParseFile((Resolve-Path $file).ProviderPath, [ref]$null, [ref]$null)
        $bad = foreach ($c in $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] -and @('New-HkzError', 'Write-Warning', 'New-Object') -ccontains $n.GetCommandName() }, $true)) {
            if ($c.GetCommandName() -ceq 'New-Object' -and $c.Extent.Text -cnotmatch 'New-Object System\.\w*Exception') { continue }
            $text = $c.Extent.Text
            # Text made elsewhere: passed on as it is.
            if ($text -cnotmatch '[a-z]{3,} [a-z]{2,}') { continue }
            if ($text -notmatch '[\u3040-\u30ff\u4e00-\u9fff]') { "$($c.Extent.StartLineNumber): $text" }
        }
        $bad | Should -BeNullOrEmpty
    }
}
