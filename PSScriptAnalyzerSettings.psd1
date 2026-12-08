# PSScriptAnalyzer settings used by CI (.github/workflows/ci.yml).
# Default rules, minus the ones that do not fit console scripts and the
# tool table of HkzBridge.psm1.
@{
    Severity     = @('Error', 'Warning')
    ExcludeRules = @(
        # Start-HkzBridge.ps1 and scripts/e2e.ps1 talk to a person at a console.
        'PSAvoidUsingWriteHost',
        # New-HkzResult / New-HkzError build values; they change no state.
        'PSUseShouldProcessForStateChangingFunctions',
        # Every tool handler takes the arguments object, used or not.
        'PSReviewUnusedParameter'
    )
}
