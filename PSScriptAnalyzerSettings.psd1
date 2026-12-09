# PSScriptAnalyzer settings used by CI (.github/workflows/ci.yml).
# Default rules, minus the ones that do not fit the HomesKZ module.
@{
    Severity     = @('Error', 'Warning')
    ExcludeRules = @(
        # New-HkzError / New-HkzStartInfo build values, and the internal
        # Set-HkzFieldText is one step of a command: none of them is run by a
        # person who would want -WhatIf.
        'PSUseShouldProcessForStateChangingFunctions',
        # The commands that are not implemented yet already take their parameters.
        'PSReviewUnusedParameter'
    )
}
