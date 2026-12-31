<#
.SYNOPSIS
Runs every command of the HomesKZ module once against a real HomesKZ2 (manual check on the VM).

.DESCRIPTION
For the Windows machine where HomesKZ2 is installed and licensed, run in the
logged-on desktop session with Windows PowerShell 5.1. CI cannot run it.

   1. Open-HkzProject  -Project (a copy of a project of yours)
      Get-HkzGridLine; with -Brace, Set-HkzBrace ダブル there and Undo-HkzEdit; with
      -Wall, Remove-HkzBearingWall there and Undo-HkzEdit (the drawing is as before); with
      -Beam, Get-HkzBeam there, Set-HkzBeamLevel -100 and +100, each undone, and
      Get-HkzBeam again (the same); with -NewBeam, Add-HkzBeam there, Remove-HkzBeam, and
      Undo-HkzEdit of both
   2. Set-HkzClearHeight -Storey1 2800, Invoke-HkzCalc, Export-HkzReport (壁量計算) into -OutDir
   3. Invoke-HkzCalc, Export-HkzReport -Calculation 偏心率, 四分割法 and both, then 柱小径
      (with -PaperAuto, also -PlanScale 1/100 and then 自動)
      Export-HkzPermitReport: as it is, Set-HkzDesignerInfo, then with -Include (3 reports) into a
      Japanese file name (full-width space and brackets, #28)
      Invoke-HkzBeamCalc, Export-HkzBeamReport (計算結果一覧表, then 計算書: about 5 min)
      Invoke-HkzAllowableStressCalc, Export-HkzAllowableStressReport (about 6 min)
   4. Export-HkzIfc into -OutDir
   5. Save-HkzProject: over the project, then as hkz-e2e-save.HK5 in its
      folder (the copy is replaced and left there)
   6. Import-HkzIfc box.ifc (a self-made IFC2x3 of HomesKZ/tests/fixtures)
   7. Close-HkzProject without -DiscardChanges must refuse (the IFC data is not saved)
      then the inputs of 許容応力度計算: Set-HkzLoadSetting, Set-HkzExternalForce,
      Set-HkzExternalForce -TerrainCategory, Set-HkzSiteCondition, Set-HkzRoofSetting (with the
      pitch), Invoke-HkzAutoInput 屋根, Invoke-HkzAutoInput 構造区画 and 基礎伏図, Set-HkzFoundationSpec
      (with qa and the slab, then the sizes); Invoke-HkzAllowableStressCalc must report the input errors left
   8. Import-HkzIfc box2.ifc -Storeys 2, box3.ifc -Storeys 3, many3.ifc -Storeys 3
      (its entity table scrolls), each discarding the data before
      then a self-made IFC of 910 mm grids: Add-HkzRoof, Add-HkzParapet (two heights; one over
      another is refused), Remove-HkzParapet and Undo-HkzEdit; and 基礎伏図 one by one (#105):
      foundation beams, their sizes and reinforcement, slabs merged and split, anchor bolts
   9. Close-HkzProject -DiscardChanges
  10. With -Project3 (a copy of a 3-storey project): Open-HkzProject; the
      calculations of 建築基準法 and 住宅性能表示 and 確認申請 must be refused (HomesKZ2 has
      none for 3 storeys); 許容応力度計算 and its report, Export-HkzIfc and Get-HkzIfcBeam,
      Set-HkzClearHeight -Storey3; then, after closing and opening it again, many3.ifc with -Beams and
      without -Storeys, Set-HkzLoadSetting, and its beams at every level in the IFC exported;
      Close-HkzProject -DiscardChanges

HomesKZ2 must not be running when it starts. Prints one line per step and
exits 1 if a step failed. Do not commit the PDF and IFC it writes (CONTRIBUTING.md).
HomesKZ2 opens each PDF in the default PDF viewer: close those windows yourself.

.EXAMPLE
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\e2e-vm.ps1 -Project C:\work\sample.HK5
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\e2e-vm.ps1 -Project C:\work\sample.HK5 -Brace 1,41.5,28 -Wall 1,43,30.5,上 -Beam 2階床,41.5,28
#>
param(
    [Parameter(Mandatory = $true)]
    [string]$Project,
    [string]$OutDir = (Join-Path ([System.IO.Path]::GetTempPath()) 'hkz-e2e'),
    # A single brace of the project: 'storey,gridX,gridY' such as '1,41.5,28'
    # (grid numbers, Get-HkzGridLine; a point away from its ends).
    [string]$Brace,
    # A bearing wall of the project: 'storey,gridX,gridY[,face]' such as '1,41.5,28,上' (face for a board).
    [string]$Wall,
    # A beam of the project: 'plan,gridX,gridY' such as '2階床,41.5,28' (plan 2階小屋, 2階床 or 1階床).
    [string]$Beam,
    # Where a beam can be added: 'plan,fromX,fromY,toX,toY' such as '2階床,45,36,45,37' (no beam there).
    [string]$NewBeam,
    # The paper of 柱小径 (#8): -PlanScale 1/100, then 自動. HomesKZ2 keeps the paper
    # of a PDF for every project (C:\HomesKZ\Def2): only when the plan scale is 自動 there.
    [switch]$PaperAuto,
    # A copy of a 3-storey project, for the steps of 3 storeys (10 above).
    [string]$Project3
)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
Import-Module (Join-Path $root 'HomesKZ\HomesKZ.psd1') -Force
if (Get-Process -Name HomesKZ2 -ErrorAction SilentlyContinue) { throw 'HomesKZ2 is running: close it first.' }
$null = New-Item -ItemType Directory -Force -Path $OutDir

$script:failed = 0
function Invoke-Step([string]$Name, [scriptblock]$Body) {
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    try {
        $r = & $Body
        Write-Information -InformationAction Continue ('ok    {0} ({1:N0} s) {2}' -f $Name, $sw.Elapsed.TotalSeconds, (($r | Out-String) -replace '\s+', ' ').Trim())
        return $true
    } catch {
        $script:failed++
        Write-Information -InformationAction Continue ('FAIL  {0} ({1:N0} s) {2}' -f $Name, $sw.Elapsed.TotalSeconds, $_.Exception.Message)
        return $false
    }
}

$opened = Invoke-Step 'Open-HkzProject' { Open-HkzProject -Path $Project }
if ($opened) {
    $fixture = { param($Name) Join-Path $root "HomesKZ\tests\fixtures\$Name" }
    $null = Invoke-Step 'Get-HkzGridLine' { $g = @(Get-HkzGridLine); if ($g.Count -eq 0) { throw 'no grid lines' }; $g | Select-Object -First 2 }
    # An edit that failed after it changed the drawing is undone too (best
    # effort: with nothing to undo, 「元に戻す」 is disabled), so the later steps
    # run on the project as it was.
    $place = {
        param([string]$Text)
        $p = $Text -split ','
        $h = @{ Storey = [int]$p[0]; GridX = [double]::Parse($p[1], [Globalization.CultureInfo]::InvariantCulture); GridY = [double]::Parse($p[2], [Globalization.CultureInfo]::InvariantCulture) }
        if ($p.Count -gt 3) { $h['Face'] = $p[3] }
        $h
    }
    $undoAfterFailure = { try { $null = Undo-HkzEdit; Write-Information -InformationAction Continue '      (undone after the failure)' } catch { Write-Verbose "nothing undone: $_" } }
    if ($Brace) {
        $braced = Invoke-Step 'Set-HkzBrace' { $b = & $place $Brace; Set-HkzBrace @b -Type ダブル }
        if ($braced) { $null = Invoke-Step 'Undo-HkzEdit (brace)' { Undo-HkzEdit } } else { & $undoAfterFailure }
    }
    if ($Wall) {
        $removed = Invoke-Step 'Remove-HkzBearingWall' { $w = & $place $Wall; Remove-HkzBearingWall @w }
        if ($removed) { $null = Invoke-Step 'Undo-HkzEdit (wall)' { Undo-HkzEdit } } else { & $undoAfterFailure }
    }
    if ($Beam) {
        $p = $Beam -split ','
        $at = @{ Plan = $p[0]; GridX = [double]::Parse($p[1], [Globalization.CultureInfo]::InvariantCulture); GridY = [double]::Parse($p[2], [Globalization.CultureInfo]::InvariantCulture) }
        $script:beamBefore = $null
        $null = Invoke-Step 'Get-HkzBeam' { $script:beamBefore = Get-HkzBeam @at; $script:beamBefore }
        foreach ($o in @(-100, 100)) {
            $moved = Invoke-Step "Set-HkzBeamLevel $o" { Set-HkzBeamLevel @at -Offset $o }
            if ($moved) { $null = Invoke-Step "Undo-HkzEdit (beam $o)" { Undo-HkzEdit } } else { & $undoAfterFailure }
        }
        $null = Invoke-Step 'Get-HkzBeam (after)' {
            $b = Get-HkzBeam @at
            # The edit resets 梁せい計算 (undo does not bring it back): AutoDepth and Depth are left out.
            $same = { param($x) $x | Select-Object -Property * -ExcludeProperty AutoDepth, Depth | ConvertTo-Json -Compress }
            if ($script:beamBefore -and ((& $same $b) -cne (& $same $script:beamBefore))) { throw "the beam reads otherwise: $(& $same $b)" }
            $b
        }
    }
    if ($NewBeam) {
        $p = $NewBeam -split ','
        $n = @($p[1..4] | ForEach-Object { [double]::Parse($_, [Globalization.CultureInfo]::InvariantCulture) })
        $added = Invoke-Step 'Add-HkzBeam' { Add-HkzBeam -Plan $p[0] -GridX $n[0] -GridY $n[1] -ToGridX $n[2] -ToGridY $n[3] }
        if ($added) {
            # A quarter of the beam from its start: not where another crosses its middle.
            $gone = Invoke-Step 'Remove-HkzBeam' { Remove-HkzBeam -Plan $p[0] -GridX ($n[0] + ($n[2] - $n[0]) / 4) -GridY ($n[1] + ($n[3] - $n[1]) / 4) }
            if ($gone) { $null = Invoke-Step 'Undo-HkzEdit (beam removed)' { Undo-HkzEdit } }
            $null = Invoke-Step 'Undo-HkzEdit (beam added)' { Undo-HkzEdit }
        } else { & $undoAfterFailure }
    }
    $null = Invoke-Step 'Set-HkzClearHeight' { Set-HkzClearHeight -Storey1 2800 }
    $null = Invoke-Step 'Invoke-HkzCalc' { Invoke-HkzCalc }
    $null = Invoke-Step 'Export-HkzReport' { Export-HkzReport -Path (Join-Path $OutDir 'report.pdf') -Force }
    $null = Invoke-Step 'Invoke-HkzCalc 偏心率' { Invoke-HkzCalc -Calculation 偏心率 }
    $null = Invoke-Step 'Export-HkzReport 偏心率' { Export-HkzReport -Calculation 偏心率 -Path (Join-Path $OutDir 'eccentricity.pdf') -Force }
    $null = Invoke-Step 'Invoke-HkzCalc 四分割法' { Invoke-HkzCalc -Calculation 四分割法 }
    $null = Invoke-Step 'Export-HkzReport 偏心率・四分割法' { Invoke-HkzCalc -Calculation 偏心率・四分割法; Export-HkzReport -Calculation 偏心率・四分割法 -Path (Join-Path $OutDir 'wall-layout.pdf') -Force }
    $null = Invoke-Step 'Invoke-HkzCalc 柱小径' { Invoke-HkzCalc -Calculation 柱小径 }
    $null = Invoke-Step 'Export-HkzReport 柱小径' { Export-HkzReport -Calculation 柱小径 -Path (Join-Path $OutDir 'column.pdf') -Force }
    if ($PaperAuto) {
        # Paper (#8): HomesKZ2 keeps what a PDF was written with, so 自動 (as it was) is given back after.
        $null = Invoke-Step 'Export-HkzReport -PlanScale 1/100' { Export-HkzReport -Calculation 柱小径 -PlanScale 1/100 -Path (Join-Path $OutDir 'column-100.pdf') -Force }
        $null = Invoke-Step 'Export-HkzReport -PlanScale 自動' { Export-HkzReport -Calculation 柱小径 -PlanScale 自動 -Path (Join-Path $OutDir 'column-auto.pdf') -Force }
    }
    $null = Invoke-Step 'Invoke-HkzCalc 接合部' { Invoke-HkzCalc -Calculation 接合部 }
    $null = Invoke-Step 'Export-HkzReport 接合部' { Export-HkzReport -Calculation 接合部 -Path (Join-Path $OutDir 'joint.pdf') -Force }
    # 住宅性能表示 (#7): 壁量計算・壁の配置・床倍率・接合部; then back to the same
    # names of 建築基準法 (the screens are told by the tab).
    foreach ($c in @('性能表示壁量計算', '性能表示偏心率・四分割法', '床倍率', '性能表示接合部')) {
        $null = Invoke-Step "Invoke-HkzCalc $c" { Invoke-HkzCalc -Calculation $c }
        $null = Invoke-Step "Export-HkzReport $c" { Export-HkzReport -Calculation $c -Path (Join-Path $OutDir "performance-$c.pdf") -Force }
    }
    $null = Invoke-Step 'Invoke-HkzCalc 接合部 (after 性能表示)' { $r = Invoke-HkzCalc -Calculation 接合部; if (-not $r.Calculation.StartsWith('建築基準法')) { throw "judged $($r.Calculation)" }; $r }
    # 耐震等級 before 梁せい・許容応力度計算: after them its report stops on the input of
    # 基礎 of the sample (「基礎の入力に不備があるため、計算書を出力できません。」), and
    # entering it resets 許容応力度計算, which the steps below calculate again.
    $null = Invoke-Step 'Invoke-HkzCalc 耐震等級' { Invoke-HkzCalc -Calculation 耐震等級 }
    $null = Invoke-Step 'Export-HkzReport 耐震等級' { Export-HkzReport -Calculation 耐震等級 -Path (Join-Path $OutDir 'seismic.pdf') -Force -TimeoutSeconds 600 }
    # From 耐震等級 to 建築基準法 (through the menu screen; was NotImplementedException).
    $null = Invoke-Step 'Invoke-HkzCalc 壁量計算 (after 耐震等級)' { Invoke-HkzCalc }
    $null = Invoke-Step 'Export-HkzPermitReport' { Export-HkzPermitReport -Path (Join-Path $OutDir 'permit.pdf') -Force }
    $null = Invoke-Step 'Set-HkzDesignerInfo' { Set-HkzDesignerInfo -Line1 'e2e 設計事務所　一級建築士事務所' -Line2 '一級建築士 e2e' -PostalCode '000-0000' -Address 'e2e' -Phone '00-0000-0000' -Url 'example.com' }
    $null = Invoke-Step 'Export-HkzPermitReport -Include' { Export-HkzPermitReport -Path (Join-Path $OutDir '確認申請　計算書（e2e）.pdf') -Include '壁量計算表 兼 耐力壁図', '柱頭柱脚金物算定', '柱の小径' -Force }
    # 梁せい計算 resets the results of 基礎 and 許容応力度計算: it comes first.
    $null = Invoke-Step 'Invoke-HkzBeamCalc' { Invoke-HkzBeamCalc }
    $null = Invoke-Step 'Export-HkzBeamReport 計算結果一覧表' { Export-HkzBeamReport -Report 計算結果一覧表 -Path (Join-Path $OutDir 'beam-list.pdf') -Force }
    $null = Invoke-Step 'Export-HkzBeamReport' { Export-HkzBeamReport -Path (Join-Path $OutDir 'beam.pdf') -Force }
    $null = Invoke-Step 'Invoke-HkzAllowableStressCalc' { Invoke-HkzAllowableStressCalc }
    $null = Invoke-Step 'Export-HkzAllowableStressReport' { Export-HkzAllowableStressReport -Path (Join-Path $OutDir 'stress.pdf') -Force }
    $null = Invoke-Step 'Export-HkzIfc' { Export-HkzIfc -Path (Join-Path $OutDir 'model.ifc') -Force }
    $null = Invoke-Step 'Save-HkzProject' { Save-HkzProject }
    $null = Invoke-Step 'Save-HkzProject -Path' { Save-HkzProject -Path (Join-Path (Split-Path -Parent $Project) 'hkz-e2e-save.HK5') -Force }
    # Another folder (#10): HomesKZ2 keeps it as its data folder afterwards.
    $null = Invoke-Step 'Save-HkzProject -Path (another folder)' {
        # Next to the project (the folder tree cannot reach translated or hidden folders such as %TEMP%).
        $sub = Join-Path (Split-Path -Parent $Project) 'hkz-e2e-saved'
        $null = New-Item -ItemType Directory -Force -Path $sub
        try {
            $r = Save-HkzProject -Path (Join-Path $sub 'hkz-e2e-save.HK5') -Force
            if (-not (Test-Path -LiteralPath $r.Path)) { throw "no file: $($r.Path)" }
            $r
        } finally {
            # The data folder back to the project's (HomesKZ2 keeps the last one).
            $null = Save-HkzProject -Path (Join-Path (Split-Path -Parent $Project) 'hkz-e2e-save.HK5') -Force
        }
    }
    $imported = Invoke-Step 'Import-HkzIfc' { Import-HkzIfc -Path (& $fixture 'box.ifc') }
    if ($imported) {
        # The data read from the IFC is not saved: without -DiscardChanges, HomesKZ2 must stay open.
        $null = Invoke-Step 'Close-HkzProject keeps unsaved data' {
            try { $null = Close-HkzProject; throw 'HomesKZ2 was closed although the data was not saved' }
            catch { if ($_.Exception.Message -notlike '*を保存しますか？*') { throw } }
            Start-Sleep -Seconds 2
            if (-not (Get-Process -Name HomesKZ2 -ErrorAction SilentlyContinue)) { throw 'HomesKZ2 exited' }
            'still open'
        }
    }
    if ($imported) {
        # The inputs of 許容応力度計算 on the data read from box.ifc (#21).
        $null = Invoke-Step 'Set-HkzLoadSetting' {
            Set-HkzLoadSetting -DeadLoadPattern @{
                '屋根' = '屋根（瓦）'; '軒天' = '軒天（ケイカル板）'; '天井' = '天井(石膏ボード）'; '外壁' = '外壁（窯業系サイディング）'
                '床' = '床（畳・フローリング）'; '間仕切壁' = '間仕切壁(石膏ボード）'
            }
        }
        $null = Invoke-Step 'Set-HkzExternalForce' { Set-HkzExternalForce -AverageHeight 3.5 }
        # The terrain category (#64): Ⅱ, then back to Ⅲ (that of new data).
        $null = Invoke-Step 'Set-HkzExternalForce -TerrainCategory' { Set-HkzExternalForce -TerrainCategory 2; Set-HkzExternalForce -TerrainCategory 3 }
        $null = Invoke-Step 'Set-HkzSiteCondition' { Set-HkzSiteCondition -SeismicZone 0.9 -WindSpeed 34 -SnowDepth 40 }
        $null = Invoke-Step 'Set-HkzSiteCondition -SeismicZone (任意入力)' { Set-HkzSiteCondition -SeismicZone 1.2 }
        # The same pitch in 屋根関連設定 as the roof of the CAD input (#67, survey 39: 寄棟 4.0 寸 in
        # new data), before the roof: with it, 屋根関連設定 needs 屋根面ピーク風力係数 (survey 40).
        $null = Invoke-Step 'Set-HkzRoofSetting' { Set-HkzRoofSetting -RoofingSpec 'e2e' -UpliftCapacity 2000 -Pitch 4 }
        $null = Invoke-Step 'Invoke-HkzAutoInput 屋根' { Invoke-HkzAutoInput 屋根 }
        # 屋根面ピーク風力係数 (#84) can be chosen now that there is a roof.
        $null = Invoke-Step 'Set-HkzRoofSetting -VergeEnd -VergeTop' { Set-HkzRoofSetting -VergeEnd 存在しない -VergeTop 存在しない }
        $null = Invoke-Step 'Set-HkzBeamMinDepth' { Set-HkzBeamMinDepth -MinDepth @{ '軒桁' = 120; '胴差' = 120 } }
        $null = Invoke-Step 'Invoke-HkzAutoInput 構造区画' { Invoke-HkzAutoInput 構造区画 }
        $null = Invoke-Step 'Invoke-HkzAutoInput 基礎伏図' { Invoke-HkzAutoInput 基礎伏図 }
        $null = Invoke-Step 'Set-HkzFoundationSpec' { Set-HkzFoundationSpec -ShearRebarTie フックあり -BearingCapacity 50 -SlabRebarShort D16 -SlabRebarShortPitch 200 -SlabRebarLong D13 -SlabRebarLongPitch 150 }
        # The sizes (#71): the cautions of 基礎梁の地上高さ and the covers, and the slab of input error 127 (survey 38).
        $null = Invoke-Step 'Set-HkzFoundationSpec sizes' { Set-HkzFoundationSpec -AboveGroundHeight 400 -SlabThickness 250 -SlabAboveGround 50 -EmbedmentDepth 300 -CoverAboveGround 50 -CoverInGround 70 }
        # Input errors are left (耐力壁 and others, docs/survey-results.md 13): the command must say so.
        $null = Invoke-Step 'Invoke-HkzAllowableStressCalc reports input errors' {
            try { $null = Invoke-HkzAllowableStressCalc; throw 'calculated although input errors were expected' }
            catch {
                if ($_.Exception.Message -notlike '*不備（【不備】）が*') { throw }
                # The items are read from the table (#21): the first error of box.ifc is 番号 1.
                if ($_.Exception.Message -notmatch '(?m)^\s+1 ') { throw "no items in: $($_.Exception.Message)" }
                $_.Exception.Message
            }
        }
    }
    $null = Invoke-Step 'Import-HkzIfc 2 storeys' { Import-HkzIfc -Path (& $fixture 'box2.ifc') -Storeys 2 -DiscardChanges }
    $null = Invoke-Step 'Import-HkzIfc 3 storeys' { Import-HkzIfc -Path (& $fixture 'box3.ifc') -Storeys 3 -DiscardChanges }
    $null = Invoke-Step 'Import-HkzIfc 3 storeys, many rows' { Import-HkzIfc -Path (& $fixture 'many3.ifc') -Storeys 3 -DiscardChanges -TimeoutSeconds 600 }
    # A roof and parapets by hand (#67), on a self-made IFC without a roof whose grid is 910 mm (numbers 10 to 16).
    $grid910 = Invoke-Step 'Import-HkzIfc 910 mm grid' {
        $ifc = Join-Path $OutDir 'grid910.ifc'
        & (Join-Path $PSScriptRoot 'New-HkzTestIfc.ps1') -Path $ifc -Storeys 2 -SpanX (@(910) * 6) -SpanY (@(910) * 6)
        Import-HkzIfc -Path $ifc -Storeys 2 -DiscardChanges
    }
    if ($grid910) {
        $null = Invoke-Step 'Add-HkzRoof' { Add-HkzRoof -Storey 2 -GridX 10 -GridY 10 -ToGridX 16 -ToGridY 16 }
        $null = Invoke-Step 'Add-HkzParapet' { Add-HkzParapet -Storey 2 -GridX 10 -GridY 16 -ToGridX 16 -ToGridY 16 -Height 1150; Add-HkzParapet -Storey 2 -GridX 12 -GridY 12 -ToGridX 14 -ToGridY 12 -Height 2700 }
        $null = Invoke-Step 'Add-HkzParapet over another is refused' {
            try { $null = Add-HkzParapet -Storey 2 -GridX 10 -GridY 16 -ToGridX 16 -ToGridY 16 -Height 500; throw 'it was added' }
            catch { if ($_.Exception.Message -notlike '*重ねて入力できません*') { throw }; $_.Exception.Message }
        }
        $null = Invoke-Step 'Remove-HkzParapet' { Remove-HkzParapet -Storey 2 -GridX 13 -GridY 12 }
        $null = Invoke-Step 'Undo-HkzEdit (parapet removed)' { Undo-HkzEdit }
        # 基礎伏図 one by one (#105): four sides, one across the middle, a slanted one.
        $null = Invoke-Step 'Add-HkzFoundationBeam' {
            foreach ($s in @(@(10, 10, 16, 10), @(16, 10, 16, 16), @(16, 16, 10, 16), @(10, 16, 10, 10), @(13, 10, 13, 16), @(11, 16, 10, 15))) {
                Add-HkzFoundationBeam -GridX $s[0] -GridY $s[1] -ToGridX $s[2] -ToGridY $s[3]
            }
        }
        $refused = {
            param([string]$Like, [scriptblock]$Body)
            try { $null = & $Body } catch { if ($_.Exception.Message -notlike $Like) { throw }; return $_.Exception.Message }
            throw 'it was done'
        }
        $null = Invoke-Step 'Add-HkzFoundationBeam over another is refused' { & $refused '*図が変わりませんでした*' { Add-HkzFoundationBeam -GridX 13 -GridY 10 -ToGridX 13 -ToGridY 16 } }
        $null = Invoke-Step 'Remove-HkzFoundationBeam' { Remove-HkzFoundationBeam -GridX 13 -GridY 12 -ToGridX 13 -ToGridY 13 }
        $null = Invoke-Step 'Undo-HkzEdit (foundation beam removed)' { Undo-HkzEdit }
        $null = Invoke-Step 'Get-HkzFoundation' {
            $r = @((Get-HkzFoundation -GridX 13 -GridY 12.5), (Get-HkzFoundation -GridX 14.5 -GridY 12.5))
            if ($r[0].Kind -cne '基礎梁' -or $r[1].Kind -cne '底盤') { throw "read as $($r[0].Kind) and $($r[1].Kind)" }
            $r
        }
        $null = Invoke-Step 'Set-HkzFoundation (beam)' { Set-HkzFoundation -GridX 13 -GridY 12.5 -BeamWidth 180 -AboveGroundHeight 350 -TopRebar 3-D16, 2-D13 -BottomRebar 2-D16 -ShearRebar D13 -ShearRebarPitch 200 }
        $null = Invoke-Step 'Set-HkzFoundation (beam, one row)' { Set-HkzFoundation -GridX 13 -GridY 12.5 -TopRebar 2-D16 }
        $null = Invoke-Step 'Set-HkzFoundation (slab)' { Set-HkzFoundation -GridX 14.5 -GridY 12.5 -SlabThickness 180 -SlabRebarShort D16 -SlabRebarShortPitch 150 -SlabRebarLongPitch 200 }
        $null = Invoke-Step 'Set-HkzFoundation of a slab on a beam is refused' { & $refused '*は基礎梁なので*' { Set-HkzFoundation -GridX 13 -GridY 12.5 -SlabAboveGround 60 } }
        $null = Invoke-Step 'Merge-HkzFoundationSlab' { Merge-HkzFoundationSlab -GridX 11.5 -GridY 12.5 -ToGridX 14.5 -ToGridY 12.5 }
        $null = Invoke-Step 'Split-HkzFoundationSlab' { Split-HkzFoundationSlab -GridX 11.5 -GridY 12.5 }
        $null = Invoke-Step 'Split-HkzFoundationSlab again is refused' { & $refused '*合成した底盤の区画がありません*' { Split-HkzFoundationSlab -GridX 11.5 -GridY 12.5 } }
        foreach ($d in '上', '下', '左', '右') {
            # From a point on the beam that runs that way.
            $at = if ($d -ceq '上' -or $d -ceq '下') { @{ GridX = 13; GridY = 12 } } else { @{ GridX = 12; GridY = 10 } }
            $null = Invoke-Step "Add-HkzAnchorBolt $d" { Add-HkzAnchorBolt @at -Direction $d -Distance 200 -Kind M12 }
        }
        $null = Invoke-Step 'Add-HkzAnchorBolt off a beam is refused' { & $refused '*基礎梁が無いと思われます*' { Add-HkzAnchorBolt -GridX 13 -GridY 12 -Direction 右 -Distance 200 -Kind M16 } }
        $null = Invoke-Step 'Remove-HkzAnchorBolt' { Remove-HkzAnchorBolt -GridX 12 -GridY 10 -Direction 右 -Distance 200 }
        $null = Invoke-Step 'Remove-HkzAnchorBolt again is refused' { & $refused '*アンカーボルトがありません*' { Remove-HkzAnchorBolt -GridX 12 -GridY 10 -Direction 右 -Distance 200 } }
        $null = Invoke-Step 'Undo-HkzEdit (anchor bolt removed)' { Undo-HkzEdit }
    }
    # Into the plan of the open (3-storey) data, which becomes 1 storey (#3).
    $null = Invoke-Step 'Import-HkzIfc -IntoCurrentPlan' { Import-HkzIfc -Path (& $fixture 'box.ifc') -IntoCurrentPlan }
}
# Closing is checked even when a step failed, so that HomesKZ2 is not left running.
if (Get-Process -Name HomesKZ2 -ErrorAction SilentlyContinue) {
    $null = Invoke-Step 'Close-HkzProject' { Close-HkzProject -DiscardChanges }
}
# HomesKZ2 can still be listed for a moment after Close-HkzProject.
if ($Project3) {
    $until = [DateTime]::UtcNow.AddSeconds(30)
    while ((Get-Process -Name HomesKZ2 -ErrorAction SilentlyContinue) -and [DateTime]::UtcNow -lt $until) { Start-Sleep -Milliseconds 500 }
}
if ($Project3 -and -not (Get-Process -Name HomesKZ2 -ErrorAction SilentlyContinue)) {
    $opened = Invoke-Step 'Open-HkzProject (3 storeys)' { Open-HkzProject -Path $Project3 }
    if ($opened) {
        # HomesKZ2 has no 建築基準法, 住宅性能表示 nor 確認申請 for 3 storeys: it says so (docs/survey-results.md 44).
        $refused = {
            param([scriptblock]$Body)
            try { $null = & $Body } catch { if ($_.Exception.Message -like '*3階建て建物では*') { return 'refused by HomesKZ2' }; throw }
            throw 'done although HomesKZ2 has none for 3 storeys'
        }
        foreach ($c in '壁量計算', '性能表示壁量計算') { $null = Invoke-Step "3 storeys: Invoke-HkzCalc $c is refused" { & $refused { Invoke-HkzCalc -Calculation $c } } }
        $null = Invoke-Step '3 storeys: Export-HkzPermitReport is refused' { & $refused { Export-HkzPermitReport -Path (Join-Path $OutDir 's3-permit.pdf') -Force } }
        $null = Invoke-Step '3 storeys: Invoke-HkzAllowableStressCalc' { Invoke-HkzAllowableStressCalc -TimeoutSeconds 900 }
        $null = Invoke-Step '3 storeys: Export-HkzAllowableStressReport' { Export-HkzAllowableStressReport -Path (Join-Path $OutDir 's3-stress.pdf') -Force -TimeoutSeconds 2400 }
        $null = Invoke-Step '3 storeys: Export-HkzIfc' { Export-HkzIfc -Path (Join-Path $OutDir 's3.ifc') -Force }
        $null = Invoke-Step '3 storeys: Get-HkzIfcBeam' {
            $tops = @(Get-HkzIfcBeam -Path (Join-Path $OutDir 's3.ifc') | Group-Object Top | Sort-Object { [double]$_.Name })
            if ($tops.Count -lt 3) { throw "beams at $($tops.Count) levels only" }
            ($tops | ForEach-Object { "$($_.Name): $($_.Count)" }) -join ', '
        }
        $null = Invoke-Step '3 storeys: Set-HkzClearHeight -Storey3' { Set-HkzClearHeight -Storey3 2700 }
        # In a new HomesKZ2: Export-HkzIfc fails on an IFC with beams read after a 伏図 of
        # other data was shown (docs/survey-results.md 53).
        $null = Invoke-Step '3 storeys: Close-HkzProject and Open-HkzProject' {
            $null = Close-HkzProject -DiscardChanges
            $until = [DateTime]::UtcNow.AddSeconds(30)
            while ((Get-Process -Name HomesKZ2 -ErrorAction SilentlyContinue) -and [DateTime]::UtcNow -lt $until) { Start-Sleep -Milliseconds 500 }
            Open-HkzProject -Path $Project3
        }
        $many3 = Invoke-Step '3 storeys: Import-HkzIfc -Beams without -Storeys' {
            $r = Import-HkzIfc -Path (Join-Path $root 'HomesKZ\tests\fixtures\many3.ifc') -Beams -DiscardChanges -TimeoutSeconds 600
            if ($r.Storeys -ne 3) { throw "read as $($r.Storeys) storeys" }
            $r
        }
        if ($many3) {
            $null = Invoke-Step '3 storeys: Set-HkzLoadSetting' { Set-HkzLoadSetting -DeadLoadPattern @{ '屋根' = '屋根（瓦）' } }
            $null = Invoke-Step '3 storeys: Invoke-HkzAutoInput 構造区画' { Invoke-HkzAutoInput 構造区画 }
            $null = Invoke-Step '3 storeys: the beams of every level' {
                $ifc = Join-Path $OutDir 's3-many.ifc'
                $null = Export-HkzIfc -Path $ifc -AllowUncalculated -Force
                $tops = @(Get-HkzIfcBeam -Path $ifc | Group-Object Top | Sort-Object { [double]$_.Name })
                $text = ($tops | ForEach-Object { "$($_.Name): $($_.Count)" }) -join ', '
                foreach ($t in 3200, 5950, 8700) { if (@($tops | Where-Object { [Math]::Abs([double]$_.Name - $t) -lt 1 }).Count -eq 0) { throw "no beam with its top at $t mm (tops: $text)" } }
                $text
            }
        }
        $null = Invoke-Step 'Close-HkzProject (3 storeys)' { Close-HkzProject -DiscardChanges }
    }
} elseif ($Project3) { $script:failed++; Write-Information -InformationAction Continue 'FAIL  3 storeys: HomesKZ2 is still running' }
if ($script:failed) { exit 1 }
