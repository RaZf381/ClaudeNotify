# ClaudeNotify uninstaller. Removes only settings entries and deployments whose
# event IDs, canonical paths, manifests, and owned-file hashes validate.
param(
    [switch]$WhatIf,
    [switch]$RestoreBackup
)

. (Join-Path (Split-Path $PSScriptRoot -Parent) 'install\settings_helpers.ps1')
$InstallRoot = Join-Path $env:LOCALAPPDATA 'ClaudeNotify'
$ClaudeDir = Join-Path $env:USERPROFILE '.claude'
$SettingsPath = Join-Path $ClaudeDir 'settings.json'

function Write-Status {
    param([string]$Message,[string]$Status='INFO')
    $color=switch($Status){'SUCCESS'{'Green'}'ERROR'{'Red'}'WARNING'{'Yellow'}default{'White'}}
    Write-Host "[$Status] $Message" -ForegroundColor $color
}

function Get-OwnedHookPaths {
    param([string]$Root)
    $paths=@()
    foreach($deployment in @(Get-ClaudeNotifyOwnedDeployments -InstallRoot $Root)){
        $paths+=Join-Path $deployment 'scripts\claulenotify-hook.js'
    }
    return $paths
}

function Test-HookIsOurs {
    param($Entry,[string]$EventName,[string[]]$Paths)
    if(-not $Entry.id -or $Entry.id -cne "claulenotify-$EventName"){return $false}
    foreach($inner in @($Entry.hooks)){
        if($inner.type -cne 'command' -or -not $inner.command){continue}
        foreach($path in $Paths){
            $pattern='^("[^"]+"|node)\s+"'+[regex]::Escape($path)+'"$'
            if($inner.command -match $pattern){return $true}
        }
    }
    return $false
}

function Remove-HookReferences {
    param([string]$Path,[string[]]$OwnedPaths)
    try{$settings=Read-ClaudeSettings -Path $Path}catch{Write-Status 'Could not parse settings.json; settings and deployments were left unchanged.' 'ERROR';return $false}
    if(-not $settings.hooks){return $true}
    if($settings.hooks -isnot [System.Management.Automation.PSCustomObject]){Write-Status 'hooks is not an object; settings and deployments were left unchanged.' 'ERROR';return $false}
    $newHooks=[ordered]@{};$changed=$false
    foreach($prop in $settings.hooks.PSObject.Properties){
        if($null -ne $prop.Value -and $prop.Value -isnot [array]){Write-Status "hooks.$($prop.Name) is not an array; settings and deployments were left unchanged." 'ERROR';return $false}
        $kept=@()
        foreach($entry in @($prop.Value)){
            if(Test-HookIsOurs -Entry $entry -EventName $prop.Name -Paths $OwnedPaths){$changed=$true}else{$kept+=$entry}
        }
        if($kept.Count -gt 0){$newHooks[$prop.Name]=$kept}
    }
    if(-not $changed){return $true}
    $map=ConvertTo-ClaudeSettingsMap $settings
    if($newHooks.Count){$map['hooks']=[PSCustomObject]$newHooks}else{$map.Remove('hooks')}
    try{$copy=Write-ClaudeSettingsAtomic -Path $Path -Settings ([PSCustomObject]$map) -Backup -BackupLabel 'pre_uninstall';Write-Status "ClaudeNotify hooks removed; verified safety backup: $copy" 'SUCCESS';return $true}
    catch{Write-Status "Settings update failed; deployments were left intact: $($_.Exception.Message)" 'ERROR';return $false}
}

function Restore-ClaudeNotifyHooksFromBackup {
    param([string]$Path,[string[]]$OwnedPaths)
    $backup=Get-ChildItem -LiteralPath (Split-Path $Path -Parent) -Filter 'settings.json.claulenotify_backup_*' -File -ErrorAction SilentlyContinue | Sort-Object Name -Descending | Select-Object -First 1
    if(-not $backup){throw 'No ClaudeNotify settings backup was found.'}
    $current=Read-ClaudeSettings -Path $Path
    $saved=Read-ClaudeSettings -Path $backup.FullName
    if(($current.hooks -and $current.hooks -isnot [System.Management.Automation.PSCustomObject]) -or ($saved.hooks -and $saved.hooks -isnot [System.Management.Automation.PSCustomObject])){throw 'Cannot safely restore hook entries because a hooks value is not an object.'}
    $hookMap=[ordered]@{}
    $eventNames=@('Stop','StopFailure','PermissionRequest','Notification')
    $all=@($eventNames)
    if($current.hooks){$all+=@($current.hooks.PSObject.Properties | ForEach-Object {$_.Name})}
    if($saved.hooks){$all+=@($saved.hooks.PSObject.Properties | ForEach-Object {$_.Name})}
    foreach($event in @($all | Select-Object -Unique)){
        $entries=@();if($current.hooks -and $current.hooks.PSObject.Properties[$event]){$entries=@($current.hooks.$event)}
        $entries=@($entries | Where-Object {-not (Test-HookIsOurs -Entry $_ -EventName $event -Paths $OwnedPaths)})
        if($saved.hooks -and $saved.hooks.PSObject.Properties[$event]){
            foreach($entry in @($saved.hooks.$event)){if(Test-HookIsOurs -Entry $entry -EventName $event -Paths $OwnedPaths){$entries+=$entry}}
        }
        if($entries.Count){$hookMap[$event]=$entries}
    }
    $map=ConvertTo-ClaudeSettingsMap $current
    if($hookMap.Count){$map['hooks']=[PSCustomObject]$hookMap}else{$map.Remove('hooks')}
    $null=Write-ClaudeSettingsAtomic -Path $Path -Settings ([PSCustomObject]$map) -Backup -BackupLabel 'pre_restore'
    return $backup.FullName
}

function Test-SettingsReferencesPath {
    param($Settings,[string]$HookPath)
    if(-not $Settings.hooks){return $false}
    foreach($event in $Settings.hooks.PSObject.Properties){foreach($entry in @($event.Value)){foreach($inner in @($entry.hooks)){if($inner.command -and $inner.command.IndexOf($HookPath,[StringComparison]::OrdinalIgnoreCase)-ge 0){return $true}}}}
    return $false
}

Write-Host ''
Write-Host '========================================' -ForegroundColor Cyan
Write-Host '  ClaudeNotify Uninstallation' -ForegroundColor Cyan
Write-Host '========================================' -ForegroundColor Cyan
Write-Host ''
$ownedPaths=@(Get-OwnedHookPaths -Root $InstallRoot)
$ownedDeployments=@(Get-ClaudeNotifyOwnedDeployments -InstallRoot $InstallRoot)
if(Test-Path -LiteralPath $SettingsPath -PathType Leaf){
    try{$preflight=Read-ClaudeSettings -Path $SettingsPath;Assert-ClaudeNotifyReferencesVerified -Settings $preflight -InstallRoot $InstallRoot -OwnedHookPaths $ownedPaths}
    catch{Write-Status "Refusing to change settings or deployment because ownership could not be verified: $($_.Exception.Message)" 'ERROR';exit 1}
}
if($WhatIf){
    Write-Status 'WHATIF MODE - No changes will be made' 'INFO'
    Write-Host "  Settings: $SettingsPath"
    Write-Host '  ClaudeNotify-owned deployments verified by manifest and file hashes:'
    foreach($deployment in $ownedDeployments){Write-Host "    $deployment"}
    Write-Host '  Unrelated hooks, settings, files, and unverified directories will be preserved.'
    exit 0
}

$settingsOk=$true
if(Test-Path -LiteralPath $SettingsPath -PathType Leaf){
    if($RestoreBackup){
        try{$backupPath=Restore-ClaudeNotifyHooksFromBackup -Path $SettingsPath -OwnedPaths $ownedPaths;Write-Status "Restored ClaudeNotify hook entries only from $backupPath; unrelated current settings were preserved." 'SUCCESS'}
        catch{Write-Status "Safe hook restoration failed: $($_.Exception.Message)" 'ERROR';$settingsOk=$false}
    } else {$settingsOk=Remove-HookReferences -Path $SettingsPath -OwnedPaths $ownedPaths}
} elseif($RestoreBackup){
    Write-Status 'Cannot merge a settings backup because settings.json does not exist; no deployment files were removed.' 'ERROR';$settingsOk=$false
} else {Write-Status 'No settings.json found.' 'INFO'}
if(-not $settingsOk){exit 1}
$currentSettings=Read-ClaudeSettings -Path $SettingsPath
$anyError=$false
foreach($deployment in $ownedDeployments){
    $hook=Join-Path $deployment 'scripts\claulenotify-hook.js'
    if(Test-SettingsReferencesPath -Settings $currentSettings -HookPath $hook){Write-Status "Keeping deployment still referenced by settings: $deployment" 'WARNING';continue}
    if($deployment -eq $InstallRoot){
        # Legacy layout: validate its manifest, then remove only the fixed owned files.
        if(-not (Test-ClaudeNotifyInstallManifest -InstallDir $InstallRoot)){continue}
        $scriptsPath=Join-Path $InstallRoot 'scripts'
        if(Test-Path -LiteralPath $scriptsPath -PathType Container){if((Get-Item -LiteralPath $scriptsPath -Force).Attributes -band [IO.FileAttributes]::ReparsePoint){Write-Status "Refusing legacy scripts reparse point; files preserved: $scriptsPath" 'ERROR';$anyError=$true;continue}}
        $ownedFiles=@('scripts\claulenotify-hook.js','notification_engine.js','package.json','.claulenotify-manifest.json')
        foreach($relative in $ownedFiles){$file=Join-Path $InstallRoot $relative;if(Test-Path -LiteralPath $file -PathType Leaf){$item=Get-Item -LiteralPath $file -Force;if($item.Attributes -band [IO.FileAttributes]::ReparsePoint){Write-Status "Preserving reparse-point file: $file" 'WARNING';$anyError=$true;continue};Remove-Item -LiteralPath $file -Force -ErrorAction Stop}}
        $scripts=Join-Path $InstallRoot 'scripts';if(Test-Path -LiteralPath $scripts -PathType Container){try{Remove-Item -LiteralPath $scripts -Force -ErrorAction Stop}catch{}}
        try{Remove-Item -LiteralPath $InstallRoot -Force -ErrorAction Stop}catch{Write-Status "Leaving legacy directory with unrelated files: $InstallRoot" 'INFO'}
    } else {
        try{$null=Remove-ClaudeNotifyOwnedDeployment -DeploymentDir $deployment;Write-Status "Removed verified ClaudeNotify version: $deployment" 'SUCCESS'}
        catch{Write-Status "Could not remove verified deployment; files were preserved where ownership/hash checks failed: $($_.Exception.Message)" 'ERROR';$anyError=$true}
    }
}
if($anyError){Write-Status 'Uninstallation completed with errors; inspect messages above.' 'WARNING';exit 1}
Write-Status 'ClaudeNotify hooks and verified owned deployments were removed.' 'SUCCESS'
Write-Status 'Unrelated settings and files were preserved.' 'INFO'
exit 0
