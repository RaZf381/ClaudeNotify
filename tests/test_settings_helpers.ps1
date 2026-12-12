$ErrorActionPreference = 'Stop'
. (Join-Path (Split-Path $PSScriptRoot -Parent) 'install\settings_helpers.ps1')
$temp = Join-Path ([System.IO.Path]::GetTempPath()) ('claulenotify-ps-tests-' + [Guid]::NewGuid().ToString('N'))
$null = New-Item -ItemType Directory -Path $temp
$passed = 0
$failed = 0

function Assert-True([bool]$Condition, [string]$Message) {
    if (-not $Condition) { throw $Message }
}
function Invoke-Test([string]$Name, [scriptblock]$Body) {
    try { & $Body; $script:passed++; Write-Host "PASS $Name" }
    catch { $script:failed++; Write-Host "FAIL $Name - $($_.Exception.Message) $($_.ScriptStackTrace)" -ForegroundColor Red }
}

try {
    $path = Join-Path $temp 'settings.json'
    $node = 'C:\Program Files\nodejs\node.exe'
    $hook = Join-Path $temp 'ClaudeNotify\scripts\claulenotify-hook.js'
    $expectedCommand = '"' + $node + '" "' + $hook + '"'

    Invoke-Test 'merge preserves unrelated settings and ECC hooks; adds exactly four hooks' {
        $fixture = '{"env":{"TOKEN":"fixture-value"},"model":"fixture-model","hooks":{"Stop":[{"matcher":".*","hooks":[{"type":"command","command":"ecc-hook"}]}]}}'
        [System.IO.File]::WriteAllText($path, $fixture, (New-Object System.Text.UTF8Encoding($false)))
        $settings = Read-ClaudeSettings $path
        $merged = Merge-ClaudeNotifySettings $settings $node $hook
        Assert-True ($merged.env.TOKEN -eq 'fixture-value') 'env dropped'
        Assert-True ($merged.model -eq 'fixture-model') 'model dropped'
        Assert-True (@($merged.hooks.Stop).Count -eq 2) 'ECC hook was not kept'
        foreach ($event in @('Stop','StopFailure','PermissionRequest','Notification')) {
            Assert-True (@($merged.hooks.$event | Where-Object { $_.id -ceq "claulenotify-$event" }).Count -eq 1) "missing $event"
        }
    }

    Invoke-Test 'merge is idempotent' {
        $merged = Merge-ClaudeNotifySettings (Read-ClaudeSettings $path) $node $hook
        Assert-True (@($merged.hooks.Stop | Where-Object { $_.id -ceq 'claulenotify-Stop' }).Count -eq 1) 'duplicate Stop hook'
    }

    Invoke-Test 'merge upgrades legacy bare-node command to absolute node path' {
        $legacy = [PSCustomObject]@{ hooks = [PSCustomObject]@{ Stop = @([PSCustomObject]@{
            id='claulenotify-Stop'; matcher='.*'; hooks=@([PSCustomObject]@{ type='command'; command='node "' + $hook + '"'; async=$true; timeout=10 })
        }) } }
        $updated = Merge-ClaudeNotifySettings $legacy $node $hook
        Assert-True ($updated.hooks.Stop[0].hooks[0].command -eq $expectedCommand) 'legacy command not updated'
        Assert-True (@($updated.hooks.Stop | Where-Object { $_.id -ceq 'claulenotify-Stop' }).Count -eq 1) 'duplicate added on upgrade'
    }

    Invoke-Test 'atomic UTF-8 no-BOM write creates verified backup' {
        $settings = Merge-ClaudeNotifySettings (Read-ClaudeSettings $path) $node $hook
        $backup = Write-ClaudeSettingsAtomic -Path $path -Settings $settings -Backup -BackupLabel 'claulenotify_backup'
        Assert-True ($backup -and (Test-Path -LiteralPath $backup)) 'backup missing'
        Assert-True ((Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $backup -Algorithm SHA256).Hash) 'new file equals backup'
        $bytes = [System.IO.File]::ReadAllBytes($path)
        Assert-True (-not ($bytes.Length -ge 3 -and $bytes[0] -eq 239 -and $bytes[1] -eq 187 -and $bytes[2] -eq 191)) 'UTF-8 BOM present'
        Assert-True ((Read-ClaudeSettings $path).env.TOKEN -eq 'fixture-value') 'written settings unreadable'
    }

    Invoke-Test 'invalid JSON is rejected and original bytes remain unchanged' {
        [System.IO.File]::WriteAllText($path, '{broken', (New-Object System.Text.UTF8Encoding($false)))
        $before = [System.IO.File]::ReadAllBytes($path)
        $threw = $false
        try { $null = Read-ClaudeSettings $path } catch { $threw = $true }
        Assert-True $threw 'invalid JSON unexpectedly accepted'
        Assert-True ([Linq.Enumerable]::SequenceEqual([byte[]]$before, [byte[]][System.IO.File]::ReadAllBytes($path))) 'file changed after parse failure'
    }

    Invoke-Test 'uninstaller removes exact ClaudeNotify entry only' {
        $fixture = [PSCustomObject]@{ hooks = [PSCustomObject]@{ Stop = @(
            [PSCustomObject]@{ id='claulenotify-Stop'; matcher='.*'; hooks=@([PSCustomObject]@{ type='command'; command=$expectedCommand }) },
            [PSCustomObject]@{ id='claulenotify-Stop'; matcher='.*'; hooks=@([PSCustomObject]@{ type='command'; command='node "' + $hook + '"' }) },
            [PSCustomObject]@{ id='claulenotify-Stop'; matcher='.*'; hooks=@([PSCustomObject]@{ type='command'; command='"C:\Other\node.exe" "C:\Other\hook.js"' }) },
            [PSCustomObject]@{ id='user-hook'; matcher='.*'; hooks=@([PSCustomObject]@{ type='command'; command='node claulenotify-hook.js' }) }
        ) } }
        $cleaned = Remove-ClaudeNotifySettings $fixture $hook
        Assert-True (@($cleaned.hooks.Stop).Count -eq 2) 'unrelated hook removed or target kept'
        Assert-True (@($cleaned.hooks.Stop | Where-Object { $_.id -ceq 'claulenotify-Stop' }).Count -eq 1) 'same ID unrelated command removed'
    }

    Invoke-Test 'backup restore source parses and preserves unrelated values' {
        $source = Get-ChildItem -LiteralPath $temp -Filter 'settings.json.claulenotify_backup_*' | Select-Object -First 1
        Assert-True ($source -ne $null) 'no backup found'
        $restored = Read-ClaudeSettings $source.FullName
        Assert-True ($restored.env.TOKEN -eq 'fixture-value') 'backup did not preserve fixture'
    }

    function New-TransactionFixture([string]$Name) {
        $root = Join-Path $temp $Name
        $null = New-Item -ItemType Directory -Path (Join-Path $root 'local') -Force
        $installRoot = Join-Path $root 'local\ClaudeNotify'
        $null = New-Item -ItemType Directory -Path $installRoot -Force
        [IO.File]::WriteAllText((Join-Path $installRoot 'unrelated-fixture.txt'),'keep-root-file')
        $settingsPath = Join-Path $root 'profile\settings.json'
        $null = New-Item -ItemType Directory -Path (Split-Path -Parent $settingsPath) -Force
        [IO.File]::WriteAllText($settingsPath, '{"env":{"TOKEN":"transaction-fixture"},"hooks":{"Stop":[{"id":"ecc","hooks":[{"type":"command","command":"ecc-hook"}]}]}}', (New-Object Text.UTF8Encoding($false)))
        return [PSCustomObject]@{ Root=$root; InstallRoot=$installRoot; Settings=$settingsPath; Project=(Split-Path $PSScriptRoot -Parent) }
    }
    function Invoke-TestTransaction($Fixture, [scriptblock]$Stage=$null, [scriptblock]$Deploy=$null, [scriptblock]$SettingsAction=$null, [scriptblock]$Backup=$null, [scriptblock]$Verify=$null) {
        $settings=Read-ClaudeSettings $Fixture.Settings
        Invoke-ClaudeNotifyVersionedInstallTransaction -ProjectRoot $Fixture.Project -InstallRoot $Fixture.InstallRoot -SettingsPath $Fixture.Settings -Settings $settings -NodeExe $node -StageAction $Stage -DeployAction $Deploy -SettingsAction $SettingsAction -BackupAction $Backup -VerifyAction $Verify
    }
    function Seed-PreviousInstall($Fixture) {
        $versions=Join-Path $Fixture.InstallRoot 'versions';$previous=Join-Path $versions 'vseed'
        $scripts=Join-Path $previous 'scripts';$null=New-Item -ItemType Directory -Path $scripts -Force
        Copy-Item (Join-Path $PSScriptRoot '..\src\hooks\claulenotify-hook.js') (Join-Path $scripts 'claulenotify-hook.js')
        Copy-Item (Join-Path $PSScriptRoot '..\src\notification_engine.js') (Join-Path $previous 'notification_engine.js')
        [IO.File]::WriteAllText((Join-Path $previous 'package.json'),'{"type":"module"}')
        Write-ClaudeNotifyVersionManifest -StageDir $previous -FinalDir $previous -VersionId 'vseed'
        $settings=Read-ClaudeSettings $Fixture.Settings
        $merged=Merge-ClaudeNotifyVersionSettings -Settings $settings -NodeExe $node -HookPath (Join-Path $previous 'scripts\claulenotify-hook.js') -OwnedHookPaths @()
        $null=Write-ClaudeSettingsAtomic -Path $Fixture.Settings -Settings $merged
        $null=New-Item -ItemType Directory -Path $Fixture.InstallRoot -Force
        [IO.File]::WriteAllText((Join-Path $Fixture.InstallRoot 'unrelated-fixture.txt'),'keep-root-file')
    }
    function Get-ConfiguredHookPath($Fixture) {
        $settings=Read-ClaudeSettings $Fixture.Settings
        $command=$settings.hooks.Stop | Where-Object {$_.id -eq 'claulenotify-Stop'} | ForEach-Object {$_.hooks | Where-Object {$_.type -eq 'command'}} | Select-Object -First 1 -ExpandProperty command
        if($command -match '^"[^"]+" "([^"]+)"$'){return $matches[1]}
        return $null
    }
    function Assert-ActiveTargetValid($Fixture) {
        $hook=Get-ConfiguredHookPath $Fixture
        Assert-True ($hook -and (Test-ClaudeNotifyVersionManifest -VersionDir (Split-Path (Split-Path $hook -Parent) -Parent))) 'settings do not target a valid immutable version'
    }

    Invoke-Test 'versioned staging failure leaves prior active deployment and settings unchanged' {
        $f=New-TransactionFixture 'tx-stage-fail';Seed-PreviousInstall $f
        $before=(Get-FileHash $f.Settings -Algorithm SHA256).Hash;$old=Get-ConfiguredHookPath $f
        $action={param($stage)[IO.File]::WriteAllText((Join-Path $stage 'partial.txt'),'partial');throw 'injected stage failure'}
        $threw=$false;try{Invoke-TestTransaction $f $action}catch{$threw=$true}
        Assert-True $threw 'failure not injected';Assert-True ((Get-FileHash $f.Settings -Algorithm SHA256).Hash -eq $before) 'settings changed'
        Assert-True (Test-Path $old) 'previous active deployment disappeared';Assert-ActiveTargetValid $f
    }
    Invoke-Test 'fresh staging failure removes incomplete installation directories and preserves settings' {
        $f=New-TransactionFixture 'tx-fresh-stage-fail';Remove-Item -LiteralPath $f.InstallRoot -Recurse -Force;$before=[IO.File]::ReadAllBytes($f.Settings)
        $action={param($stage)[IO.File]::WriteAllText((Join-Path $stage 'partial.txt'),'partial');throw 'injected fresh staging failure'}
        $threw=$false;try{Invoke-TestTransaction $f $action}catch{$threw=$true}
        Assert-True $threw 'failure not injected';Assert-True (-not (Test-Path $f.InstallRoot)) 'failed fresh install left an installation directory'
        Assert-True ([Linq.Enumerable]::SequenceEqual([byte[]]$before,[byte[]][IO.File]::ReadAllBytes($f.Settings))) 'settings changed after fresh stage failure'
    }
    Invoke-Test 'versioned settings backup failure leaves active version untouched' {
        $f=New-TransactionFixture 'tx-backup-fail';Seed-PreviousInstall $f
        $before=[IO.File]::ReadAllBytes($f.Settings);$old=Get-ConfiguredHookPath $f
        $action={throw 'injected backup failure'};$threw=$false;try{Invoke-TestTransaction $f $null $null $null $action}catch{$threw=$true}
        Assert-True $threw 'failure not injected';Assert-True ([Linq.Enumerable]::SequenceEqual([byte[]]$before,[byte[]][IO.File]::ReadAllBytes($f.Settings))) 'settings changed'
        Assert-True (Test-Path $old) 'previous version disappeared';Assert-ActiveTargetValid $f
    }
    Invoke-Test 'versioned backup hash mismatch aborts before deployment' {
        $f=New-TransactionFixture 'tx-bad-backup';Seed-PreviousInstall $f;$before=[IO.File]::ReadAllBytes($f.Settings);$old=Get-ConfiguredHookPath $f
        $backup={param($path)$fake="$path.fake-backup";[IO.File]::WriteAllText($fake,'not a backup');return $fake}
        $threw=$false;try{Invoke-TestTransaction $f $null $null $null $backup}catch{$threw=$true}
        Assert-True $threw 'bad backup was accepted';Assert-True ([Linq.Enumerable]::SequenceEqual([byte[]]$before,[byte[]][IO.File]::ReadAllBytes($f.Settings))) 'settings changed'
        Assert-True ((Get-ConfiguredHookPath $f) -eq $old) 'active deployment changed';Assert-ActiveTargetValid $f
    }
    Invoke-Test 'versioned deployment failure leaves old setting target valid' {
        $f=New-TransactionFixture 'tx-deploy-fail';Seed-PreviousInstall $f;$old=Get-ConfiguredHookPath $f
        $action={param($stage,$final)[IO.Directory]::Move($stage,$final);throw 'injected post-deployment failure'}
        $threw=$false;try{Invoke-TestTransaction $f $null $action}catch{$threw=$true}
        Assert-True $threw 'failure not injected';Assert-True ((Get-ConfiguredHookPath $f) -eq $old) 'settings switched before transaction success'
        Assert-ActiveTargetValid $f;Assert-True ((Get-ChildItem (Join-Path $f.InstallRoot 'versions') -Directory | Where-Object {Test-ClaudeNotifyVersionManifest $_.FullName}).Count -eq 1) 'uncommitted deployed version was not rolled back'
    }
    Invoke-Test 'atomic settings replacement failure preserves original settings and active version' {
        $f=New-TransactionFixture 'tx-atomic-fail';Seed-PreviousInstall $f;$before=[IO.File]::ReadAllBytes($f.Settings);$old=Get-ConfiguredHookPath $f
        $action={throw 'injected atomic replacement failure'};$threw=$false;try{Invoke-TestTransaction $f $null $null $action}catch{$threw=$true}
        Assert-True $threw 'failure not injected';Assert-True ([Linq.Enumerable]::SequenceEqual([byte[]]$before,[byte[]][IO.File]::ReadAllBytes($f.Settings))) 'settings changed'
        Assert-True ((Get-ConfiguredHookPath $f) -eq $old) 'old settings target changed';Assert-ActiveTargetValid $f
    }
    Invoke-Test 'fresh settings replacement failure removes uncommitted deployment and root' {
        $f=New-TransactionFixture 'tx-fresh-settings-fail';Remove-Item -LiteralPath $f.InstallRoot -Recurse -Force;$before=[IO.File]::ReadAllBytes($f.Settings)
        $action={param($path,$settings)throw 'injected atomic replacement failure'}
        $threw=$false;try{Invoke-TestTransaction $f $null $null $action}catch{$threw=$true}
        Assert-True $threw 'failure not injected';Assert-True (-not (Test-Path $f.InstallRoot)) 'failed fresh install left deployment files'
        Assert-True ([Linq.Enumerable]::SequenceEqual([byte[]]$before,[byte[]][IO.File]::ReadAllBytes($f.Settings))) 'original settings bytes changed'
    }
    Invoke-Test 'failure after atomic settings replacement restores exact original bytes' {
        $f=New-TransactionFixture 'tx-settings-fail';Seed-PreviousInstall $f;$before=[IO.File]::ReadAllBytes($f.Settings);$old=Get-ConfiguredHookPath $f
        $action={param($path,$settings)$null=Write-ClaudeSettingsAtomic -Path $path -Settings $settings;throw 'injected post-replacement failure'}
        $threw=$false;try{Invoke-TestTransaction $f $null $null $action}catch{$threw=$true}
        Assert-True $threw 'failure not injected';Assert-True ([Linq.Enumerable]::SequenceEqual([byte[]]$before,[byte[]][IO.File]::ReadAllBytes($f.Settings))) 'original settings not restored'
        Assert-True ((Get-ConfiguredHookPath $f) -eq $old) 'settings do not point to previous version';Assert-ActiveTargetValid $f
    }
    Invoke-Test 'post-settings verification failure restores previous settings while new version remains valid' {
        $f=New-TransactionFixture 'tx-verify-fail';Seed-PreviousInstall $f;$before=[IO.File]::ReadAllBytes($f.Settings);$old=Get-ConfiguredHookPath $f
        $verify={throw 'injected final verification failure'};$threw=$false;try{Invoke-TestTransaction $f $null $null $null $null $verify}catch{$threw=$true}
        Assert-True $threw 'failure not injected';Assert-True ([Linq.Enumerable]::SequenceEqual([byte[]]$before,[byte[]][IO.File]::ReadAllBytes($f.Settings))) 'settings not restored'
        Assert-True ((Get-ConfiguredHookPath $f) -eq $old) 'previous hook not restored';Assert-ActiveTargetValid $f
    }
    Invoke-Test 'concurrent settings modification is preserved and not overwritten' {
        $f=New-TransactionFixture 'tx-concurrent';Seed-PreviousInstall $f;$old=Get-ConfiguredHookPath $f
        $deploy={param($stage,$final)[IO.Directory]::Move($stage,$final);$settings=Read-ClaudeSettings $f.Settings;$map=ConvertTo-ClaudeSettingsMap $settings;$map['concurrentEdit']=$true;[IO.File]::WriteAllText($f.Settings,(ConvertTo-Json ([PSCustomObject]$map) -Depth 100)+"`n",(New-Object Text.UTF8Encoding($false)))}.GetNewClosure()
        $threw=$false;try{Invoke-TestTransaction $f $null $deploy}catch{$threw=$true}
        Assert-True $threw 'concurrent edit was overwritten';$settings=Read-ClaudeSettings $f.Settings
        Assert-True $settings.concurrentEdit 'concurrent setting was lost';Assert-True ((Get-ConfiguredHookPath $f) -eq $old) 'settings no longer target prior valid version';Assert-ActiveTargetValid $f
    }
    Invoke-Test 'unverified or modified active deployment aborts an upgrade without altering settings' {
        $f=New-TransactionFixture 'tx-tampered';Seed-PreviousInstall $f;$before=[IO.File]::ReadAllBytes($f.Settings);$old=Get-ConfiguredHookPath $f
        $version=Split-Path (Split-Path $old -Parent) -Parent
        [IO.File]::AppendAllText((Join-Path $version 'notification_engine.js'),'tamper')
        $threw=$false;try{Invoke-TestTransaction $f}catch{$threw=$true}
        Assert-True $threw 'tampered version was accepted';Assert-True ([Linq.Enumerable]::SequenceEqual([byte[]]$before,[byte[]][IO.File]::ReadAllBytes($f.Settings))) 'settings changed on ownership failure'
    }
    Invoke-Test 'abrupt process exits at install boundaries always leave the settings target valid' {
        $f=New-TransactionFixture 'tx-crash';Seed-PreviousInstall $f
        $child=Join-Path $f.Root 'crash-child.ps1'
        $childText=@'
param([string]$Mode,[string]$Project,[string]$InstallRoot,[string]$SettingsPath,[string]$NodeExe)
. (Join-Path $Project 'install\settings_helpers.ps1')
$settings=Read-ClaudeSettings $SettingsPath
$stageAction={param($stage) Copy-Item (Join-Path $Project 'src\hooks\claulenotify-hook.js') (Join-Path $stage 'scripts\claulenotify-hook.js');Copy-Item (Join-Path $Project 'src\notification_engine.js') (Join-Path $stage 'notification_engine.js');[IO.File]::WriteAllText((Join-Path $stage 'package.json'),'{"type":"module"}');if($Mode -eq 'during-stage'){[IO.File]::WriteAllText((Join-Path $stage 'partial'),'x');exit 71}}.GetNewClosure()
$deployAction={param($stage,$final) if($Mode -eq 'after-stage'){exit 72};[IO.Directory]::Move($stage,$final);if($Mode -eq 'after-deploy'){exit 73}}.GetNewClosure()
$settingsAction={param($path,$value) if($Mode -eq 'before-settings'){exit 74};$null=Write-ClaudeSettingsAtomic -Path $path -Settings $value;if($Mode -eq 'after-settings'){exit 75}}.GetNewClosure()
$null=Invoke-ClaudeNotifyVersionedInstallTransaction -ProjectRoot $Project -InstallRoot $InstallRoot -SettingsPath $SettingsPath -Settings $settings -NodeExe $NodeExe -StageAction $stageAction -DeployAction $deployAction -SettingsAction $settingsAction
'@
        [IO.File]::WriteAllText($child,$childText,(New-Object Text.UTF8Encoding($false)))
        $exe=(Get-Process -Id $PID).Path;$old=Get-ConfiguredHookPath $f
        foreach($mode in @('during-stage','after-stage','after-deploy','before-settings')){
            & $exe -NoProfile -NonInteractive -File $child -Mode $mode -Project $f.Project -InstallRoot $f.InstallRoot -SettingsPath $f.Settings -NodeExe $node | Out-Null
            Assert-True ($LASTEXITCODE -ge 71 -and $LASTEXITCODE -le 74) "crash injection did not exit at $mode"
            Assert-True ((Get-ConfiguredHookPath $f) -eq $old) "settings target changed at crash boundary $mode"
            Assert-True (Test-ClaudeNotifyVersionManifest (Split-Path (Split-Path $old -Parent) -Parent)) "old target invalid after crash at $mode"
        }
        & $exe -NoProfile -NonInteractive -File $child -Mode 'after-settings' -Project $f.Project -InstallRoot $f.InstallRoot -SettingsPath $f.Settings -NodeExe $node | Out-Null
        Assert-True ($LASTEXITCODE -eq 75) 'post-atomic-replacement crash was not injected'
        Assert-ActiveTargetValid $f
        Assert-True ((Get-ConfiguredHookPath $f) -ne $old) 'atomic replacement did not select the completed new version'
        Assert-True (Test-ClaudeNotifyVersionManifest (Split-Path (Split-Path $old -Parent) -Parent)) 'previous version was not retained after post-replacement crash'
    }
    Invoke-Test 'fresh versioned install creates a hash-verified deployment and updates four hooks' {
        $f=New-TransactionFixture 'tx-fresh';$result=Invoke-TestTransaction $f
        Assert-True $result.Success 'transaction did not report success';Assert-True (Test-ClaudeNotifyVersionManifest $result.VersionDir) 'version manifest/hash invalid'
        Assert-True ((Get-ConfiguredHookPath $f) -eq $result.HookPath) 'hook path differs from deployed version'
        Assert-True ((Split-Path (Split-Path $result.HookPath -Parent) -Parent) -eq $result.VersionDir) 'installed layout breaks relative engine import'
        $settings=Read-ClaudeSettings $f.Settings;foreach($event in @('Stop','StopFailure','PermissionRequest','Notification')){Assert-True (@($settings.hooks.$event | Where-Object id -eq "claulenotify-$event").Count -eq 1) "hook missing: $event"}
        Assert-True ((Get-Content (Join-Path $f.InstallRoot 'unrelated-fixture.txt') -Raw) -eq 'keep-root-file') 'unrelated root file lost'
    }
    Invoke-Test 'upgrade retains previous immutable version and unrelated settings/hooks' {
        $f=New-TransactionFixture 'tx-upgrade';$first=Invoke-TestTransaction $f;$second=Invoke-TestTransaction $f
        Assert-True (Test-Path $first.VersionDir) 'previous immutable deployment removed';Assert-True (Test-ClaudeNotifyVersionManifest $first.VersionDir) 'previous version no longer valid'
        Assert-True ($second.VersionDir -ne $first.VersionDir) 'upgrade overwrote active version';Assert-ActiveTargetValid $f
        $settings=Read-ClaudeSettings $f.Settings;Assert-True (@($settings.hooks.Stop | Where-Object id -eq 'ecc').Count -eq 1) 'ECC hook lost';Assert-True ($settings.env.TOKEN -eq 'transaction-fixture') 'unrelated setting lost'
        foreach($event in @('Stop','StopFailure','PermissionRequest','Notification')){Assert-True (@($settings.hooks.$event | Where-Object id -eq "claulenotify-$event").Count -eq 1) "duplicate event hook: $event"}
    }
    Invoke-Test 'repeated upgrades keep bounded history and exactly one active ClaudeNotify hook' {
        $f=New-TransactionFixture 'tx-repeat';$null=Invoke-TestTransaction $f;$null=Invoke-TestTransaction $f;$null=Invoke-TestTransaction $f;$last=Invoke-TestTransaction $f
        $valid=@(Get-ChildItem (Join-Path $f.InstallRoot 'versions') -Directory | Where-Object {Test-ClaudeNotifyVersionManifest $_.FullName})
        Assert-True ($valid.Count -le 3) 'obsolete versions were not pruned to bounded history'
        $settings=Read-ClaudeSettings $f.Settings;foreach($event in @('Stop','StopFailure','PermissionRequest','Notification')){Assert-True (@($settings.hooks.$event | Where-Object id -eq "claulenotify-$event").Count -eq 1) "duplicate hook after repeat: $event"}
        Assert-True (Test-ClaudeNotifyVersionManifest $last.VersionDir) 'current version invalid'
    }} finally {
    Remove-Item -LiteralPath $temp -Recurse -Force -ErrorAction SilentlyContinue
}

Write-Host "RESULTS: $passed passed, $failed failed"
if ($failed -gt 0) { exit 1 }
