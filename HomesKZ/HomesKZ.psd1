# Module manifest of HomesKZ (unofficial). See README.md.
@{
    RootModule        = 'HomesKZ.psm1'
    ModuleVersion     = '0.0.0'
    GUID              = '6fb40182-196a-4edd-9bb8-0b0a87b60015'
    Author            = 'min-nano'
    Description       = 'Operate HomesKZ2 (ホームズ君「構造EX」) from Windows PowerShell (unofficial).'
    PowerShellVersion = '5.1'
    CompatiblePSEditions = @('Desktop')
    FunctionsToExport = @('Open-HkzProject', 'Import-HkzIfc', 'Invoke-HkzCalc', 'Export-HkzReport', 'Export-HkzPermitReport', 'Set-HkzDesignerInfo', 'Set-HkzClearHeight', 'Close-HkzProject', 'Save-HkzProject', 'Export-HkzIfc',
                          'Set-HkzLoadSetting', 'Set-HkzExternalForce', 'Set-HkzRoofSetting', 'Set-HkzFoundationSpec', 'Invoke-HkzAutoInput', 'Set-HkzBeamMinDepth',
                          'Invoke-HkzBeamCalc', 'Export-HkzBeamReport', 'Invoke-HkzAllowableStressCalc', 'Export-HkzAllowableStressReport',
                          'Get-HkzGridLine', 'Remove-HkzBearingWall', 'Set-HkzBrace', 'Undo-HkzEdit',
                          'Get-HkzBeam', 'Add-HkzBeam', 'Remove-HkzBeam', 'Add-HkzFoundationBeam', 'Remove-HkzFoundationBeam', 'Get-HkzFoundation', 'Set-HkzFoundation', 'Merge-HkzFoundationSlab', 'Split-HkzFoundationSlab', 'Add-HkzAnchorBolt', 'Remove-HkzAnchorBolt', 'Set-HkzBeamLevel', 'Switch-HkzBeamJoint', 'Get-HkzIfcBeam', 'Get-HkzColumn', 'Set-HkzColumnBuckling', 'Add-HkzColumn', 'Remove-HkzAtticStorage', 'Add-HkzBoardWall', 'Move-HkzOpening', 'Resize-HkzOpening', 'Add-HkzDimensionPoint',
                          'Set-HkzSiteCondition', 'Add-HkzHorizontalBrace', 'Add-HkzAdditionalLoad', 'Add-HkzRoof', 'Add-HkzParapet', 'Remove-HkzParapet')
    CmdletsToExport   = @()
    VariablesToExport = @()
    AliasesToExport   = @()
}
