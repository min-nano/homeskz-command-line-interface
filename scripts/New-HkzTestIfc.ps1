<#
.SYNOPSIS
Writes a self-made IFC2x3 of a simple box building, for the tests of Import-HkzIfc.

.DESCRIPTION
Makes the test IFC files of HomesKZ/tests/fixtures (CONTRIBUTING.md: test data
must be self-made). The building is a rectangle on a grid of spans -SpanX and
-SpanY (mm) with -Storeys storeys. Each storey has a wall on each side and a
column at each grid crossing; the grid (IfcGrid, which 「IFC読込」 needs) is in
the first storey.

The storeys (IfcBuildingStorey) give the heights that 「IFC読込設定」 asks for,
each higher than the one below (docs/tools.md):

  FD  400        土台天端
  1F  450        1階床
  2B  3200       (2 or 3 storeys) beam top under the 2nd floor
  2F  3230       (2 or 3 storeys) 2nd floor
  3B  5950       (3 storeys) beam top under the 3rd floor
  3F  5980       (3 storeys) 3rd floor
  RF  top        beam top of the roof: 3200, 5950 or 8700

-Extra adds floor slabs, beams, a roof slab and one element of each other kind
(door, window, stair, railing, footing, member, plate, covering, proxy), so that
the entity table of 「IFC読込設定」 has many rows (#4). Each beam is in the storey
of the floor (or roof) it carries: 2F, 3F or RF (HomesKZ2 puts it in the plan of
the storey that contains it, #83).

-FlatRoof adds a roof slab of pitch 0 named 屋根, which HomesKZ2 reads as a roof (#84).

-Foundation adds foundation beams (IfcFooting, top at 400, each with a name of its
own; #105): along the four sides (150 x 550), one across the building on a middle
grid line of X (180 x 650), and, with 2 or more spans in X and Y, a slanted one
(150 x 550) between the second grid lines of X and Y. Their shape is a section
extruded along the beam, unlike the footing of -Extra (a plan extruded upwards).

Runs in Windows PowerShell 5.1 or PowerShell 7. The output is ASCII.

.EXAMPLE
powershell -NoProfile -File scripts\New-HkzTestIfc.ps1 -Path HomesKZ\tests\fixtures\box2.ifc -Storeys 2
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$Path,
    [ValidateRange(1, 3)]
    [int]$Storeys = 1,
    [int[]]$SpanX = @(9100),
    [int[]]$SpanY = @(7280),
    [switch]$Extra,
    [switch]$FlatRoof,
    [switch]$Foundation
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0
$inv = [System.Globalization.CultureInfo]::InvariantCulture

$script:lines = New-Object System.Collections.Generic.List[string]
$script:next = 1
# Adds an entity and returns its reference (#n).
function Add-Entity([string]$Text) {
    $ref = '#' + $script:next
    $script:next++
    $script:lines.Add($ref + '=' + $Text + ';')
    return $ref
}
function Format-Number([double]$Value) { return $Value.ToString('0.0###', $inv) }
function Format-Point([double[]]$Xyz) { return 'IFCCARTESIANPOINT((' + (($Xyz | ForEach-Object { Format-Number $_ }) -join ',') + '))' }
# A 22-character GlobalId: the start of a name, then a serial number (unique in the file).
$script:gid = 0
function New-GlobalId([string]$Name) {
    $script:gid++
    $chars = '0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz_$'
    $clean = (($Name.ToCharArray() | Where-Object { $chars.IndexOf($_) -ge 0 }) -join '')
    $s = ('0hkz' + $clean).PadRight(14, '0')
    return $s.Substring(0, 14) + $script:gid.ToString('00000000')
}

$width = ($SpanX | Measure-Object -Sum).Sum
$depth = ($SpanY | Measure-Object -Sum).Sum
$xs = @(0); foreach ($s in $SpanX) { $xs += $xs[-1] + $s }
$ys = @(0); foreach ($s in $SpanY) { $ys += $ys[-1] + $s }

# Heights (mm above GL) of the storeys.
$levels = [ordered]@{ 'FD' = 400; '1F' = 450 }
if ($Storeys -ge 2) { $levels['2B'] = 3200; $levels['2F'] = 3230 }
if ($Storeys -ge 3) { $levels['3B'] = 5950; $levels['3F'] = 5980 }
$levels['RF'] = @(3200, 5950, 8700)[$Storeys - 1]
# The floor and the top (beam top) of each storey of the building.
$floors = @(@{ Name = '1F'; Top = $levels['RF'] })
if ($Storeys -ge 2) { $floors = @(@{ Name = '1F'; Top = 3200 }, @{ Name = '2F'; Top = $levels['RF'] }) }
if ($Storeys -ge 3) { $floors = @(@{ Name = '1F'; Top = 3200 }, @{ Name = '2F'; Top = 5950 }, @{ Name = '3F'; Top = 8700 }) }

$person = Add-Entity "IFCPERSON(`$,'hkz',`$,`$,`$,`$,`$,`$)"
$org = Add-Entity "IFCORGANIZATION(`$,'hkz',`$,`$,`$)"
$po = Add-Entity "IFCPERSONANDORGANIZATION($person,$org,`$)"
$app = Add-Entity "IFCAPPLICATION($org,'0.1','hkz test','hkz')"
$oh = Add-Entity "IFCOWNERHISTORY($po,$app,`$,.ADDED.,`$,`$,`$,1796817600)"
$u1 = Add-Entity 'IFCSIUNIT(*,.LENGTHUNIT.,.MILLI.,.METRE.)'
$u2 = Add-Entity 'IFCSIUNIT(*,.AREAUNIT.,$,.SQUARE_METRE.)'
$u3 = Add-Entity 'IFCSIUNIT(*,.VOLUMEUNIT.,$,.CUBIC_METRE.)'
$u4 = Add-Entity 'IFCSIUNIT(*,.PLANEANGLEUNIT.,$,.RADIAN.)'
$units = Add-Entity "IFCUNITASSIGNMENT(($u1,$u2,$u3,$u4))"
$origin = Add-Entity (Format-Point @(0, 0, 0))
$origin2 = Add-Entity (Format-Point @(0, 0))
$dz = Add-Entity 'IFCDIRECTION((0.,0.,1.))'
$dx = Add-Entity 'IFCDIRECTION((1.,0.,0.))'
$dirs = @{
    E = $dx
    N = (Add-Entity 'IFCDIRECTION((0.,1.,0.))')
    W = (Add-Entity 'IFCDIRECTION((-1.,0.,0.))')
    S = (Add-Entity 'IFCDIRECTION((0.,-1.,0.))')
}
$world = Add-Entity "IFCAXIS2PLACEMENT3D($origin,$dz,$dx)"
$ctx = Add-Entity "IFCGEOMETRICREPRESENTATIONCONTEXT(`$,'Model',3,1.E-05,$world,`$)"
$body = Add-Entity "IFCGEOMETRICREPRESENTATIONSUBCONTEXT('Body','Model',*,*,*,*,$ctx,`$,.MODEL_VIEW.,`$)"
$axisCtx = Add-Entity "IFCGEOMETRICREPRESENTATIONSUBCONTEXT('Axis','Model',*,*,*,*,$ctx,`$,.GRAPH_VIEW.,`$)"
$name = [System.IO.Path]::GetFileNameWithoutExtension($Path)
$project = Add-Entity ("IFCPROJECT('{0}',$oh,'hkz {1}',`$,`$,`$,`$,($ctx),$units)" -f (New-GlobalId 'Project'), $name)
$sitePl = Add-Entity "IFCLOCALPLACEMENT(`$,$world)"
$site = Add-Entity ("IFCSITE('{0}',$oh,'Site',`$,`$,$sitePl,`$,`$,.ELEMENT.,`$,`$,`$,`$,`$)" -f (New-GlobalId 'Site'))
$bldPl = Add-Entity "IFCLOCALPLACEMENT($sitePl,$world)"
$building = Add-Entity ("IFCBUILDING('{0}',$oh,'Building',`$,`$,$bldPl,`$,`$,.ELEMENT.,`$,`$,`$)" -f (New-GlobalId 'Building'))

# A placement at (x, y, z) in $Parent, its x axis towards $Dir (E, N, W or S).
function New-Placement([string]$Parent, [double]$X, [double]$Y, [double]$Z, [string]$Dir = 'E') {
    $p = Add-Entity (Format-Point @($X, $Y, $Z))
    $a = Add-Entity "IFCAXIS2PLACEMENT3D($p,$dz,$($dirs[$Dir]))"
    return (Add-Entity "IFCLOCALPLACEMENT($Parent,$a)")
}
# A box of $Length x $Thickness (centred on the x axis) and $Height, with an axis line when $Axis.
function New-BoxShape([double]$Length, [double]$Thickness, [double]$Height, [switch]$Axis, [switch]$Centred) {
    $cx = if ($Centred) { 0 } else { $Length / 2 }
    $c = Add-Entity (Format-Point @($cx, 0))
    $p2 = Add-Entity "IFCAXIS2PLACEMENT2D($c,`$)"
    $prof = Add-Entity ("IFCRECTANGLEPROFILEDEF(.AREA.,`$,$p2,{0},{1})" -f (Format-Number $Length), (Format-Number $Thickness))
    $solid = Add-Entity ("IFCEXTRUDEDAREASOLID($prof,$world,$dz,{0})" -f (Format-Number $Height))
    $reps = @(Add-Entity "IFCSHAPEREPRESENTATION($body,'Body','SweptSolid',($solid))")
    if ($Axis) {
        $end = Add-Entity (Format-Point @($Length, 0))
        $line = Add-Entity "IFCPOLYLINE(($origin2,$end))"
        $reps = @(Add-Entity "IFCSHAPEREPRESENTATION($axisCtx,'Axis','Curve2D',($line))") + $reps
    }
    return (Add-Entity "IFCPRODUCTDEFINITIONSHAPE(`$,`$,($($reps -join ',')))")
}

# A horizontal beam along the x axis: its section (Width x Depth, on the bottom
# at z = 0) extruded over $Length. HomesKZ2 takes the profile as the section.
$dy = $dirs['N']
function New-BeamShape([double]$Length, [double]$Width, [double]$Depth) {
    $prof = Add-Entity ("IFCRECTANGLEPROFILEDEF(.AREA.,`$,$(Add-Entity "IFCAXIS2PLACEMENT2D($origin2,`$)"),{0},{1})" -f (Format-Number $Width), (Format-Number $Depth))
    $c = Add-Entity (Format-Point @(0, 0, ($Depth / 2)))
    $pos = Add-Entity "IFCAXIS2PLACEMENT3D($c,$dx,$dy)"
    $solid = Add-Entity ("IFCEXTRUDEDAREASOLID($prof,$pos,$dz,{0})" -f (Format-Number $Length))
    $rep = Add-Entity "IFCSHAPEREPRESENTATION($body,'Body','SweptSolid',($solid))"
    return (Add-Entity "IFCPRODUCTDEFINITIONSHAPE(`$,`$,($rep))")
}

$storeyRefs = [ordered]@{}
$storeyPl = @{}
foreach ($k in $levels.Keys) {
    $pl = New-Placement $bldPl 0 0 $levels[$k]
    $storeyPl[$k] = $pl
    $storeyRefs[$k] = Add-Entity ("IFCBUILDINGSTOREY('{0}',$oh,'{1}',`$,`$,$pl,`$,`$,.ELEMENT.,{2})" -f (New-GlobalId "Storey$k"), $k, (Format-Number $levels[$k]))
}
$null = Add-Entity ("IFCRELAGGREGATES('{0}',$oh,`$,`$,$project,($site))" -f (New-GlobalId 'Aggr'))
$null = Add-Entity ("IFCRELAGGREGATES('{0}',$oh,`$,`$,$site,($building))" -f (New-GlobalId 'Aggr'))
$null = Add-Entity ("IFCRELAGGREGATES('{0}',$oh,`$,`$,$building,({1}))" -f (New-GlobalId 'Aggr'), (@($storeyRefs.Values) -join ','))

$contained = @{}
foreach ($k in $levels.Keys) { $contained[$k] = New-Object System.Collections.Generic.List[string] }
# An element in a storey. $Tail: its attributes after Representation (Tag, …).
function Add-Element([string]$Storey, [string]$Entity, [string]$Label, [string]$Placement, [string]$Shape, [string]$Tail = '$') {
    $ref = Add-Entity ("{0}('{1}',$oh,'{2}',`$,`$,$Placement,$Shape,{3})" -f $Entity, (New-GlobalId ($Label -replace ' ', '')), $Label, $Tail)
    $contained[$Storey].Add($ref)
}

for ($i = 0; $i -lt $floors.Count; $i++) {
    $f = $floors[$i]
    $fl = $f.Name
    $height = $f.Top - $levels[$fl]
    $pl = $storeyPl[$fl]
    # Walls along the four sides, counter-clockwise.
    $walls = @(
        @{ X = 0; Y = 0; Dir = 'E'; Len = $width; N = 'S' },
        @{ X = $width; Y = 0; Dir = 'N'; Len = $depth; N = 'E' },
        @{ X = $width; Y = $depth; Dir = 'W'; Len = $width; N = 'N' },
        @{ X = 0; Y = $depth; Dir = 'S'; Len = $depth; N = 'W' })
    foreach ($w in $walls) {
        Add-Element $fl 'IFCWALLSTANDARDCASE' ("Wall $fl $($w.N)") (New-Placement $pl $w.X $w.Y 0 $w.Dir) (New-BoxShape $w.Len 120 $height -Axis)
    }
    # A shape of its own for each column: a shape belongs to one product (IfcProductDefinitionShape.ShapeOfProduct).
    $n = 0
    foreach ($x in $xs) { foreach ($y in $ys) { $n++; Add-Element $fl 'IFCCOLUMN' "Column $fl $n" (New-Placement $pl $x $y 0) (New-BoxShape 105 105 $height -Centred) } }
    if ($Extra) {
        # A floor slab, and beams along the grid lines at the top, in the storey
        # they carry (HomesKZ2 puts a beam in the plan of the storey that contains it).
        $in = if ($i -eq $floors.Count - 1) { 'RF' } else { $floors[$i + 1].Name }
        Add-Element $fl 'IFCSLAB' "Floor $fl" (New-Placement $pl 0 ($depth / 2) -28) (New-BoxShape $width $depth 28) '$,.FLOOR.'
        $n = 0
        foreach ($y in $ys) { $n++; Add-Element $in 'IFCBEAM' "Beam $fl X$n" (New-Placement $pl 0 $y ($height - 240)) (New-BeamShape $width 120 240) }
        foreach ($x in $xs) { $n++; Add-Element $in 'IFCBEAM' "Beam $fl Y$n" (New-Placement $pl $x 0 ($height - 240) 'N') (New-BeamShape $depth 120 240) }
    }
}

if ($Extra) {
    $top = $floors[-1].Name
    $pl = $storeyPl[$top]
    $h = $floors[-1].Top - $levels[$top]
    Add-Element $top 'IFCSLAB' 'Roof' (New-Placement $pl 0 ($depth / 2) $h) (New-BoxShape $width $depth 50) '$,.ROOF.'
    $pl = $storeyPl['1F']
    Add-Element '1F' 'IFCDOOR' 'Door 1' (New-Placement $pl 1000 0 0) (New-BoxShape 800 120 2000) '$,2000.,800.'
    Add-Element '1F' 'IFCWINDOW' 'Window 1' (New-Placement $pl 3000 0 900) (New-BoxShape 1600 120 1100) '$,1100.,1600.'
    Add-Element '1F' 'IFCSTAIR' 'Stair 1' (New-Placement $pl 1000 1000 0) (New-BoxShape 2730 910 2750) '$,.STRAIGHT_RUN_STAIR.'
    Add-Element '1F' 'IFCRAILING' 'Railing 1' (New-Placement $pl 1000 1950 0) (New-BoxShape 2730 30 1100) '$,.HANDRAIL.'
    Add-Element '1F' 'IFCMEMBER' 'Member 1' (New-Placement $pl 4000 3000 0) (New-BoxShape 1820 45 105)
    Add-Element '1F' 'IFCPLATE' 'Plate 1' (New-Placement $pl 4000 4000 0) (New-BoxShape 910 12 1820)
    Add-Element '1F' 'IFCCOVERING' 'Covering 1' (New-Placement $pl 5000 5000 0) (New-BoxShape 910 12 910) '$,.FLOORING.'
    Add-Element '1F' 'IFCBUILDINGELEMENTPROXY' 'Proxy 1' (New-Placement $pl 6000 6000 0) (New-BoxShape 500 500 500) '$,.ELEMENT.'
    Add-Element 'FD' 'IFCFOOTING' 'Footing 1' (New-Placement $storeyPl['FD'] 0 0 -550) (New-BoxShape $width 150 550 -Axis) '$,.STRIP_FOOTING.'
}

if ($FlatRoof) {
    $h = $floors[-1].Top - $levels['RF']
    # 屋根 in the encoding of STEP (the output is ASCII).
    Add-Element 'RF' 'IFCSLAB' '\X2\5C4B6839\X0\' (New-Placement $storeyPl['RF'] 0 ($depth / 2) $h) (New-BoxShape $width $depth 50) '$,.ROOF.'
}

if ($Foundation) {
    $pl = $storeyPl['FD']
    # Width x depth; the top is that of the storey FD (400).
    $foot = { param([string]$Label, [double]$X, [double]$Y, [string]$Dir, [double]$Length, [double]$W, [double]$D) Add-Element 'FD' 'IFCFOOTING' "Foundation $Label" (New-Placement $pl $X $Y (-$D) $Dir) (New-BeamShape $Length $W $D) '$,.STRIP_FOOTING.' }
    & $foot 'S' 0 0 'E' $width 150 550
    & $foot 'E' $width 0 'N' $depth 150 550
    & $foot 'N' $width $depth 'W' $width 150 550
    & $foot 'W' 0 $depth 'S' $depth 150 550
    if ($xs.Count -ge 3) { & $foot 'Mid' $xs[[Math]::Floor($xs.Count / 2)] 0 'N' $depth 180 650 }
    if ($xs.Count -ge 3 -and $ys.Count -ge 3) {
        $len = [Math]::Sqrt($xs[1] * $xs[1] + $ys[1] * $ys[1])
        # Unit vector: 4 decimals (Format-Number) would turn a long beam by up to 0.1 mm per m.
        $dirs['Slant'] = Add-Entity ('IFCDIRECTION(({0},{1},0.))' -f (-$xs[1] / $len).ToString('0.0########', $inv), ($ys[1] / $len).ToString('0.0########', $inv))
        & $foot 'Slant' $xs[1] 0 'Slant' $len 150 550
    }
}

# The grid, in the first storey: one axis on each line of the spans.
$axes = @{ U = @(); V = @() }
$i = 0
foreach ($x in $xs) {
    $i++
    $a = Add-Entity (Format-Point @($x, -1000)); $b = Add-Entity (Format-Point @($x, ($depth + 1000)))
    $line = Add-Entity "IFCPOLYLINE(($a,$b))"
    $axes.U += , @((Add-Entity "IFCGRIDAXIS('X$i',$line,.T.)"), $line)
}
$i = 0
foreach ($y in $ys) {
    $i++
    $a = Add-Entity (Format-Point @(-1000, $y)); $b = Add-Entity (Format-Point @(($width + 1000), $y))
    $line = Add-Entity "IFCPOLYLINE(($a,$b))"
    $axes.V += , @((Add-Entity "IFCGRIDAXIS('Y$i',$line,.T.)"), $line)
}
$gridPl = Add-Entity "IFCLOCALPLACEMENT($($storeyPl['1F']),$world)"
$curves = Add-Entity ("IFCGEOMETRICCURVESET(({0}))" -f ((@($axes.U) + @($axes.V) | ForEach-Object { $_[1] }) -join ','))
$fp = Add-Entity "IFCSHAPEREPRESENTATION($ctx,'FootPrint','GeometricCurveSet',($curves))"
$gridShape = Add-Entity "IFCPRODUCTDEFINITIONSHAPE(`$,`$,($fp))"
$grid = Add-Entity ("IFCGRID('{0}',$oh,'Grid',`$,`$,$gridPl,$gridShape,({1}),({2}),`$)" -f (New-GlobalId 'Grid'), (($axes.U | ForEach-Object { $_[0] }) -join ','), (($axes.V | ForEach-Object { $_[0] }) -join ','))
$contained['1F'].Add($grid)

foreach ($k in $levels.Keys) {
    if ($contained[$k].Count -eq 0) { continue }
    $null = Add-Entity ("IFCRELCONTAINEDINSPATIALSTRUCTURE('{0}',$oh,`$,`$,({1}),{2})" -f (New-GlobalId "Cont$k"), ($contained[$k] -join ','), $storeyRefs[$k])
}

$header = @(
    'ISO-10303-21;'
    'HEADER;'
    "FILE_DESCRIPTION(('ViewDefinition [CoordinationView_V2.0]'),'2;1');"
    ("FILE_NAME('{0}','2026-12-11T12:00:00',('hkz'),('hkz'),'scripts/New-HkzTestIfc.ps1','hkz test','');" -f [System.IO.Path]::GetFileName($Path))
    "FILE_SCHEMA(('IFC2X3'));"
    'ENDSEC;'
    'DATA;'
)
$text = (@($header) + @($script:lines) + @('ENDSEC;', 'END-ISO-10303-21;')) -join "`n"
[System.IO.File]::WriteAllText([System.IO.Path]::GetFullPath($Path), $text + "`n", (New-Object System.Text.ASCIIEncoding))
Write-Verbose "$Path : $($script:lines.Count) entities, storeys $(@($levels.Keys) -join ', ')"
