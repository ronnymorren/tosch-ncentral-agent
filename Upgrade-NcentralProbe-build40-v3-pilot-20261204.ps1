# Single-pilot source. Existing LOCAL Windows probes only, with an existing healthy .40 host agent.
# Readable file execution under the existing policy. No IEX, encoded executable payload or reboot.
# NCKEY contains vendor activation-key DATA, never executable code. It is not written to our files.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidatePattern('^[A-Za-z0-9_.-]{1,63}$')][string]$ExpectedComputer,
    [Parameter(Mandatory)][ValidatePattern('^[A-Za-z0-9_.-]{1,63}$')][string]$ExpectedDnsName,
    [Parameter(Mandatory)][ValidatePattern('^[A-Za-z0-9 _./-]{1,100}$')][string]$ExpectedSerial,
    [Parameter(Mandatory)][ValidatePattern('^[A-Fa-f0-9-]{36}$')][string]$ExpectedUuid,
    [Parameter(Mandatory)][ValidatePattern('^[A-Za-z0-9 _./-]{1,100}$')][string]$ExpectedBoard,
    [Parameter(Mandatory)][ValidatePattern('^[A-Fa-f0-9-]{36}$')][string]$ExpectedMachineGuid,
    [Parameter(Mandatory)][ValidatePattern('^\d+$')][string]$ExpectedProbeApp,
    [Parameter(Mandatory)][ValidatePattern('^\d+$')][string]$ExpectedAgentApp
)
$ErrorActionPreference='Stop'
$ProgressPreference='SilentlyContinue'
$target='2026.4.1.40'
$probeRoot='C:\Program Files (x86)\N-able Technologies\Windows Software Probe'
$agentRoot='C:\Program Files (x86)\N-able Technologies\Windows Agent'
$expectedHash='7dd8961e7c32e96c7eb01b86a0b5b9a76104cd53bf84ea3b57cc1e29e0a87e6f'
$expectedBytes=128003504
$work='C:\ProgramData\Tosch\ProbePilot40v3-20261204'
$run=$null
$key=$env:NCKEY
$env:NCKEY=$null
$installerArgs=$null
$started=$false
$exitCode=$null
$stage='Preflight'
$before=$null
$after=$null
$result=[ordered]@{
    Status='ProbePilotFailed';Stage=$stage;Computer=$env:COMPUTERNAME
    ProbeApp=$ExpectedProbeApp;AgentApp=$ExpectedAgentApp;InstallerStarted=$false
    InstallerExitCode=$null;RebootRequired=$false;BootUnchanged=$null
    VersionBefore=$null;VersionAfter=$null;ProbeState=$null;ProbeExit=$null
    HostAgentHealthy=$false;ProbeTypePreserved=$false;ServiceConfigurationPreserved=$false
    NoRebootCommandIssued=$true;Reason='Pilot incomplete; do not repeat installation.'
}
function Read-SafeXml([string]$path){
    $item=Get-Item -LiteralPath $path
    if($item.Attributes -band [IO.FileAttributes]::ReparsePoint){throw 'ConfigurationReparsePoint'}
    $settings=[Xml.XmlReaderSettings]::new()
    $settings.DtdProcessing=[Xml.DtdProcessing]::Prohibit
    $settings.XmlResolver=$null
    $reader=[Xml.XmlReader]::Create($path,$settings)
    try{$doc=[Xml.XmlDocument]::new();$doc.XmlResolver=$null;$doc.Load($reader);return ,$doc}
    finally{$reader.Dispose()}
}
function Read-ConfiguredServer($xml){
    $value=[string]$xml.ApplianceConfig.URL
    # This vendor configuration field is base64-serialized URL DATA on the pilot device.
    # Decode only as data and parse a URI; never execute its contents.
    if($value -notmatch '://'){
        if($value -notmatch '^[A-Za-z0-9+/]+=*$'){throw 'UnsupportedServerData'}
        $value=[Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($value))
    }
    $uri=[uri]$value
    if(!$uri.IsAbsoluteUri -or $uri.Host -ine 'ncod691.n-able.com' -or
       $uri.Scheme -cne 'https' -or $uri.Port -ne 443 -or $uri.UserInfo){throw 'WrongServerBinding'}
    return $uri.Host
}
function Read-State {
    if([Security.Principal.WindowsIdentity]::GetCurrent().User.Value -cne 'S-1-5-18'){throw 'SystemRequired'}
    $computer=Get-CimInstance Win32_ComputerSystem -OperationTimeoutSec 20
    $bios=Get-CimInstance Win32_BIOS -OperationTimeoutSec 20
    $product=Get-CimInstance Win32_ComputerSystemProduct -OperationTimeoutSec 20
    $board=Get-CimInstance Win32_BaseBoard -OperationTimeoutSec 20
    $machine=(Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Cryptography').MachineGuid
    if($env:COMPUTERNAME -cne $ExpectedComputer -or $computer.DNSHostName -cne $ExpectedDnsName -or
       $bios.SerialNumber.Trim() -cne $ExpectedSerial -or $product.UUID -cne $ExpectedUuid -or
       $board.SerialNumber.Trim() -cne $ExpectedBoard -or $machine -cne $ExpectedMachineGuid){throw 'PhysicalIdentityMismatch'}
    $px=Read-SafeXml ($probeRoot+'\config\ApplianceConfig.xml')
    $ax=Read-SafeXml ($agentRoot+'\config\ApplianceConfig.xml')
    if([string]$px.ApplianceConfig.ApplianceID -cne $ExpectedProbeApp -or
       [string]$ax.ApplianceConfig.ApplianceID -cne $ExpectedAgentApp){throw 'ApplianceIdentityMismatch'}
    $server=Read-ConfiguredServer $px
    if([string]$px.ApplianceConfig.DeployType -ine 'local_windows'){throw 'LocalProbeRequired'}
    $services=@{}
    foreach($name in @('Windows Software Probe Service','Windows Software Probe Maintenance Service',
                       'Windows Software Probe Syslog Service','Windows Agent Service','PME.Agent.PmeService')){
        $s=Get-CimInstance Win32_Service -Filter ("Name='"+$name+"'") -OperationTimeoutSec 20
        if(!$s){throw 'RequiredServiceMissing'}
        $services[$name]=[pscustomobject]@{State=[string]$s.State;Exit=[int]$s.ExitCode;Start=[string]$s.StartMode;Account=[string]$s.StartName}
    }
    $pmeService=Get-CimInstance Win32_Service -Filter "Name='PME.Agent.PmeService'" -OperationTimeoutSec 20
    $path=$pmeService.PathName.Trim()
    $pmeExe=if($path.StartsWith([string][char]34)){$path.Split([char]34)[1]}else{([regex]::Match($path,'^(.+?\.exe)(?:\s|$)')).Groups[1].Value}
    if(!$pmeExe -or !(Test-Path -LiteralPath $pmeExe)){throw 'PmeExecutableMissing'}
    $pmeVersion=(Get-Item -LiteralPath $pmeExe).VersionInfo.FileVersion.Trim()
    if($pmeVersion -notmatch '^\d+(\.\d+){3}$' -or [version]$pmeVersion -lt [version]'2.14.4.5829'){throw 'PmeCompatibilityUnverified'}
    $agentVersion=(Get-Item -LiteralPath ($agentRoot+'\bin\agent.exe')).VersionInfo.FileVersion.Trim()
    $probeVersion=(Get-Item -LiteralPath ($probeRoot+'\bin\wsp.exe')).VersionInfo.FileVersion.Trim()
    [pscustomobject]@{
        Computer=$env:COMPUTERNAME;DnsName=[string]$computer.DNSHostName;Serial=$bios.SerialNumber.Trim()
        Uuid=[string]$product.UUID;Board=$board.SerialNumber.Trim();MachineGuid=[string]$machine
        ProbeApp=$ExpectedProbeApp;AgentApp=$ExpectedAgentApp;ProbeVersion=$probeVersion;AgentVersion=$agentVersion
        Server=$server;ProbeType='local_windows';PmeVersion=$pmeVersion;Services=$services
        BootUtc=(Get-CimInstance Win32_OperatingSystem -OperationTimeoutSec 20).LastBootUpTime.ToUniversalTime().ToString('o')
        ObservedUtc=[datetime]::UtcNow.ToString('o')
    }
}
function Assert-InstallerIdle {
    if(@(Get-Process WindowsAgentSetup,WindowsProbeSetup -ErrorAction SilentlyContinue).Count){throw 'OtherSetupRunning'}
    $mutex=$null;$held=$false
    try{
        try{$mutex=[Threading.Mutex]::OpenExisting('Global\_MSIExecute')}catch [Threading.WaitHandleCannotBeOpenedException]{}
        if($mutex){$held=$mutex.WaitOne(0);if(!$held){throw 'WindowsInstallerBusy'}}
    }finally{if($held){$mutex.ReleaseMutex()};if($mutex){$mutex.Dispose()}}
}
function Write-Phase([string]$phase){
    $value=[ordered]@{Phase=$phase;ObservedUtc=[datetime]::UtcNow.ToString('o');ProbeApp=$ExpectedProbeApp}
    if($null -ne $exitCode){$value['InstallerExitCode']=$exitCode}
    $json=$value|ConvertTo-Json -Compress
    if($run){[IO.File]::WriteAllText(($run+'\phase.json'),$json)}
    Write-Output $json
}
try{
    if(!$key -or $key -notmatch '^[A-Za-z0-9+/]+=*$'){throw 'ActivationKeyRequired'}
    $parts=[Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($key)).Split('|')
    if($parts.Count -lt 4){throw 'ActivationKeyFormat'}
    $address=if($parts[0] -match '://'){$parts[0]}else{'https://'+$parts[0]}
    $keyServer=[uri]$address
    if(!$keyServer.IsAbsoluteUri -or $keyServer.Host -ine 'ncod691.n-able.com' -or
       $keyServer.UserInfo -or $parts[1] -cne $ExpectedProbeApp){throw 'WrongProbeKey'}
    $parts=$null;$address=$null
    $before=Read-State
    if($before.AgentVersion -cne $target -or $before.Services['Windows Agent Service'].State -cne 'Running' -or
       $before.Services['Windows Agent Service'].Exit -ne 0 -or $before.Services['PME.Agent.PmeService'].State -cne 'Running' -or
       $before.ProbeVersion -cne '2026.4.1.38' -or
       $before.Services['Windows Software Probe Service'].State -cne 'Stopped' -or
       $before.Services['Windows Software Probe Service'].Exit -ne 1067 -or
       $before.Services['Windows Software Probe Maintenance Service'].State -cne 'Running' -or
       $before.Services['Windows Software Probe Maintenance Service'].Exit -ne 0 -or
       $before.Services['Windows Software Probe Syslog Service'].Start -cne 'Manual'){throw 'PilotBaselineChanged'}
    foreach($name in @('Windows Software Probe Service','Windows Software Probe Maintenance Service','Windows Software Probe Syslog Service')){
        if($before.Services[$name].Account -cne 'LocalSystem'){throw 'PilotServiceAccountChanged'}
    }
    Assert-InstallerIdle
    foreach($parent in @('C:\ProgramData','C:\ProgramData\Tosch')){
        if(!(Test-Path -LiteralPath $parent)){[void][IO.Directory]::CreateDirectory($parent)}
        if((Get-Item -LiteralPath $parent -Force).Attributes -band [IO.FileAttributes]::ReparsePoint){throw 'WorkspaceParentReparsePoint'}
    }
    # A prior workspace is a permanent one-attempt tombstone, including an unknown outcome.
    if(Test-Path -LiteralPath $work){throw 'PriorPilotAttemptOrWorkspaceExists'}
    [void][IO.Directory]::CreateDirectory($work)
    & icacls.exe $work '/inheritance:r' '/grant:r' '*S-1-5-18:(OI)(CI)F' '*S-1-5-32-544:(OI)(CI)F' | Out-Null
    if($LASTEXITCODE -ne 0){throw 'WorkspacePermissions'}
    $run=$work
    $marker=[IO.File]::Open(($run+'\once.json'),[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None)
    try{
        $data=[Text.Encoding]::UTF8.GetBytes((@{ProbeApp=$ExpectedProbeApp;Target=$target;ReservedAt=[datetime]::UtcNow.ToString('o');MaximumAttempts=1}|ConvertTo-Json -Compress))
        $marker.Write($data,0,$data.Length)
    }finally{$marker.Dispose()}
    [IO.File]::WriteAllText(($run+'\before.json'),($before|ConvertTo-Json -Depth 10))
    Write-Phase 'ProbePreflightVerified'
    $result.VersionBefore=$before.ProbeVersion
    $stage='Download';$result.Stage=$stage
    $installer=$run+'\WindowsProbeSetup.exe'
    & curl.exe '--fail' '--silent' '--show-error' '--location' '--max-redirs' '0' '--connect-timeout' '30' '--max-time' '600' '--output' $installer 'https://ncod691.n-able.com/download/2026.4.1.40/winnt/N-central/WindowsProbeSetup.exe'
    if($LASTEXITCODE -ne 0){throw 'SingleProbeDownloadFailed'}
    $stage='ValidateInstaller';$result.Stage=$stage
    $result['InstallerSizeMatches']=(Get-Item -LiteralPath $installer).Length -eq $expectedBytes
    $result['InstallerHashMatches']=(Get-FileHash -LiteralPath $installer -Algorithm SHA256).Hash -ieq $expectedHash
    if(!$result.InstallerSizeMatches -or !$result.InstallerHashMatches){throw 'InstallerIntegrity'}
    $sig=Get-AuthenticodeSignature -LiteralPath $installer
    $result['InstallerSignatureValid']=$sig.Status -eq 'Valid'
    $result['InstallerPublisherMatches']=$sig.SignerCertificate.Subject -match '(?i)(?:^|,\s*)O="?N-ABLE TECHNOLOGIES LTD"?(?:,|$)'
    $result['InstallerBuildMatches']=(Get-Item -LiteralPath $installer).VersionInfo.FileVersion.Trim() -ceq '2026.4.10040'
    if(!$result.InstallerSignatureValid -or !$result.InstallerPublisherMatches -or !$result.InstallerBuildMatches){throw 'InstallerSignatureOrBuild'}
    $current=Read-State
    if($current.AgentVersion -cne $before.AgentVersion -or $current.Services['Windows Agent Service'].State -cne 'Running' -or
       $current.Services['Windows Agent Service'].Exit -ne 0 -or $current.Services['PME.Agent.PmeService'].State -cne 'Running' -or
       $current.ProbeVersion -cne $before.ProbeVersion -or $current.BootUtc -cne $before.BootUtc -or
       $current.Services['Windows Software Probe Service'].State -cne 'Stopped'){throw 'ChangedDuringDownload'}
    Assert-InstallerIdle
    Write-Phase 'ProbeInstallerVerified'
    $stage='Launch';$result.Stage=$stage
    $installerArgs='/silent /v'+[char]34+' /qn AGENTACTIVATIONKEY='+$key+' REBOOT=ReallySuppress '+[char]34
    $process=Start-Process -FilePath $installer -ArgumentList $installerArgs -PassThru -WindowStyle Hidden
    $started=$true;$result.InstallerStarted=$true
    $key=$null;$installerArgs=$null
    [IO.File]::WriteAllText(($run+'\installer-pid.txt'),[string]$process.Id)
    Write-Phase 'ProbeInstallerStarted'
    if(!$process.WaitForExit(900000)){throw 'InstallerDeadlineUnknownDoNotRepeat'}
    $process.Refresh();$exitCode=[int]$process.ExitCode
    [IO.File]::WriteAllText(($run+'\installer-exit.txt'),[string]$exitCode)
    $result.InstallerExitCode=$exitCode;$result.RebootRequired=$exitCode -eq 3010
    Write-Phase 'ProbeInstallerExited'
    if($exitCode -notin @(0,3010)){throw 'KnownInstallerFailure'}
    $stage='Postcheck';$result.Stage=$stage
    $watch=[Diagnostics.Stopwatch]::StartNew();$healthy=$false
    do{
        try{
            $after=Read-State
            $healthy=$after.ProbeVersion -ceq $target -and $after.AgentVersion -ceq $before.AgentVersion -and
                $after.Services['Windows Agent Service'].State -ceq 'Running' -and
                $after.Services['Windows Agent Service'].Exit -eq 0 -and
                $after.Services['PME.Agent.PmeService'].State -ceq 'Running' -and
                $after.Services['Windows Software Probe Service'].State -ceq 'Running' -and
                $after.Services['Windows Software Probe Service'].Exit -eq 0 -and
                $after.Services['Windows Software Probe Maintenance Service'].State -ceq 'Running' -and
                $after.Services['Windows Software Probe Maintenance Service'].Exit -eq 0
            if($healthy){break}
        }catch [IO.IOException]{}catch [Xml.XmlException]{}
        Start-Sleep -Seconds 10
    }while($watch.Elapsed.TotalMinutes -lt 10)
    if(!$healthy){throw 'ProbeLocalVerificationIncomplete'}
    $configPreserved=$true
    foreach($name in $before.Services.Keys){
        if($before.Services[$name].Start -cne $after.Services[$name].Start -or
           $before.Services[$name].Account -cne $after.Services[$name].Account){$configPreserved=$false}
    }
    if(!$configPreserved){throw 'ServiceConfigurationChanged'}
    $result.VersionAfter=$after.ProbeVersion
    $result.ProbeState=$after.Services['Windows Software Probe Service'].State
    $result.ProbeExit=$after.Services['Windows Software Probe Service'].Exit
    $result.BootUnchanged=$after.BootUtc -ceq $before.BootUtc
    $result.HostAgentHealthy=$after.AgentVersion -ceq $before.AgentVersion
    $result.ProbeTypePreserved=$after.ProbeType -ceq $before.ProbeType
    $result.ServiceConfigurationPreserved=$configPreserved
    [IO.File]::WriteAllText(($run+'\after.json'),($after|ConvertTo-Json -Depth 10))
    if(!$result.BootUnchanged){throw 'UnexpectedBootDuringPilot'}
    $result.Status=if($exitCode -eq 3010){'ProbePendingReboot'}else{'ProbeLocalVerifiedWaitCloud'}
    $result.Reason='Independent local and native probe ID/customer/site/status checks still required. No restart issued.'
}catch{
    $knownFailureCodes=@('ConfigurationReparsePoint','UnsupportedServerData','WrongServerBinding','SystemRequired','PhysicalIdentityMismatch','ApplianceIdentityMismatch','LocalProbeRequired','RequiredServiceMissing','PmeExecutableMissing','PmeCompatibilityUnverified','OtherSetupRunning','WindowsInstallerBusy','ActivationKeyRequired','ActivationKeyFormat','WrongProbeKey','PilotBaselineChanged','PilotServiceAccountChanged','WorkspaceParentReparsePoint','PriorPilotAttemptOrWorkspaceExists','WorkspacePermissions','SingleProbeDownloadFailed','InstallerIntegrity','InstallerSignatureOrBuild','ChangedDuringDownload','InstallerDeadlineUnknownDoNotRepeat','KnownInstallerFailure','ProbeLocalVerificationIncomplete','ServiceConfigurationChanged','UnexpectedBootDuringPilot')
    $result['FailureCode']=if($_.Exception.Message -cin $knownFailureCodes){$_.Exception.Message}else{'UnclassifiedError'}
    $result['FailureType']=$_.Exception.GetType().Name
    $result.Status=if($started -and $null -eq $exitCode){'ProbeUnknownInstallerOutcome'}elseif($started){'ProbeVerificationIncomplete'}else{'ProbeRefusedBeforeInstaller'}
    $result.Stage=$stage
    $result.Reason='Pilot stopped. Inspect saved evidence; never kill, reboot or start another installer.'
}finally{
    $key=$null;$parts=$null;$installerArgs=$null;$env:NCKEY=$null
    $result.InstallerStarted=$started;$result.InstallerExitCode=$exitCode
    if($after){$result.VersionAfter=$after.ProbeVersion}
    $result['ObservedUtc']=[datetime]::UtcNow.ToString('o')
    $json=$result|ConvertTo-Json -Compress
    if($run){[IO.File]::WriteAllText(($run+'\result.json'),$json)}
    Write-Output $json
}
if($result.Status -eq 'ProbeLocalVerifiedWaitCloud'){exit 0}
if($result.Status -eq 'ProbePendingReboot'){exit 3010}
exit 1
