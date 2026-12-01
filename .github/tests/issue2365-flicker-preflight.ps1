param([string]$GuestScript = '.github/tests/issue2365-production-guest.ps1')
$ErrorActionPreference='Stop'
function Get-ReservedWrites([System.Management.Automation.Language.Ast]$Ast) {
    $protected = @(Get-Variable | Where-Object { ($_.Options -band [System.Management.Automation.ScopedItemOptions]::ReadOnly) -or ($_.Options -band [System.Management.Automation.ScopedItemOptions]::Constant) } | ForEach-Object Name)
    # Host is constant even when this check runs in a different PowerShell edition.
    $protected += @('Host','HOME','PID','PSVersionTable','PSHOME','true','false','null','ExecutionContext')
    $writes=$Ast.FindAll({
        param($node)
        $node -is [System.Management.Automation.Language.AssignmentStatementAst] -or
        $node -is [System.Management.Automation.Language.ParameterAst] -or
        $node -is [System.Management.Automation.Language.ForEachStatementAst]
    },$true)
    foreach($node in $writes) {
        $target=$null
        if($node -is [System.Management.Automation.Language.AssignmentStatementAst]){$target=$node.Left}
        elseif($node -is [System.Management.Automation.Language.ParameterAst]){$target=$node.Name}
        else{$target=$node.Variable}
        if($target -is [System.Management.Automation.Language.VariableExpressionAst] -and $protected -contains $target.VariablePath.UserPath){
            '{0}:{1} writes 2' -f $target.Extent.StartLineNumber,$target.Extent.StartColumnNumber,$target.VariablePath.UserPath
        }
    }
}
$tokens=$null;$errors=$null
$ast=[System.Management.Automation.Language.Parser]::ParseFile((Resolve-Path $GuestScript).Path,[ref]$tokens,[ref]$errors)
if($errors.Count){throw ($errors|Out-String)}
$fixture=[System.Management.Automation.Language.Parser]::ParseInput('function T($host) { $HOST=1; foreach($PID in 1){} }',[ref]$tokens,[ref]$errors)
if(@(Get-ReservedWrites $fixture).Count -ne 3){throw 'Reserved-variable checker failed its negative control'}
$violations=@(Get-ReservedWrites $ast)
if($violations.Count){throw ($violations -join [Environment]::NewLine)}
# Verify real Windows PowerShell, UI Automation constructor and the exact native helper.
Add-Type -AssemblyName UIAutomationClient,UIAutomationTypes
$condition=[System.Windows.Automation.PropertyCondition]::new([System.Windows.Automation.AutomationElement]::NameProperty,'ChildFolder')
if($condition.Value -ne 'ChildFolder'){throw 'UI Automation condition mismatch'}
$definition=@($ast.FindAll({param($n) $n -is [System.Management.Automation.Language.StringConstantExpressionAst] -and $n.Value -match 'public static class BandProbe'},$true))
if($definition.Count -ne 1){throw 'Expected exactly one BandProbe definition'}
Add-Type -TypeDefinition $definition[0].Value -ErrorAction Stop
if(-not ([BandProbe+FlickerSampler].GetMethod('FinishPixels'))){throw 'Flicker pixel sampler missing'}
if(-not [BandProbe]::VerifyStripCapture()){throw 'GDI strip capture failed positive control'}
Write-Host 'FLICKER_PREFLIGHT_PASS: reserved writes, Windows PowerShell, UIA constructor, native helper compilation'
