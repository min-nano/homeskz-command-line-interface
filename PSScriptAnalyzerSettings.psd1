# PSScriptAnalyzer settings used by CI (.github/workflows/ci.yml).
# Default rules, minus the ones that do not fit the HomesKZ module.
@{
    Severity     = @('Error', 'Warning')
    ExcludeRules = @(
        # Of the internal functions only: New-HkzError / New-HkzStartInfo build
        # values, and Set-HkzFieldText is one step of a command. Every exported
        # command that changes something has -WhatIf (HomesKZ.Tests.ps1 checks it).
        'PSUseShouldProcessForStateChangingFunctions',
        # The commands that are not implemented yet already take their parameters.
        'PSReviewUnusedParameter'
    )
}
