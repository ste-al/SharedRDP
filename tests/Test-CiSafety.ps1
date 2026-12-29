#Requires -Version 5.1
<#
.SYNOPSIS
    Checks CI setup, cleanup and results with mocked Windows/module cmdlets.
.DESCRIPTION
    Loads only helper functions. Covers account ownership, registry restoration,
    malformed command output and analyzer setup without changing this machine.
#>
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidOverwritingBuiltInCmdlets', '', Justification = 'Mocks account, registry and module cmdlets only inside this isolated regression process so no machine or repository settings change.')]
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$path = Join-Path $PSScriptRoot 'Test-CommandLine.ps1'
$tokens = $null
$errors = $null
$ast = [System.Management.Automation.Language.Parser]::ParseFile($path, [ref] $tokens, [ref] $errors)
if ($errors.Count -gt 0) { throw $errors[0] }
foreach ($name in 'Invoke-WithCiAccount', 'Invoke-WithCiRemoteRpc', 'Test-StatusOutput', 'Invoke-StatusCheck') {
    $definition = $ast.Find({
        param($Node)
        $Node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $Node.Name -eq $name
    }, $true)
    if ($null -eq $definition) { throw ('The CI helper {0} is missing.' -f $name) }
    . ([scriptblock]::Create($definition.Extent.Text))
}

$script:Names = New-Object System.Collections.Generic.List[string]
$script:Accounts = New-Object System.Collections.Generic.List[object]
$script:Removed = New-Object System.Collections.Generic.List[object]
$script:FailCreation = $false
$script:FailRemoval = $false

# These functions shadow the Windows account cmdlets. The script never loads
# or invokes the surrounding command-line tests and never changes this machine.
function New-LocalUser {
    [CmdletBinding()]
    param(
        [string] $Name,
        [System.Security.SecureString] $Password,
        [switch] $AccountNeverExpires,
        [switch] $PasswordNeverExpires,
        [string] $Description
    )
    $script:Names.Add($Name)
    if ($script:FailCreation) { throw 'Simulated account creation failure' }
    if ($null -eq $Password -or -not $AccountNeverExpires -or -not $PasswordNeverExpires -or -not $Description) {
        throw 'The temporary account was not configured as expected.'
    }
    return [pscustomobject]@{ Name = $Name; SID = ('S-1-5-21-100-200-300-{0}' -f $script:Names.Count) }
}

function Remove-LocalUser {
    [CmdletBinding()]
    param([object] $SID, [string] $Name)
    if ($Name -or $null -eq $SID) { throw 'Cleanup must identify the created account by SID.' }
    $script:Removed.Add($SID)
    if ($script:FailRemoval) { Write-Error 'Simulated cleanup failure' }
}

$password = New-Object System.Security.SecureString
try {
    for ($i = 0; $i -lt 2; $i++) {
        Invoke-WithCiAccount -Password $password -Action {
            param($Account)
            $script:Accounts.Add($Account)
        }
    }
    if ($script:Names[0] -eq $script:Names[1]) { throw 'Checks shared the same temporary account name.' }
    foreach ($name in $script:Names) {
        if ($name.Length -gt 20 -or $name -notmatch '^srdp-[0-9a-f]+$') { throw ('Invalid temporary account name: {0}' -f $name) }
    }
    if ($script:Accounts.Count -ne 2 -or $script:Removed.Count -ne 2) { throw 'Successful checks did not clean up both accounts.' }
    for ($i = 0; $i -lt 2; $i++) {
        if ($script:Removed[$i] -ne $script:Accounts[$i].SID) { throw 'Cleanup targeted an account other than the created one.' }
    }
    Write-Host 'PASS: each check creates a unique account and removes its exact SID.'

    $script:FailCreation = $true
    $caught = $false
    try {
        Invoke-WithCiAccount -Password $password -Action {
            param($Account)
            $script:Accounts.Add($Account)
        }
    }
    catch { $caught = $_.Exception.Message -eq 'Simulated account creation failure' }
    if (-not $caught) { throw 'The account creation failure was not propagated.' }
    if ($script:Accounts.Count -ne 2 -or $script:Removed.Count -ne 2) { throw 'Failed creation ran the checks or removed an account.' }
    Write-Host 'PASS: failed creation never removes a preexisting account.'

    $script:FailCreation = $false
    $caught = $false
    try {
        Invoke-WithCiAccount -Password $password -Action {
            param($Account)
            $script:Accounts.Add($Account)
            # A name is mutable and may be reused. Cleanup must keep using SID.
            $Account.Name = 'preexisting-account'
            throw 'Simulated check failure'
        }
    }
    catch { $caught = $_.Exception.Message -eq 'Simulated check failure' }
    if (-not $caught) { throw 'The check failure was not propagated.' }
    if ($script:Removed.Count -ne 3 -or $script:Removed[2] -ne $script:Accounts[2].SID) { throw 'Failed checks did not remove their created account by SID.' }
    Write-Host 'PASS: failed checks still remove only the created SID.'

    $script:FailRemoval = $true
    $caught = $false
    try { Invoke-WithCiAccount -Password $password -Action { param($Account) $null = $Account } }
    catch { $caught = $_.Exception.Message -eq 'Simulated cleanup failure' }
    if (-not $caught) { throw 'Account cleanup failure was silently ignored.' }
    $script:FailRemoval = $false
    Write-Host 'PASS: account cleanup failures are visible.'
}
finally {
    $password.Dispose()
}

# Capture expected failures without creating GitHub error annotations.
$script:Problems = New-Object System.Collections.Generic.List[object]
function Write-Problem {
    param([string] $Title, [string] $Message, [switch] $Warning)
    $script:Problems.Add(@{ Title = $Title; Message = $Message; Warning = [bool] $Warning })
}
function Write-Line {
    param([string] $Text = '', [string] $Color = 'Gray')
    $null = $Text, $Color
}

$valid = [pscustomobject]@{
    PSTypeName = 'SharedRdp.HostStatus'; Status = 'Free'; Detail = ''; Who = ''
    Sessions = @(); SystemSessions = @()
}
foreach ($bad in @(
    @{ Values = @() },
    @{ Values = @($valid, $valid) },
    @{ Values = @('unexpected output') },
    @{ Values = @($null) },
    @{ Values = @([pscustomobject]@{ PSTypeName = 'SharedRdp.HostStatus'; Status = 'invalid' }) }
)) {
    $script:Problems.Clear()
    if (Test-StatusOutput -Results $bad.Values -Title 'mock result') { throw 'Malformed output counted as a passing check.' }
    if ($script:Problems.Count -ne 1 -or $script:Problems[0].Warning) { throw 'Malformed output did not fail the check.' }
}
$script:Problems.Clear()
$unknown = [pscustomobject]@{ PSTypeName = 'SharedRdp.HostStatus'; Status = 'Unknown' }
if (-not (Test-StatusOutput -Results @($unknown) -Title 'mock network')) { throw 'Unknown network results should reach the environment-dependent warning logic.' }
if ($script:Problems.Count -ne 0) { throw 'A well-formed Unknown result was rejected.' }

$script:EngineRecords = @($valid)
$script:EmitEngineError = $false
$script:EnginePath = {
    [CmdletBinding()]
    param([string] $ComputerName, [switch] $StatusOnly)
    $null = $ComputerName, $StatusOnly
    Write-Verbose 'Mock diagnostic'
    Write-Warning 'Mock network warning'
    if ($script:EmitEngineError) { Write-Error 'Simulated engine error' }
    $script:EngineRecords
}
$results = @(Invoke-StatusCheck -Title 'mock command' -Arguments @{ ComputerName = 'test-host' })
if ($results.Count -ne 1 -or $results[0] -ne $valid -or $script:Problems.Count -ne 0) { throw 'Diagnostic streams interfered with a valid status.' }
$script:EngineRecords = @()
$results = @(Invoke-StatusCheck -Title 'missing output' -Arguments @{ ComputerName = 'test-host' })
if ($results.Count -ne 0 -or $script:Problems.Count -ne 1) { throw 'A missing network result passed silently.' }
$script:Problems.Clear()
$script:EngineRecords = @($valid)
$script:EmitEngineError = $true
$results = @(Invoke-StatusCheck -Title 'engine error' -Arguments @{ ComputerName = 'test-host' })
if ($results.Count -ne 0 -or $script:Problems.Count -ne 1 -or $script:Problems[0].Warning) { throw 'An engine error alongside a valid result passed silently.' }
Write-Host 'PASS: malformed or missing results and engine errors fail; diagnostics and Unknown results remain supported.'

function New-MockRegistry {
    param([bool] $Exists = $false, $Value = $null, [Microsoft.Win32.RegistryValueKind] $Kind = 'DWord')
    return @{ Exists = $Exists; Value = $Value; Kind = $Kind; Writes = 0; Removes = 0; Closed = 0; FailSetup = $false; FailCleanup = $false }
}
$script:RegistryKey = [pscustomobject]@{}
$script:RegistryKey | Add-Member -MemberType ScriptMethod -Name GetValueNames -Value {
    if ($script:Registry.Exists) { return 'AllowRemoteRPC' }
}
$script:RegistryKey | Add-Member -MemberType ScriptMethod -Name GetValue -Value {
    param($Name, $Default, $Options)
    if ($Name -ne 'AllowRemoteRPC' -or $null -ne $Default -or $Options -ne [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames) { throw 'Unexpected registry value read.' }
    return $script:Registry.Value
}
$script:RegistryKey | Add-Member -MemberType ScriptMethod -Name GetValueKind -Value {
    param($Name)
    if ($Name -ne 'AllowRemoteRPC') { throw 'Unexpected registry value kind read.' }
    return $script:Registry.Kind
}
$script:RegistryKey | Add-Member -MemberType ScriptMethod -Name Close -Value { $script:Registry.Closed++ }
function Get-Item {
    [CmdletBinding()]
    param([string] $LiteralPath)
    if ($LiteralPath -ne 'HKLM:\SYSTEM\CurrentControlSet\Control\Terminal Server') { throw 'Unexpected registry path.' }
    return $script:RegistryKey
}
function Set-ItemProperty {
    [CmdletBinding()]
    param([string] $LiteralPath, [string] $Name, $Value, [Microsoft.Win32.RegistryValueKind] $Type)
    if ($LiteralPath -ne 'HKLM:\SYSTEM\CurrentControlSet\Control\Terminal Server' -or $Name -ne 'AllowRemoteRPC') { throw 'Unexpected registry write.' }
    $script:Registry.Writes++
    if ($script:Registry.FailSetup -and $script:Registry.Writes -eq 1) { Write-Error 'Simulated registry setup failure' }
    if ($script:Registry.FailCleanup -and $script:Registry.Writes -gt 1) { Write-Error 'Simulated registry cleanup failure' }
    $script:Registry.Exists = $true
    $script:Registry.Value = $Value
    $script:Registry.Kind = $Type
}
function Remove-ItemProperty {
    [CmdletBinding()]
    param([string] $LiteralPath, [string] $Name)
    if ($LiteralPath -ne 'HKLM:\SYSTEM\CurrentControlSet\Control\Terminal Server' -or $Name -ne 'AllowRemoteRPC') { throw 'Unexpected registry removal.' }
    $script:Registry.Removes++
    if ($script:Registry.FailCleanup) { Write-Error 'Simulated registry cleanup failure' }
    $script:Registry.Exists = $false
}

foreach ($original in @(
    @{ Exists = $false; Value = $null; Kind = 'DWord' },
    @{ Exists = $true; Value = 0; Kind = 'DWord' },
    @{ Exists = $true; Value = 1; Kind = 'DWord' },
    @{ Exists = $true; Value = '%UNEXPANDED%'; Kind = 'ExpandString' }
)) {
    foreach ($actionThrows in $false, $true) {
        $script:Registry = New-MockRegistry @original
        $script:RegistryActionThrows = $actionThrows
        $caught = $false
        try {
            Invoke-WithCiRemoteRpc -Action {
                if (-not $script:Registry.Exists -or $script:Registry.Value -ne 1 -or $script:Registry.Kind -ne 'DWord') { throw 'Remote RPC was not enabled for the check.' }
                if ($script:RegistryActionThrows) { throw 'Simulated network check failure' }
            }
        }
        catch {
            if ($_.Exception.Message -ne 'Simulated network check failure') { throw }
            $caught = $true
        }
        if ($caught -ne $actionThrows) { throw 'Network check failure did not propagate.' }
        if ($script:Registry.Exists -ne $original.Exists -or ($original.Exists -and ($script:Registry.Value -ne $original.Value -or $script:Registry.Kind -ne $original.Kind))) { throw 'The original registry value and type were not restored.' }
        if ($script:Registry.Closed -ne 1) { throw 'The registry snapshot handle was left open.' }
        if ($original.Exists -and $original.Value -eq 1 -and $script:Registry.Writes -ne 0) { throw 'Already enabled Remote RPC was rewritten unnecessarily.' }
    }
}
$script:Registry = New-MockRegistry -Exists $true -Value 0
$script:Registry.FailSetup = $true
$script:RegistryActionRan = $false
$caught = $false
try { Invoke-WithCiRemoteRpc -Action { $script:RegistryActionRan = $true } }
catch { $caught = $_.Exception.Message -eq 'Simulated registry setup failure' }
if (-not $caught -or $script:RegistryActionRan -or $script:Registry.Writes -ne 1 -or $script:Registry.Removes -ne 0) { throw 'Failed registry setup ran checks or attempted cleanup of an unchanged setting.' }
$script:Registry = New-MockRegistry -Exists $true -Value 0
$script:Registry.FailCleanup = $true
$caught = $false
try { Invoke-WithCiRemoteRpc -Action { $null = 1 } }
catch { $caught = $_.Exception.Message -eq 'Simulated registry cleanup failure' }
if (-not $caught) { throw 'Registry cleanup failure was silently ignored.' }
Write-Host 'PASS: Remote RPC settings are restored after successful or failed checks; setup and cleanup failures are visible.'

$analyzerPath = Join-Path $PSScriptRoot 'Invoke-Analyzer.ps1'
$analyzerAst = [System.Management.Automation.Language.Parser]::ParseFile($analyzerPath, [ref] $tokens, [ref] $errors)
if ($errors.Count -gt 0) { throw $errors[0] }
$definition = $analyzerAst.Find({
    param($Node)
    $Node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $Node.Name -eq 'Initialize-ScriptAnalyzer'
}, $true)
if ($null -eq $definition) { throw 'The analyzer initialization helper is missing.' }
. ([scriptblock]::Create($definition.Extent.Text))
$script:AnalyzerAvailable = $true
$script:InstallCalls = 0
$script:ImportCalls = 0
$script:FailInstall = $false
function Get-Module {
    [CmdletBinding()]
    param([string] $Name, [switch] $ListAvailable)
    if ($Name -ne 'PSScriptAnalyzer' -or -not $ListAvailable) { throw 'Unexpected analyzer lookup.' }
    if ($script:AnalyzerAvailable) { return [pscustomobject]@{ Name = $Name } }
}
function Install-Module {
    [CmdletBinding()]
    param([string] $Name, [string] $Repository, [string] $Scope, [switch] $Force)
    if ($Name -ne 'PSScriptAnalyzer' -or $Repository -ne 'PSGallery' -or $Scope -ne 'CurrentUser' -or -not $Force) { throw 'Analyzer installation must be explicit and noninteractive.' }
    $script:InstallCalls++
    if ($script:FailInstall) { Write-Error 'Simulated module installation failure' }
}
function Import-Module {
    [CmdletBinding()]
    param([string] $Name)
    if ($Name -ne 'PSScriptAnalyzer') { throw 'Unexpected analyzer import.' }
    $script:ImportCalls++
}
function Set-PSRepository {
    [CmdletBinding()]
    param([string] $Name, [string] $InstallationPolicy)
    throw ('Analyzer setup must not change {0} trust to {1}.' -f $Name, $InstallationPolicy)
}
Initialize-ScriptAnalyzer
if ($script:InstallCalls -ne 0 -or $script:ImportCalls -ne 1) { throw 'An installed analyzer was reinstalled or not imported.' }
$script:AnalyzerAvailable = $false
Initialize-ScriptAnalyzer
if ($script:InstallCalls -ne 1 -or $script:ImportCalls -ne 2) { throw 'A missing analyzer was not installed and imported.' }
$script:FailInstall = $true
$caught = $false
try { Initialize-ScriptAnalyzer }
catch { $caught = $_.Exception.Message -eq 'Simulated module installation failure' }
if (-not $caught -or $script:ImportCalls -ne 2) { throw 'Analyzer installation failure was ignored.' }
Write-Host 'PASS: analyzer initialization supports existing and missing modules without modifying repository trust.'
