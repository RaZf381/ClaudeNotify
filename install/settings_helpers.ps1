# Shared settings operations for the installer, uninstaller, and isolated tests.
function Read-ClaudeSettings {
    param([Parameter(Mandatory=$true)][string]$Path)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return [ordered]@{} }
    $raw = [System.IO.File]::ReadAllText($Path, [System.Text.Encoding]::UTF8)
    if ($raw.Length -gt 0 -and $raw[0] -eq [char]0xFEFF) { $raw = $raw.Substring(1) }
    try { $parsed = ConvertFrom-Json -InputObject $raw -ErrorAction Stop }
    catch { throw 'Existing settings.json is invalid JSON; it was left unchanged.' }
    if ($null -eq $parsed -or $parsed -isnot [System.Management.Automation.PSCustomObject]) {
        throw 'Existing settings.json must contain a JSON object; it was left unchanged.'
    }
    return $parsed
}

function ConvertTo-ClaudeSettingsMap {
    param([Parameter(Mandatory=$true)]$Object)
    $map = [ordered]@{}
    foreach ($property in $Object.PSObject.Properties) { $map[$property.Name] = $property.Value }
    return ,$map
}

function Merge-ClaudeNotifySettings {
    param([Parameter(Mandatory=$true)]$Settings, [Parameter(Mandatory=$true)][string]$NodeExe, [Parameter(Mandatory=$true)][string]$HookPath)
    $result = ConvertTo-ClaudeSettingsMap $Settings
    $hookMap = [ordered]@{}
    if ($Settings.hooks) {
        if ($Settings.hooks -isnot [System.Management.Automation.PSCustomObject]) { throw 'The hooks setting must be a JSON object; settings were left unchanged.' }
        foreach ($property in $Settings.hooks.PSObject.Properties) { $hookMap[$property.Name] = $property.Value }
    }
    foreach ($event in @('Stop','StopFailure','PermissionRequest','Notification')) {
        $entries = @()
        if ($hookMap.Contains($event)) {
            if ($null -ne $hookMap[$event] -and $hookMap[$event] -isnot [array]) { throw "hooks.$event must be an array; settings were left unchanged." }
            $entries = @($hookMap[$event])
        }
        $expectedId = "claulenotify-$event"
        $expectedCommand = '"' + $NodeExe + '" "' + $HookPath + '"'
        $ownedPattern = '^("[^"]+"|node)\s+"' + [regex]::Escape($HookPath) + '"$'
        $ownedEntries = @($entries | Where-Object {
            $_.id -ceq $expectedId -and $_.hooks -and @($_.hooks | Where-Object { $_.type -ceq 'command' -and $_.command -match $ownedPattern }).Count -gt 0
        })
        if ($ownedEntries.Count -eq 0) {
            $entries += [PSCustomObject]@{
                id = $expectedId
                matcher = '.*'
                hooks = @([PSCustomObject]@{ type='command'; command=$expectedCommand; timeout=10; async=$true })
            }
        } else {
            foreach ($entry in $ownedEntries) {
                foreach ($inner in @($entry.hooks)) {
                    if ($inner.type -ceq 'command' -and $inner.command -match $ownedPattern) {
                        $inner.command = $expectedCommand
                        if ($null -eq $inner.PSObject.Properties['async']) { $inner | Add-Member -NotePropertyName async -NotePropertyValue $true }
                        else { $inner.async = $true }
                    }
                }
            }
        }
        $hookMap[$event] = $entries
    }
    $result['hooks'] = [PSCustomObject]$hookMap
    return [PSCustomObject]$result
}

function Merge-ClaudeNotifyVersionSettings {
    param([Parameter(Mandatory=$true)]$Settings, [Parameter(Mandatory=$true)][string]$NodeExe, [Parameter(Mandatory=$true)][string]$HookPath, [string[]]$OwnedHookPaths = @())
    $merged = ConvertTo-ClaudeSettingsMap $Settings
    $hooks = [ordered]@{}
    if ($Settings.hooks) {
        if ($Settings.hooks -isnot [System.Management.Automation.PSCustomObject]) { throw 'The hooks setting must be a JSON object; settings were left unchanged.' }
        foreach ($property in $Settings.hooks.PSObject.Properties) { $hooks[$property.Name] = $property.Value }
    }
    foreach ($event in @('Stop','StopFailure','PermissionRequest','Notification')) {
        $entries = @()
        if ($hooks.Contains($event)) {
            if ($null -ne $hooks[$event] -and $hooks[$event] -isnot [array]) { throw "hooks.$event must be an array; settings were left unchanged." }
            $entries = @($hooks[$event])
        }
        $kept = @($entries | Where-Object {
            $entry = $_; $owned = $false
            if ($entry.id -ceq "claulenotify-$event" -and $entry.hooks) {
                foreach ($inner in @($entry.hooks)) {
                    foreach ($knownPath in $OwnedHookPaths) {
                        $pattern = '^("[^"]+"|node)\s+"' + [regex]::Escape($knownPath) + '"$'
                        if ($inner.type -ceq 'command' -and $inner.command -match $pattern) { $owned = $true }
                    }
                }
            }
            -not $owned
        })
        $command = '"' + $NodeExe + '" "' + $HookPath + '"'
        $kept += [PSCustomObject]@{ id="claulenotify-$event"; matcher='.*'; hooks=@([PSCustomObject]@{ type='command'; command=$command; timeout=10; async=$true }) }
        $hooks[$event] = $kept
    }
    $merged['hooks'] = [PSCustomObject]$hooks
    return [PSCustomObject]$merged
}

function Write-ClaudeSettingsAtomic {
    param([Parameter(Mandatory=$true)][string]$Path, [Parameter(Mandatory=$true)]$Settings, [switch]$Backup, [string]$BackupLabel = 'backup')
    $directory = [System.IO.Path]::GetDirectoryName($Path)
    if (Test-Path -LiteralPath $directory -PathType Container) {
        $settingsDirectory = Get-Item -LiteralPath $directory -Force
        if (($settingsDirectory.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) { throw 'Refusing to write through a settings directory reparse point.' }
    } else { $null = New-Item -ItemType Directory -Path $directory -Force }
    $suffix = [Guid]::NewGuid().ToString('N')
    $temp = "$Path.tmp.$suffix"
    $replaceBackup = "$Path.replace.$suffix"
    $backupPath = $null
    try {
        if (Test-Path -LiteralPath $Path -PathType Leaf) {
            $settingsItem = Get-Item -LiteralPath $Path -Force
            if (($settingsItem.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) { throw 'Refusing to replace a settings file that is a reparse point.' }
        }
        if ($Backup -and (Test-Path -LiteralPath $Path -PathType Leaf)) {
            $backupPath = "$Path.$($BackupLabel)_$(Get-Date -Format 'yyyyMMdd_HHmmss')_$suffix"
            Copy-Item -LiteralPath $Path -Destination $backupPath -ErrorAction Stop
            $sourceHash = (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash
            $backupHash = (Get-FileHash -LiteralPath $backupPath -Algorithm SHA256).Hash
            if ($sourceHash -cne $backupHash) { throw 'Settings backup verification failed.' }
        }
        $json = ConvertTo-Json -InputObject $Settings -Depth 100
        $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
        [System.IO.File]::WriteAllText($temp, $json + "`n", $utf8NoBom)
        if (Test-Path -LiteralPath $Path -PathType Leaf) {
            [System.IO.File]::Replace($temp, $Path, $replaceBackup)
            if (Test-Path -LiteralPath $replaceBackup) { Remove-Item -LiteralPath $replaceBackup -Force -ErrorAction Stop }
        } else {
            [System.IO.File]::Move($temp, $Path)
        }
        return $backupPath
    } catch {
        if (Test-Path -LiteralPath $temp) { Remove-Item -LiteralPath $temp -Force -ErrorAction SilentlyContinue }
        $recovery = if (Test-Path -LiteralPath $replaceBackup) { " Replacement recovery file retained at $replaceBackup." } else { '' }
        throw "Settings write failed: $($_.Exception.Message).$recovery"
    }
}

function New-ClaudeSettingsBackup {
    param([Parameter(Mandatory=$true)][string]$Path, [string]$Label = 'claulenotify_backup')
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $null }
    $item = Get-Item -LiteralPath $Path -Force
    if (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) { throw 'Refusing to back up a settings reparse point.' }
    $suffix = [Guid]::NewGuid().ToString('N')
    $backup = "$Path.$($Label)_$(Get-Date -Format 'yyyyMMdd_HHmmss')_$suffix"
    Copy-Item -LiteralPath $Path -Destination $backup -ErrorAction Stop
    if ((Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash -cne (Get-FileHash -LiteralPath $backup -Algorithm SHA256).Hash) {
        throw "Settings backup verification failed: $backup"
    }
    return $backup
}

function Get-ClaudeNotifySha256Text {
    param([Parameter(Mandatory=$true)][string]$Text)
    $sha = [Security.Cryptography.SHA256]::Create()
    try { return ([BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($Text)))).Replace('-', '') }
    finally { $sha.Dispose() }
}

function Remove-ClaudeNotifySettings {
    param([Parameter(Mandatory=$true)]$Settings, [Parameter(Mandatory=$true)][string]$HookPath)
    $result = ConvertTo-ClaudeSettingsMap $Settings
    if ($null -eq $Settings.hooks) { return [PSCustomObject]$result }
    if ($Settings.hooks -isnot [System.Management.Automation.PSCustomObject]) { throw 'The hooks setting must be a JSON object; settings were left unchanged.' }
    $hookMap = [ordered]@{}
    foreach ($property in $Settings.hooks.PSObject.Properties) {
        $entries = @($property.Value)
        $expectedId = "claulenotify-$($property.Name)"
        $kept = @($entries | Where-Object {
            $expectedPathIsInvoked = $_.hooks -and @($_.hooks | Where-Object {
                $_.type -ceq 'command' -and $_.command -match ('^(?:"[^"]+"|node)\s+"' + [regex]::Escape($HookPath) + '"$')
            }).Count -gt 0
            -not ($_.id -ceq $expectedId -and $expectedPathIsInvoked)
        })
        if ($kept.Count -gt 0) { $hookMap[$property.Name] = $kept }
    }
    if ($hookMap.Count -gt 0) { $result['hooks'] = [PSCustomObject]$hookMap } else { $result.Remove('hooks') }
    return [PSCustomObject]$result
}

function Test-ClaudeNotifyInstallManifest {
    param([Parameter(Mandatory=$true)][string]$InstallDir)
    $manifestPath = Join-Path $InstallDir '.claulenotify-manifest.json'
    if (-not (Test-Path -LiteralPath $InstallDir -PathType Container) -or -not (Test-Path -LiteralPath $manifestPath -PathType Leaf)) { return $false }
    $directoryItem = Get-Item -LiteralPath $InstallDir -Force
    if (($directoryItem.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) { return $false }
    $manifestItem = Get-Item -LiteralPath $manifestPath -Force
    if (($manifestItem.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) { return $false }
    try {
        $manifest = ConvertFrom-Json -InputObject ([IO.File]::ReadAllText($manifestPath, [Text.Encoding]::UTF8)) -ErrorAction Stop
        return ($manifest.product -ceq 'ClaudeNotify' -and
                $manifest.installPath -ceq [IO.Path]::GetFullPath($InstallDir) -and
                $manifest.schemaVersion -eq 1)
    } catch { return $false }
}

function Get-ClaudeNotifyVersionInventory {
    param([Parameter(Mandatory=$true)][string]$Directory)
    if (-not (Test-Path -LiteralPath $Directory -PathType Container) -or ((Get-Item -LiteralPath $Directory -Force).Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw "Unsafe version directory: $Directory" }
    $scriptsDirectory=Join-Path $Directory 'scripts'
    if (-not (Test-Path -LiteralPath $scriptsDirectory -PathType Container) -or ((Get-Item -LiteralPath $scriptsDirectory -Force).Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw "Unsafe version scripts directory: $scriptsDirectory" }
    $inventory = [ordered]@{}
    foreach ($relative in @('package.json','notification_engine.js','scripts\claulenotify-hook.js')) {
        $path = Join-Path $Directory $relative
        if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { throw "Required deployment file is missing: $relative" }
        $item = Get-Item -LiteralPath $path -Force
        if (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) { throw "Refusing deployment file reparse point: $relative" }
        $inventory[$relative] = (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash.ToLowerInvariant()
    }
    return $inventory
}

function Write-ClaudeNotifyVersionManifest {
    param([Parameter(Mandatory=$true)][string]$StageDir, [Parameter(Mandatory=$true)][string]$FinalDir, [Parameter(Mandatory=$true)][string]$VersionId)
    $inventory = Get-ClaudeNotifyVersionInventory -Directory $StageDir
    $owned = @()
    foreach ($relative in @('package.json','notification_engine.js','scripts\claulenotify-hook.js')) {
        $owned += [PSCustomObject]@{ path=$relative; sha256=$inventory[$relative] }
    }
    $manifest = [PSCustomObject]@{
        product='ClaudeNotify'
        schemaVersion=2
        versionId=$VersionId
        installPath=[IO.Path]::GetFullPath($FinalDir)
        createdUtc=[DateTime]::UtcNow.ToString('o')
        ownedFiles=$owned
    }
    $manifestPath=Join-Path $StageDir '.claulenotify-manifest.json'
    $utf8NoBom=New-Object System.Text.UTF8Encoding($false)
    [IO.File]::WriteAllText($manifestPath,(ConvertTo-Json -InputObject $manifest -Depth 5) + "`n",$utf8NoBom)
}

function Test-ClaudeNotifyVersionManifest {
    param([Parameter(Mandatory=$true)][string]$VersionDir)
    try {
        if (-not (Test-Path -LiteralPath $VersionDir -PathType Container)) { return $false }
        $dirItem=Get-Item -LiteralPath $VersionDir -Force
        if ($dirItem.Attributes -band [IO.FileAttributes]::ReparsePoint) { return $false }
        $scriptsDir=Join-Path $VersionDir 'scripts'
        if (-not (Test-Path -LiteralPath $scriptsDir -PathType Container) -or ((Get-Item -LiteralPath $scriptsDir -Force).Attributes -band [IO.FileAttributes]::ReparsePoint)) { return $false }
        $manifestPath=Join-Path $VersionDir '.claulenotify-manifest.json'
        if (-not (Test-Path -LiteralPath $manifestPath -PathType Leaf)) { return $false }
        if ((Get-Item -LiteralPath $manifestPath -Force).Attributes -band [IO.FileAttributes]::ReparsePoint) { return $false }
        $manifest=ConvertFrom-Json -InputObject ([IO.File]::ReadAllText($manifestPath,[Text.Encoding]::UTF8)) -ErrorAction Stop
        if ($manifest.product -cne 'ClaudeNotify' -or $manifest.schemaVersion -ne 2 -or $manifest.versionId -cne [IO.Path]::GetFileName($VersionDir) -or $manifest.installPath -ine [IO.Path]::GetFullPath($VersionDir)) { return $false }
        $expected=@('package.json','notification_engine.js','scripts\claulenotify-hook.js')
        if (@($manifest.ownedFiles).Count -ne $expected.Count) { return $false }
        foreach ($relative in $expected) {
            $record=@($manifest.ownedFiles | Where-Object { $_.path -ceq $relative })
            if ($record.Count -ne 1 -or $record[0].sha256 -notmatch '^[a-f0-9]{64}$') { return $false }
            $file=Join-Path $VersionDir $relative
            if (-not (Test-Path -LiteralPath $file -PathType Leaf)) { return $false }
            if ((Get-Item -LiteralPath $file -Force).Attributes -band [IO.FileAttributes]::ReparsePoint) { return $false }
            if ((Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash.ToLowerInvariant() -cne $record[0].sha256) { return $false }
        }
        return $true
    } catch { return $false }
}

function Get-ClaudeNotifyOwnedDeployments {
    param([Parameter(Mandatory=$true)][string]$InstallRoot)
    $deployments=@()
    if (Test-Path -LiteralPath $InstallRoot) {
        if (-not (Test-Path -LiteralPath $InstallRoot -PathType Container)) { throw "Installation root is not a directory: $InstallRoot" }
        if ((Get-Item -LiteralPath $InstallRoot -Force).Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "Refusing installation root reparse point: $InstallRoot" }
    }
    $versions=Join-Path $InstallRoot 'versions'
    if (Test-Path -LiteralPath $versions -PathType Container) {
        $versionsItem=Get-Item -LiteralPath $versions -Force
        if ($versionsItem.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "Refusing versions directory reparse point: $versions" }
        foreach ($directory in Get-ChildItem -LiteralPath $versions -Directory -Force) {
            if (Test-ClaudeNotifyVersionManifest -VersionDir $directory.FullName) { $deployments += $directory.FullName }
        }
    }
    if (Test-ClaudeNotifyInstallManifest -InstallDir $InstallRoot) { $deployments += $InstallRoot }
    return $deployments
}

function Assert-ClaudeNotifyReferencesVerified {
    param([Parameter(Mandatory=$true)]$Settings,[Parameter(Mandatory=$true)][string]$InstallRoot,[string[]]$OwnedHookPaths=@())
    if(-not $Settings.hooks){return}
    if($Settings.hooks -isnot [Management.Automation.PSCustomObject]){throw 'hooks must be an object; ClaudeNotify references were not changed.'}
    $root=[IO.Path]::GetFullPath($InstallRoot).TrimEnd('\')+'\'
    foreach($event in $Settings.hooks.PSObject.Properties){
        foreach($entry in @($event.Value)){
            if($entry.id -cne "claulenotify-$($event.Name)"){continue}
            foreach($inner in @($entry.hooks)){
                if($inner.type -cne 'command' -or $inner.command -notmatch '^(?:"[^"]+"|node)\s+"([^"]+)"$'){continue}
                $path=$matches[1]
                $full=[IO.Path]::GetFullPath($path)
                if($full.StartsWith($root,[StringComparison]::OrdinalIgnoreCase) -and -not ($OwnedHookPaths | Where-Object {$_ -ieq $full})){throw "ClaudeNotify-like hook references an unverified installation path; settings were left unchanged: $full"}
            }
        }
    }
}

function Test-ClaudeNotifySettingsReferencesPath {
    param([Parameter(Mandatory=$true)]$Settings,[Parameter(Mandatory=$true)][string]$HookPath)
    if ($Settings.hooks -isnot [Management.Automation.PSCustomObject]) { return $false }
    foreach ($event in $Settings.hooks.PSObject.Properties) {
        foreach ($entry in @($event.Value)) {
            foreach ($inner in @($entry.hooks)) {
                if ($inner.type -ceq 'command' -and $inner.command -and $inner.command.IndexOf($HookPath,[StringComparison]::OrdinalIgnoreCase) -ge 0) { return $true }
            }
        }
    }
    return $false
}

function Remove-ClaudeNotifyOwnedDeployment {
    param([Parameter(Mandatory=$true)][string]$DeploymentDir)
    if (Test-ClaudeNotifyVersionManifest -VersionDir $DeploymentDir) {
        $manifest=ConvertFrom-Json -InputObject ([IO.File]::ReadAllText((Join-Path $DeploymentDir '.claulenotify-manifest.json'),[Text.Encoding]::UTF8)) -ErrorAction Stop
        foreach ($record in @($manifest.ownedFiles)) {
            $path=Join-Path $DeploymentDir $record.path
            if ((Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash.ToLowerInvariant() -cne $record.sha256) { throw "Owned file changed; preserving it: $path" }
        }
        foreach ($record in @($manifest.ownedFiles)) {
            $path=Join-Path $DeploymentDir $record.path
            Remove-Item -LiteralPath $path -Force -ErrorAction Stop
        }
        Remove-Item -LiteralPath (Join-Path $DeploymentDir '.claulenotify-manifest.json') -Force -ErrorAction Stop
        $scripts=Join-Path $DeploymentDir 'scripts'
        if (Test-Path -LiteralPath $scripts -PathType Container) { try { Remove-Item -LiteralPath $scripts -Force -ErrorAction Stop } catch {} }
        try { Remove-Item -LiteralPath $DeploymentDir -Force -ErrorAction Stop } catch {}
        return $true
    }
    return $false
}

function Remove-ClaudeNotifyObsoleteVersions {
    param([Parameter(Mandatory=$true)][string]$InstallRoot, [Parameter(Mandatory=$true)]$Settings, [string]$ActiveVersionDir, [int]$KeepCount = 3)
    $versions=Join-Path $InstallRoot 'versions'
    if (-not (Test-Path -LiteralPath $versions -PathType Container)) { return @() }
    $valid=@(Get-ChildItem -LiteralPath $versions -Directory -Force | Where-Object { Test-ClaudeNotifyVersionManifest -VersionDir $_.FullName } | Sort-Object Name -Descending)
    $referenced=@()
    if ($Settings.hooks -is [Management.Automation.PSCustomObject]) {
        foreach($event in $Settings.hooks.PSObject.Properties){
            foreach($entry in @($event.Value)){foreach($inner in @($entry.hooks)){
                if($inner.type -ceq 'command' -and $inner.command){foreach($directory in $valid){$hook=Join-Path $directory.FullName 'scripts\claulenotify-hook.js';if($inner.command.IndexOf($hook,[StringComparison]::OrdinalIgnoreCase)-ge 0){$referenced+=$directory.FullName}}}
            }}
        }
    }
    $keep=@($valid | Select-Object -First $KeepCount | ForEach-Object {$_.FullName})
    if($ActiveVersionDir){$keep+=$ActiveVersionDir}
    $keep+=$referenced
    $removed=@()
    foreach($directory in $valid){
        if($keep -contains $directory.FullName){continue}
        try { if(Remove-ClaudeNotifyOwnedDeployment -DeploymentDir $directory.FullName){$removed+=$directory.FullName} }
        catch { Write-Warning "Could not prune verified obsolete deployment; it remains at $($directory.FullName): $($_.Exception.Message)" }
    }
    return ,$removed
}

function Invoke-ClaudeNotifyVersionedInstallTransaction {
    param(
        [Parameter(Mandatory=$true)][string]$ProjectRoot,
        [Parameter(Mandatory=$true)][string]$InstallRoot,
        [Parameter(Mandatory=$true)][string]$SettingsPath,
        [Parameter(Mandatory=$true)]$Settings,
        [Parameter(Mandatory=$true)][string]$NodeExe,
        [scriptblock]$StageAction,
        [scriptblock]$DeployAction,
        [scriptblock]$SettingsAction,
        [scriptblock]$BackupAction,
        [scriptblock]$VerifyAction
    )
    $rootParent=[IO.Path]::GetDirectoryName($InstallRoot)
    if (-not (Test-Path -LiteralPath $rootParent -PathType Container)) { throw "Installation parent does not exist: $rootParent" }
    if ((Get-Item -LiteralPath $rootParent -Force).Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "Refusing installation through reparse-point parent: $rootParent" }
    if (Test-Path -LiteralPath $InstallRoot) {
        if (-not (Test-Path -LiteralPath $InstallRoot -PathType Container)) { throw "Installation root is not a directory: $InstallRoot" }
        if ((Get-Item -LiteralPath $InstallRoot -Force).Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "Refusing installation root reparse point: $InstallRoot" }
    }
    if ((Test-Path -LiteralPath $SettingsPath -PathType Leaf) -and ((Get-Item -LiteralPath $SettingsPath -Force).Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw 'Refusing to replace a settings file that is a reparse point.' }
    $settingsDirectory=[IO.Path]::GetDirectoryName($SettingsPath)
    if ((Test-Path -LiteralPath $settingsDirectory -PathType Container) -and ((Get-Item -LiteralPath $settingsDirectory -Force).Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw 'Refusing settings directory reparse point.' }
    $settingsExisted=Test-Path -LiteralPath $SettingsPath -PathType Leaf
    $originalSettings=Read-ClaudeSettings -Path $SettingsPath
    $originalHash=$null
    if ($settingsExisted) { $originalHash=(Get-FileHash -LiteralPath $SettingsPath -Algorithm SHA256).Hash }
    $oldDeployments=@(Get-ClaudeNotifyOwnedDeployments -InstallRoot $InstallRoot)
    $oldHookPaths=@()
    foreach($deployment in $oldDeployments){$oldHookPaths+= (Join-Path $deployment 'scripts\claulenotify-hook.js')}
    Assert-ClaudeNotifyReferencesVerified -Settings $originalSettings -InstallRoot $InstallRoot -OwnedHookPaths $oldHookPaths

    $versions=Join-Path $InstallRoot 'versions'
    if (Test-Path -LiteralPath $versions) {
        if (-not (Test-Path -LiteralPath $versions -PathType Container) -or ((Get-Item -LiteralPath $versions -Force).Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw "Unsafe versions path: $versions" }
    }
    $installRootExisted=Test-Path -LiteralPath $InstallRoot
    $versionsExisted=Test-Path -LiteralPath $versions
    $versionId='v'+[DateTime]::UtcNow.ToString('yyyyMMddTHHmmssfffZ')+'-'+[Guid]::NewGuid().ToString('N')
    $finalDir=Join-Path $versions $versionId
    $stage=Join-Path $versions ('.stage.'+$versionId)
    if ((Test-Path -LiteralPath $finalDir) -or (Test-Path -LiteralPath $stage)) { throw 'Version deployment path collision.' }
    $hookPath=Join-Path $finalDir 'scripts\claulenotify-hook.js'
    $backupPath=$null
    $settingsCommitted=$false
    $merged=$null
    try {
        if (-not $installRootExisted) { $null=New-Item -ItemType Directory -Path $InstallRoot -ErrorAction Stop }
        if (-not $versionsExisted) { $null=New-Item -ItemType Directory -Path $versions -ErrorAction Stop }
        $null=New-Item -ItemType Directory -Path (Join-Path $stage 'scripts') -ErrorAction Stop
        if ($StageAction) { & $StageAction $stage }
        else {
            Copy-Item -LiteralPath (Join-Path $ProjectRoot 'src\hooks\claulenotify-hook.js') -Destination (Join-Path $stage 'scripts\claulenotify-hook.js') -ErrorAction Stop
            Copy-Item -LiteralPath (Join-Path $ProjectRoot 'src\notification_engine.js') -Destination (Join-Path $stage 'notification_engine.js') -ErrorAction Stop
            $pkg=@{name='claulenotify-installed';version='1.0.0';type='module';private=$true}|ConvertTo-Json
            [IO.File]::WriteAllText((Join-Path $stage 'package.json'),$pkg+"`n",(New-Object Text.UTF8Encoding($false)))
        }
        $null=Get-ClaudeNotifyVersionInventory -Directory $stage
        Write-ClaudeNotifyVersionManifest -StageDir $stage -FinalDir $finalDir -VersionId $versionId
        if (-not (Test-ClaudeNotifyVersionManifest -VersionDir $stage)) {
            # The manifest binds to its final immutable path; validate staged hashes independently until rename.
            $stageManifest=ConvertFrom-Json -InputObject ([IO.File]::ReadAllText((Join-Path $stage '.claulenotify-manifest.json'),[Text.Encoding]::UTF8)) -ErrorAction Stop
            if ($stageManifest.product -cne 'ClaudeNotify' -or $stageManifest.versionId -cne $versionId -or $stageManifest.installPath -ine [IO.Path]::GetFullPath($finalDir)) { throw 'Staging manifest verification failed.' }
            foreach($entry in @($stageManifest.ownedFiles)){if((Get-FileHash -LiteralPath (Join-Path $stage $entry.path) -Algorithm SHA256).Hash.ToLowerInvariant() -cne $entry.sha256){throw "Staged hash verification failed: $($entry.path)"}}
        }
        if ($BackupAction) { $backupPath=& $BackupAction $SettingsPath } else { $backupPath=New-ClaudeSettingsBackup -Path $SettingsPath -Label 'claulenotify_backup' }
        if ($settingsExisted) {
            if (-not $backupPath -or -not (Test-Path -LiteralPath $backupPath -PathType Leaf)) { throw 'Settings backup was not created.' }
            if ((Get-FileHash $SettingsPath -Algorithm SHA256).Hash -cne (Get-FileHash $backupPath -Algorithm SHA256).Hash) { throw "Settings backup verification failed: $backupPath" }
        }
        if ($DeployAction) { & $DeployAction $stage $finalDir } else { [IO.Directory]::Move($stage,$finalDir) }
        if (-not (Test-ClaudeNotifyVersionManifest -VersionDir $finalDir)) { throw "Deployed version failed ownership/hash verification: $finalDir" }
        $baseSettings=Read-ClaudeSettings -Path $SettingsPath
        if ($settingsExisted) {
            if ((Get-FileHash $SettingsPath -Algorithm SHA256).Hash -cne $originalHash) { throw 'Settings changed during installation; refusing to overwrite concurrent changes.' }
        } elseif (Test-Path -LiteralPath $SettingsPath -PathType Leaf) { throw 'Settings appeared during installation; refusing to overwrite concurrent changes.' }
        $merged=Merge-ClaudeNotifyVersionSettings -Settings $baseSettings -NodeExe $NodeExe -HookPath $hookPath -OwnedHookPaths $oldHookPaths
        if ($SettingsAction) { & $SettingsAction $SettingsPath $merged }
        else { $null=Write-ClaudeSettingsAtomic -Path $SettingsPath -Settings $merged }
        $written=Read-ClaudeSettings -Path $SettingsPath
        if (-not (Test-ClaudeNotifyVersionManifest -VersionDir $finalDir)) { throw 'Final deployment verification failed.' }
        foreach($event in @('Stop','StopFailure','PermissionRequest','Notification')){
            $expected='"'+$NodeExe+'" "'+$hookPath+'"'
            $matches=@($written.hooks.$event | Where-Object {$_.id -ceq "claulenotify-$event" -and @($_.hooks | Where-Object {$_.type -ceq 'command' -and $_.command -ceq $expected}).Count -eq 1})
            if($matches.Count -ne 1){throw "Settings verification failed for hooks.$event"}
        }
        if ($VerifyAction) { & $VerifyAction $finalDir $SettingsPath $written $versionId }
        $settingsCommitted=$true
        $pruned=Remove-ClaudeNotifyObsoleteVersions -InstallRoot $InstallRoot -Settings $written -ActiveVersionDir $finalDir -KeepCount 3
        return [PSCustomObject]@{Success=$true;VersionId=$versionId;VersionDir=$finalDir;HookPath=$hookPath;SettingsBackup=$backupPath;PreviousDeployments=$oldDeployments;PrunedVersions=$pruned}
    } catch {
        $failure=$_.Exception.Message
        $recovery=@()
        if (Test-Path -LiteralPath $SettingsPath -PathType Leaf) {
            try {
                $currentHash=(Get-FileHash -LiteralPath $SettingsPath -Algorithm SHA256).Hash
                $expectedHash=Get-ClaudeNotifySha256Text ((ConvertTo-Json -InputObject $merged -Depth 100)+"`n")
                if ($settingsExisted -and $backupPath -and (Test-Path -LiteralPath $backupPath -PathType Leaf) -and $currentHash -eq $expectedHash) {
                    if ((Get-Item -LiteralPath $backupPath -Force).Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'Verified settings backup became a reparse point' }
                    if ((Get-FileHash -LiteralPath $backupPath -Algorithm SHA256).Hash -cne $originalHash) { throw 'Verified settings backup changed before rollback' }
                    $restoreTemp="$SettingsPath.restore.$versionId"
                    Copy-Item -LiteralPath $backupPath -Destination $restoreTemp -ErrorAction Stop
                    if((Get-FileHash $restoreTemp -Algorithm SHA256).Hash -cne (Get-FileHash $backupPath -Algorithm SHA256).Hash){throw "Settings restore copy verification failed: $restoreTemp"}
                    [IO.File]::Replace($restoreTemp,$SettingsPath,"$SettingsPath.replaced.$versionId")
                } elseif (-not $settingsExisted -and $merged -and $currentHash -eq $expectedHash) {
                    Remove-Item -LiteralPath $SettingsPath -Force -ErrorAction Stop
                } elseif ($settingsExisted -and $backupPath -and $currentHash -ne (Get-FileHash $backupPath -Algorithm SHA256).Hash) {
                    $recovery += "Settings changed concurrently; verified original remains at $backupPath and current settings were not overwritten."
                }
            } catch { $recovery += "Settings restoration failed; backup: $backupPath; error: $($_.Exception.Message)" }
        }
        foreach ($candidate in @($stage,$finalDir)) {
            if (-not (Test-Path -LiteralPath $candidate -PathType Container)) { continue }
            try {
                $candidateItem=Get-Item -LiteralPath $candidate -Force
                if ($candidateItem.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'directory is a reparse point' }
                $reparse=@(Get-ChildItem -LiteralPath $candidate -Force -Recurse | Where-Object { $_.Attributes -band [IO.FileAttributes]::ReparsePoint })
                if ($reparse.Count) { throw 'directory contains a reparse point' }
                $stillReferenced=$false
                if (Test-Path -LiteralPath $SettingsPath -PathType Leaf) {
                    try { $stillReferenced=Test-ClaudeNotifySettingsReferencesPath -Settings (Read-ClaudeSettings $SettingsPath) -HookPath (Join-Path $candidate 'scripts\claulenotify-hook.js') } catch { $stillReferenced=$true }
                }
                if ($stillReferenced) { throw 'settings still reference this deployment' }
                if ($candidate -eq $finalDir) {
                    if (-not (Test-ClaudeNotifyVersionManifest -VersionDir $candidate)) { throw 'deployment ownership or hashes could not be verified' }
                    $candidatePrefix=$candidate.TrimEnd('\')+'\'
                    $actualFiles=@(Get-ChildItem -LiteralPath $candidate -File -Force -Recurse | ForEach-Object { $_.FullName.Substring($candidatePrefix.Length).Replace('/','\') } | Sort-Object)
                    $expectedFiles=@('.claulenotify-manifest.json','notification_engine.js','package.json','scripts\claulenotify-hook.js') | Sort-Object
                    if (Compare-Object -ReferenceObject $expectedFiles -DifferenceObject $actualFiles) { throw 'deployment contains files outside its verified manifest' }
                }
                Remove-Item -LiteralPath $candidate -Recurse -Force -ErrorAction Stop
            } catch { $recovery += "Uncommitted recovery directory retained at $candidate; cleanup failed: $($_.Exception.Message)" }
        }
        if (-not $installRootExisted -and (Test-Path -LiteralPath $versions -PathType Container)) {
            try { Remove-Item -LiteralPath $versions -Force -ErrorAction Stop } catch { if (Test-Path -LiteralPath $versions) { $recovery += "New empty versions directory retained at $versions" } }
        }
        if (-not $installRootExisted -and (Test-Path -LiteralPath $InstallRoot -PathType Container)) {
            try { Remove-Item -LiteralPath $InstallRoot -Force -ErrorAction Stop } catch { if (Test-Path -LiteralPath $InstallRoot) { $recovery += "New empty installation root retained at $InstallRoot" } }
        }
        if ($recovery.Count) { throw "Versioned installation failed: $failure. Recovery details: $($recovery -join '; ')" }
        throw "Versioned installation failed; prior active deployment and settings remain available: $failure"
    }
}
