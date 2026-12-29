#Requires -Version 5.1
<#
.SYNOPSIS
    Exercises dashboard scheduling and RDP file generation without UI, network,
    credentials on the machine, or starting Remote Desktop.
#>
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '', Justification = 'Test doubles accept the real functions parameters at UI and dispatch boundaries.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidOverwritingBuiltInCmdlets', '', Justification = 'Scoped Start-Process test doubles prevent real Remote Desktop windows from opening.')]
[CmdletBinding()]
param()
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$passed = 0

function Import-SelectedFunction {
    param([string] $Path, [string[]] $Names)
    $tokens = $null
    $errors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($Path, [ref] $tokens, [ref] $errors)
    if ($errors.Count) { throw ($errors.Message -join '; ') }
    $functions = @($ast.FindAll({ param($node) $node -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $false))
    foreach ($name in $Names) {
        $definition = @($functions | Where-Object { $_.Name -eq $name })
        if ($definition.Count -ne 1) { throw ('Expected one definition of {0}.' -f $name) }
        Set-Item -Path ('Function:script:{0}' -f $name) -Value ([scriptblock]::Create($definition[0].Body.Extent.Text.TrimStart('{').TrimEnd('}')))
    }
}

Import-SelectedFunction -Path (Join-Path $root 'SharedRdp-Dashboard.ps1') -Names @(
    'Get-FormKey', 'Update-FormIdentity', 'Get-FormRequest', 'Test-SameRequestCredential', 'Start-Check',
    'Complete-Check', 'Remove-RejectedSecret', 'Start-Watch', 'Start-RdpSession', 'Remove-CompletedRdpFiles',
    'Test-RequestCredentialCurrent', 'Test-SelectionCurrent', 'Test-AutoRecheck',
    'Invoke-Connect', 'Invoke-Watch', 'Invoke-Ask', 'Complete-Ask', 'Update-AskBanner',
    'Invoke-Lookup', 'Complete-Lookup', 'Get-LookupFailureText'
)
Import-SelectedFunction -Path (Join-Path $root 'Connect-SharedRdp.ps1') -Names @(
    'Split-HostPort', 'Format-MstscHost', 'Test-SignInRejected', 'Get-RdpConnectionLines', 'New-RdpConnectionFile',
    'Test-IsLocalName', 'Get-NetbiosGuess'
)

function Assert-True {
    param([bool] $Condition, [string] $Message)
    if (-not $Condition) { throw $Message }
}
function Test-Case {
    param([string] $Name, [scriptblock] $Body)
    & $Body
    $script:passed++
    Write-Host ('  ok    {0}' -f $Name)
}
function New-Request {
    param([int] $Revision, [string] $Machine = 'LAB-07')
    $secret = New-Object System.Security.SecureString
    $secret.AppendChar('x')
    $secret.MakeReadOnly()
    $credential = New-Object System.Management.Automation.PSCredential -ArgumentList 'tester', $secret
    return [pscustomobject]@{
        Key = ('{0}|tester' -f $Machine).ToLowerInvariant(); Host = $Machine; QueryHost = $Machine; Account = 'tester'
        Credential = $credential; Settings = @{ CheckingAs = 'tester' }; Target = [pscustomobject]@{ Name = $Machine }
        PasswordRevision = $Revision
    }
}
function Reset-State {
    $script:Latest = @{}
    $script:Current = $null
    $script:ClientMaps = @{}
    $script:Watch = $null
    $script:CheckTask = $null
    $script:AskTask = $null
    $script:LookupTask = $null
    $script:QueuedRequest = $null
    $script:Secrets = @{}
    $script:SecretRevisions = @{}
    $script:PasswordRevision = 1
    $script:FormIdentity = 'lab-07|tester'
    $script:Options = @{ Refresh = 30; Idle = 5; Busy = @(); AskTimeout = 60 }
    $script:StartedChecks = 0
    $script:BannerText = ''
    $script:BannerOwner = $null
    $script:BannerBlock = $null
    $script:BannerContext = $null
    $script:ConfirmAnswer = $false
    $script:ConfirmMessages = New-Object System.Collections.Generic.List[string]
    $script:TypedPassword = 'x'
    $passBox = [pscustomobject]@{ ClearCount = 0 }
    $passBox | Add-Member -MemberType ScriptMethod -Name Clear -Value {
        $this.ClearCount++
        $script:TypedPassword = ''
        $script:PasswordRevision++
    }
    $passBox | Add-Member -MemberType ScriptMethod -Name Focus -Value { return $true }
    $passBox | Add-Member -MemberType ScriptProperty -Name SecurePassword -Value {
        $copy = New-Object System.Security.SecureString
        foreach ($letter in $script:TypedPassword.ToCharArray()) { $copy.AppendChar($letter) }
        return $copy
    }
    $hostBox = [pscustomobject]@{ Text = 'LAB-07' }
    $hostBox | Add-Member -MemberType ScriptMethod -Name Focus -Value { return $true }
    $script:ui = @{ HostBox = $hostBox; UserBox = @{ Text = 'tester' }; PassBox = $passBox; BannerText = @{ Text = '' } }
}
# The tested functions are real; their UI and work dispatch boundaries are inert.
function Get-DefaultRdpPath { return $null }
function Show-Banner {
    param([string] $Text, [string] $Kind, [switch] $Transient, [string] $ActionText, [scriptblock] $Action, $Context, $Owner)
    $script:BannerText = $Text
    $script:ui.BannerText.Text = $Text
    $script:BannerBlock = $Action
    $script:BannerContext = $Context
    $script:BannerOwner = $Owner
}
function Set-Busy { param([bool] $On, [string] $HostName) }
function Show-Result { }
function Update-Recent { param($Request, $Result) }
function Update-Actions { }
function Update-Footer { }
function Update-PassHint { }
function Write-UiLog { param([string] $Text) }
function Test-WatchCondition { param($Request, $Result) }
function Get-CheckingIdentity { param([System.Management.Automation.PSCredential] $Credential) return 'test' }
function ConvertTo-TargetCredential { param([System.Management.Automation.PSCredential] $Credential, [string] $ComputerName) return $Credential }
function Confirm-RdpConnection {
    param([string] $Message)
    $script:ConfirmMessages.Add($Message)
    return $script:ConfirmAnswer
}
function Start-Background {
    param([string] $Name, [string] $Script, [hashtable] $Arguments, [scriptblock] $OnDone, $Context)
    $script:StartedChecks++
    return @{ Context = $Context }
}

Write-Host 'Dashboard regression checks (no UI or network)'
Test-Case 'repeated reads of an unchanged form reuse one remembered password' {
    Reset-State
    $first = Get-FormRequest
    $second = Get-FormRequest
    Assert-True ([object]::ReferenceEquals($first.Credential.Password, $second.Credential.Password)) 'An unchanged form created another password snapshot.'
    Assert-True ([object]::ReferenceEquals($script:Secrets[$first.Key], $first.Credential.Password)) 'The cache no longer holds the running check password.'
}
Test-Case 'selecting the running check supersedes an older queued selection' {
    Reset-State
    $request = New-Request -Revision 1
    $script:CheckTask = @{ Context = @{ Request = $request; Shown = $true } }
    $script:QueuedRequest = New-Request -Revision 1 -Machine 'LAB-08'
    Start-Check -Request (New-Request -Revision 1)
    Assert-True ($null -eq $script:QueuedRequest) 'An obsolete queued selection still takes over the dashboard.'
    Assert-True ($script:StartedChecks -eq 0) 'A duplicate background check started.'
}
Test-Case 'a rejected password is never retried from the queue' {
    Reset-State
    $request = New-Request -Revision 1
    $script:QueuedRequest = New-Request -Revision 1
    Complete-Check -Output ([pscustomobject]@{ Ok = $true; Value = [pscustomobject]@{ Status = 'Unknown'; ErrorCode = 1326 } }) -Context @{ Request = $request; Shown = $true }
    Assert-True ($script:StartedChecks -eq 0) 'The rejected credential was retried.'
}
Test-Case 'a corrected queued password is checked after the old password fails' {
    Reset-State
    $request = New-Request -Revision 1
    $corrected = New-Request -Revision 2
    $script:PasswordRevision = 2
    $script:Secrets[$corrected.Key] = $corrected.Credential.Password
    $script:SecretRevisions[$corrected.Key] = 2
    $script:QueuedRequest = $corrected
    Complete-Check -Output ([pscustomobject]@{ Ok = $true; Value = [pscustomobject]@{ Status = 'Unknown'; ErrorCode = 1326 } }) -Context @{ Request = $request; Shown = $true }
    Assert-True ($script:StartedChecks -eq 1) 'The corrected request was lost.'
    Assert-True ($script:ui.PassBox.ClearCount -eq 0) 'The corrected password was erased by the old check.'
    Assert-True ([object]::ReferenceEquals($script:Secrets[$corrected.Key], $corrected.Credential.Password)) 'The corrected remembered password was removed.'
}
Test-Case 'a successful manual check refreshes the watched credential' {
    Reset-State
    $old = New-Request -Revision 1
    $new = New-Request -Revision 2
    $script:Watch = @{ Request = $old; NextAt = Get-Date }
    Complete-Check -Output ([pscustomobject]@{ Ok = $true; Value = [pscustomobject]@{ Status = 'InUse'; ErrorCode = $null } }) -Context @{ Request = $new; Shown = $false }
    Assert-True ([object]::ReferenceEquals($script:Watch.Request, $new)) 'Watching still uses the old credential.'
}
Test-Case 'a stale banner cannot restart watching a rejected sign-in' {
    Reset-State
    $request = New-Request -Revision 1
    $script:Latest[$request.Key] = [pscustomobject]@{ ErrorCode = 1326 }
    Start-Watch -Request $request
    Assert-True ($null -eq $script:Watch) 'The failed sign-in was scheduled again.'
}
Test-Case 'a later success does not let an old banner reuse an obsolete password' {
    Reset-State
    $old = New-Request -Revision 1
    $new = New-Request -Revision 2
    $script:Secrets[$new.Key] = $new.Credential.Password
    $script:SecretRevisions[$new.Key] = 2
    $script:Latest[$new.Key] = [pscustomobject]@{ ErrorCode = $null }
    Start-Watch -Request $old
    Assert-True ($null -eq $script:Watch) 'An old banner restarted watching with the obsolete password.'
    Start-Watch -Request $new
    Assert-True ([object]::ReferenceEquals($script:Watch.Request, $new)) 'The current remembered password could not be watched.'
}
Test-Case 'changing machine or account cannot reuse the visible password for another identity' {
    foreach ($field in @('HostBox', 'UserBox')) {
        Reset-State
        $original = Get-FormRequest
        $script:ui[$field].Text = 'another'
        $request = Get-FormRequest
        Assert-True ($null -eq $request) ('Changing {0} reused the old password.' -f $field)
        Assert-True ($script:TypedPassword -eq '') 'The visible password was not cleared.'
        Assert-True ([object]::ReferenceEquals($script:Secrets[$original.Key], $original.Credential.Password)) 'The original identity lost its remembered password.'
        $script:ui.HostBox.Text = 'LAB-07'
        $script:ui.UserBox.Text = 'tester'
        $restored = Get-FormRequest
        Assert-True ([object]::ReferenceEquals($restored.Credential.Password, $original.Credential.Password)) 'Returning to an identity did not reuse its own remembered password.'
    }
}
Test-Case 'invalid machine syntax is reported before a request is built' {
    Reset-State
    $script:ui.HostBox.Text = 'LAB-07:0'
    $request = Get-FormRequest
    Assert-True ($null -eq $request) 'An invalid RDP port was accepted.'
    Assert-True ([bool] $script:BannerText) 'The invalid machine did not get an explanation.'
}
Test-Case 'the result panel cannot launch a previous machine while editing or checking' {
    Reset-State
    $request = New-Request -Revision 1
    $script:Current = @{ Request = $request; Result = @{ Status = 'Free' } }
    $script:Latest[$request.Key] = $script:Current.Result
    $script:StartedSessions = 0
    function Start-RdpSession { param($Request) $script:StartedSessions++ }
    $script:ui.HostBox.Text = 'LAB-08'
    Invoke-Connect
    $script:ui.HostBox.Text = 'LAB-07'
    $script:CheckTask = @{ Context = @{ Request = $request; Shown = $true } }
    Invoke-Connect
    Assert-True ($script:StartedSessions -eq 0) 'A previous result launched during an edit or a check.'
    $script:CheckTask = $null
    Invoke-Connect
    Assert-True ($script:StartedSessions -eq 1) 'The selected result could not launch.'
}
Test-Case 'auto refresh cannot resend a password replaced while another check ran' {
    Reset-State
    $request = New-Request -Revision 1
    $script:Current = @{ Request = $request; Result = @{ ErrorCode = 0 } }
    $script:ui.AutoBox = @{ IsChecked = $true }
    $script:Secrets[$request.Key] = $request.Credential.Password
    Assert-True (Test-AutoRecheck) 'A current password could not be used.'
    $script:Secrets[$request.Key] = (New-Request -Revision 2).Credential.Password
    Assert-True (-not (Test-AutoRecheck)) 'A superseded password could be retried.'
}
Test-Case 'unknown status requires confirmation, including a stale notification link' {
    Reset-State
    $request = New-Request -Revision 1
    $script:StartedSessions = 0
    function Start-RdpSession { param($Request) $script:StartedSessions++ }
    Invoke-Connect -Request $request
    Assert-True ($script:StartedSessions -eq 0 -and $script:ConfirmMessages.Count -eq 1) 'A machine with no check result connected without confirmation.'
    $script:Latest[$request.Key] = [pscustomobject]@{ Status = 'Unknown'; Session = $null }
    Invoke-Connect -Request $request
    Assert-True ($script:StartedSessions -eq 0 -and $script:ConfirmMessages.Count -eq 2) 'An obsolete free notification bypassed the newest unknown status.'
    $script:ConfirmAnswer = $true
    Invoke-Connect -Request $request
    Assert-True ($script:StartedSessions -eq 1) 'An explicitly confirmed unknown connection did not start.'
}
Test-Case 'a takeover countdown cannot replace a newer notification banner' {
    Reset-State
    $context = @{ Request = New-Request -Revision 1 }
    $script:AskTask = @{ Context = $context }
    $script:AskDeadline = (Get-Date).AddSeconds(30)
    $script:AskUser = 'tester'
    $script:BannerOwner = $context
    Update-AskBanner
    Assert-True ($script:ui.BannerText.Text -like 'Asked tester*') 'The owning takeover countdown was not updated.'
    $notification = { 'notification action' }
    Show-Banner -Text 'LAB-08 is free.' -Kind Good -ActionText 'Connect' -Action $notification
    Update-AskBanner
    Assert-True ($script:ui.BannerText.Text -eq 'LAB-08 is free.') 'The countdown overwrote a newer banner.'
    Assert-True ([object]::ReferenceEquals($script:BannerBlock, $notification)) 'The newer notification action changed.'
}
Test-Case 'a delayed takeover approval cannot open a machine after another was selected' {
    Reset-State
    $request = New-Request -Revision 1
    $script:Secrets[$request.Key] = $request.Credential.Password
    $script:Current = @{ Request = (New-Request -Revision 1 -Machine 'LAB-08'); Result = @{ Session = @{ SessionId = 3; User = 'tester' } } }
    $script:StartedSessions = 0
    function Start-RdpSession { param($Request) $script:StartedSessions++ }
    $context = @{ Request = $request; SessionId = 3; User = 'tester' }
    Complete-Ask -Output ([pscustomobject]@{ Ok = $true; Value = 6 }) -Context $context
    Assert-True ($script:StartedSessions -eq 0) 'The delayed approval opened the old machine automatically.'
    Assert-True ($script:BannerText -like '*LAB-07*' -and [object]::ReferenceEquals($script:BannerContext, $request)) 'The follow-up action lost its original target.'
    & $script:BannerBlock $script:BannerContext
    Assert-True ($script:StartedSessions -eq 0 -and $script:ConfirmMessages.Count -eq 1) 'The follow-up action bypassed unknown-status confirmation.'
}
Test-Case 'a reused session ID or newly busy session requires a fresh decision' {
    Reset-State
    $request = New-Request -Revision 1
    $script:Secrets[$request.Key] = $request.Credential.Password
    $time = Get-Date
    $session = @{ SessionId = 3; User = 'tester'; LogonTime = $time.AddSeconds(5) }
    $script:Current = @{ Request = $request; Result = @{ Status = 'InUse'; Session = $session } }
    $context = @{ Request = $request; SessionId = 3; User = 'tester'; LogonTime = $time; Status = 'InUse' }
    $script:StartedSessions = 0
    function Start-RdpSession { param($Request) $script:StartedSessions++ }
    Complete-Ask -Output ([pscustomobject]@{ Ok = $true; Value = 6 }) -Context $context
    Assert-True ($script:StartedSessions -eq 0) 'A new sign-in inherited the earlier approval.'
    $session.LogonTime = $time
    $script:Current.Result.Status = 'Busy'
    Complete-Ask -Output ([pscustomobject]@{ Ok = $true; Value = 6 }) -Context $context
    Assert-True ($script:StartedSessions -eq 0) 'The approval bypassed a new busy process.'
}
Test-Case 'a takeover approval for the unchanged session still opens its machine' {
    Reset-State
    $request = New-Request -Revision 1
    $script:Secrets[$request.Key] = $request.Credential.Password
    $script:Current = @{ Request = $request; Result = @{ Session = @{ SessionId = 3; User = 'tester' } } }
    $script:StartedSessions = 0
    function Start-RdpSession { param($Request) $script:StartedSessions++ }
    Complete-Ask -Output ([pscustomobject]@{ Ok = $true; Value = 6 }) -Context @{ Request = $request; SessionId = 3; User = 'tester' }
    Assert-True ($script:StartedSessions -eq 1) 'The current session approval no longer opens Remote Desktop.'
}
Test-Case 'a lookup finishing after its password was replaced cannot overwrite newer client data' {
    Reset-State
    $old = New-Request -Revision 1
    $new = New-Request -Revision 2
    $script:Secrets[$new.Key] = $new.Credential.Password
    $entry = @{ Map = @{ 3 = 'new result' }; Error = '' }
    $script:ClientMaps[$new.Key] = $entry
    Complete-Lookup -Output ([pscustomobject]@{ Ok = $true; Value = @{ 3 = 'obsolete result' } }) -Request $old
    Assert-True ([object]::ReferenceEquals($script:ClientMaps[$new.Key], $entry)) 'An obsolete lookup replaced the current client map.'
    Assert-True ($script:BannerText -eq '') 'An obsolete lookup replaced the current banner.'
}
Test-Case 'ask and lookup actions cannot retry a superseded credential' {
    Reset-State
    $old = New-Request -Revision 1
    $new = New-Request -Revision 2
    $script:Secrets[$new.Key] = $new.Credential.Password
    $script:Current = @{ Request = $old; Result = @{ Session = @{ SessionId = 3; User = 'tester' } } }
    Invoke-Ask
    Invoke-Lookup
    Assert-True ($script:StartedChecks -eq 0) 'An action dispatched a superseded password.'
}
Test-Case 'view-only launch preserves a custom Remote Desktop port' {
    Reset-State
    $request = New-Request -Revision 1 -Machine 'LAB-07:3390'
    $request.QueryHost = 'LAB-07'
    $script:Current = @{ Request = $request; Result = @{ Session = @{ SessionId = 3 } } }
    $script:ShadowArguments = ''
    function Start-Process {
        param([string] $FilePath, [string] $ArgumentList, [string] $ErrorAction)
        $script:ShadowArguments = $ArgumentList
    }
    Invoke-Watch
    Assert-True ($script:ShadowArguments -like '/v:LAB-07:3390 /shadow:3*') 'The view-only client lost the custom RDP port.'
}
Test-Case 'RDP preferences retain display settings and remove saved credentials and target identity' {
    $request = [pscustomobject]@{ Host = '2001:db8::7'; Account = 'LAB-07\tester' }
    $lines = @(Get-RdpConnectionLines -Request $request -TemplateLines @(
        'screen mode id:i:2', 'full address:s:OLD', 'alternate full address:s:OLD', 'username:s:old',
        'domain:s:OLD', 'password 51:b:deadbeef', 'password:s:old-password', 'redirectclipboard:i:1'
    ))
    Assert-True ($lines.Count -eq 4) ('Unexpected RDP settings: {0}' -f ($lines -join ', '))
    Assert-True ($lines -contains 'screen mode id:i:2') 'Display preference was lost.'
    Assert-True ($lines -contains 'redirectclipboard:i:1') 'Device preference was lost.'
    Assert-True ($lines -contains 'full address:s:[2001:db8::7]') 'IPv6 target was not formatted.'
    Assert-True ($lines -contains 'username:s:LAB-07\tester') 'Requested account was not written.'
}
Test-Case 'RDP values cannot inject another settings line' {
    foreach ($request in @(
        [pscustomobject]@{ Host = "LAB-07`r`nfull address:s:other"; Account = 'tester' },
        [pscustomobject]@{ Host = 'LAB-07'; Account = "tester`r`nremoteapplicationmode:i:1" }
    )) {
        $rejected = $false
        try { $null = Get-RdpConnectionLines -Request $request }
        catch { $rejected = $true }
        Assert-True $rejected 'A multiline RDP value was accepted.'
    }
}
Test-Case 'separate launches get separate connection files' {
    Reset-State
    $script:TempRdpFiles = New-Object System.Collections.ArrayList
    $script:LaunchedFiles = New-Object System.Collections.Generic.List[string]
    function Start-Process {
        param([string] $FilePath, [string] $ArgumentList, [string] $ErrorAction, [switch] $PassThru)
        $script:LaunchedFiles.Add($ArgumentList.Trim('"'))
        $process = [pscustomobject]@{ HasExited = $false }
        $process | Add-Member -MemberType ScriptMethod -Name Dispose -Value { }
        return $process
    }
    try {
        Start-RdpSession -Request ([pscustomobject]@{ Host = 'LAB-07'; Account = 'first' })
        Start-RdpSession -Request ([pscustomobject]@{ Host = 'LAB-07'; Account = 'second' })
        Assert-True ($script:LaunchedFiles.Count -eq 2) ('Expected two launches; {0}' -f $script:BannerText)
        Assert-True ($script:LaunchedFiles[0] -ne $script:LaunchedFiles[1]) 'Two launches overwrite one connection file.'
        Assert-True ((Get-Content -LiteralPath $script:LaunchedFiles[0]) -contains 'username:s:LAB-07\first') 'The first connection account was overwritten.'
        Assert-True ((Get-Content -LiteralPath $script:LaunchedFiles[1]) -contains 'username:s:LAB-07\second') 'The second connection account is missing.'
        Remove-CompletedRdpFiles
        Assert-True (Test-Path -LiteralPath $script:LaunchedFiles[0]) 'An active client lost its connection file.'
        $script:TempRdpFiles[0].Process.HasExited = $true
        Remove-CompletedRdpFiles
        Assert-True (-not (Test-Path -LiteralPath $script:LaunchedFiles[0])) 'An exited client connection file was not cleaned up.'
        Assert-True (Test-Path -LiteralPath $script:LaunchedFiles[1]) 'Cleaning an exited client removed another clients file.'
    }
    finally {
        foreach ($entry in $script:TempRdpFiles) { Remove-Item -LiteralPath $entry.Path -Force -ErrorAction SilentlyContinue }
    }
}
Test-Case 'a failed client launch removes its unused connection file' {
    Reset-State
    $script:TempRdpFiles = New-Object System.Collections.ArrayList
    $script:FailedLaunchFile = ''
    function Start-Process {
        param([string] $FilePath, [string] $ArgumentList, [string] $ErrorAction, [switch] $PassThru)
        $script:FailedLaunchFile = $ArgumentList.Trim('"')
        throw 'The test client could not start.'
    }
    Start-RdpSession -Request ([pscustomobject]@{ Host = 'LAB-07'; Account = 'tester' })
    Assert-True ([bool] $script:FailedLaunchFile) 'The launch boundary was not reached.'
    Assert-True (-not (Test-Path -LiteralPath $script:FailedLaunchFile)) 'The failed launch left its unused connection file.'
}
Write-Host ('All {0} dashboard regression checks passed.' -f $passed)
