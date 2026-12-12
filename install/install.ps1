# ClaudeNotify - PowerShell Installation Script
# Installs ClaudeNotify and integrates with Claude Code's hooks system

param(
    [switch]$WhatIf
)

# ============================================================================
# Configuration
# ============================================================================
$ProjectRoot = $PSScriptRoot | Split-Path -Parent
$SettingsHelpers = Join-Path $PSScriptRoot 'settings_helpers.ps1'
. $SettingsHelpers
$InstallDir = Join-Path $env:LOCALAPPDATA "ClaudeNotify"
$HookEvents = @('Stop', 'StopFailure', 'PermissionRequest', 'Notification')

# ============================================================================
# Helper Functions
# ============================================================================

function Write-Status {
    param([string]$Message, [string]$Status = "INFO")
    $color = switch ($Status) {
        "SUCCESS" { "Green" }
        "ERROR" { "Red" }
        "WARNING" { "Yellow" }
        default { "White" }
    }
    Write-Host "[$Status] $Message" -ForegroundColor $color
}

# ============================================================================
# Main Installation Logic
# ============================================================================

Write-Host ""
Write-Host "========================================" -ForegroundColor Cyan
Write-Host "  ClaudeNotify Installation" -ForegroundColor Cyan
Write-Host "========================================" -ForegroundColor Cyan
Write-Host ""

# Check prerequisites
Write-Status "Checking prerequisites..." "INFO"
if ([Environment]::OSVersion.Platform -ne [PlatformID]::Win32NT) {
    Write-Status "ClaudeNotify installation is supported on Windows only" "ERROR"
    exit 1
}
if (-not $env:LOCALAPPDATA -or -not $env:USERPROFILE) {
    Write-Status "Required per-user Windows paths are unavailable" "ERROR"
    exit 1
}

$node = Get-Command "node" -ErrorAction SilentlyContinue
if (-not $node) {
    Write-Status "Node.js is not installed or not in PATH" "ERROR"
    Write-Status "Please install Node.js from https://nodejs.org" "ERROR"
    exit 1
}

Write-Status "Node.js found" "SUCCESS"
$NodeExe = [System.IO.Path]::GetFullPath($node.Source)
if (-not (Test-Path -LiteralPath $NodeExe -PathType Leaf)) {
    Write-Status "Could not resolve node.exe to a file path" "ERROR"
    exit 1
}
$settingsPath = Join-Path $env:USERPROFILE ".claude\settings.json"

# Display WhatIf mode
if ($WhatIf) {
    Write-Host ""
    Write-Status "WHATIF MODE - No changes will be made" "INFO"
    Write-Host ""
    Write-Status "Would perform the following actions:" "INFO"
    Write-Host "  1. Create installation directory: $InstallDir"
    Write-Host "  2. Create a new immutable version under: $InstallDir\versions"
    Write-Host "  3. Check for existing settings.json at: $settingsPath"
    Write-Host "  4. Backup settings.json if it exists"
    Write-Host "  5. Add ClaudeNotify hooks:"
    foreach ($event in $HookEvents) {
        Write-Host "     - $event event handler"
    }
    Write-Host "  6. Preserve existing settings (env, model, plugins, etc.)"
    Write-Host ""
    exit 0
}

# Parse and validate the user's file before creating or copying installation files.
try {
    $existingSettings = Read-ClaudeSettings -Path $settingsPath
    $ownedDeployments = Get-ClaudeNotifyOwnedDeployments -InstallRoot $InstallDir
    $ownedHookPaths = @($ownedDeployments | ForEach-Object { Join-Path $_ 'scripts\claulenotify-hook.js' })
    $validationHookPath = Join-Path (Join-Path $InstallDir 'versions\validation') 'scripts\claulenotify-hook.js'
    $null = Merge-ClaudeNotifyVersionSettings -Settings $existingSettings -NodeExe $NodeExe -HookPath $validationHookPath -OwnedHookPaths $ownedHookPaths
} catch {
    Write-Status "Installation aborted; settings were not changed: $($_.Exception.Message)" "ERROR"
    exit 1
}

# Each install is immutable and lives beside the active version. Settings are switched only
# after the new version has been staged, moved into its final path, and hash-verified.
try {
    Write-Status "Preparing versioned installation..." "INFO"
    $transaction = Invoke-ClaudeNotifyVersionedInstallTransaction -ProjectRoot $ProjectRoot -InstallRoot $InstallDir -SettingsPath $settingsPath -Settings $existingSettings -NodeExe $NodeExe
    $backupPath = $transaction.SettingsBackup
    $finalSettings = Read-ClaudeSettings -Path $settingsPath
    Write-Status "Version deployment and settings verified" "SUCCESS"
    if ($backupPath) { Write-Status "Verified settings backup: $backupPath" "SUCCESS" }
    Write-Status "Active immutable version: $($transaction.VersionDir)" "INFO"
    if ($transaction.PreviousDeployments.Count -gt 0) { Write-Status "Previous deployment(s) retained for recovery: $($transaction.PreviousDeployments -join ', ')" "INFO" }
} catch {
    Write-Status "Transactional installation failed: $($_.Exception.Message)" "ERROR"
    exit 1
}

# Verify installation
Write-Status "Verifying installation..." "INFO"

$verifyCount = 0
foreach ($eventName in $HookEvents) {
    if ($finalSettings.hooks.$eventName) {
        $verifyCount++
    }
}

if ($verifyCount -eq 4) {
    Write-Status "All 4 ClaudeNotify hooks registered successfully" "SUCCESS"
} else {
    Write-Status "Only $verifyCount of 4 hooks registered" "WARNING"
}

# Final status
Write-Host ""
Write-Host "========================================" -ForegroundColor Cyan
Write-Host "  Installation Complete!" -ForegroundColor Cyan
Write-Host "========================================" -ForegroundColor Cyan
Write-Host ""
Write-Status "ClaudeNotify is now integrated with Claude Code" "SUCCESS"
Write-Host ""
Write-Host "Hooks registered:"
foreach ($event in $HookEvents) {
    Write-Host "  - $event"
}
Write-Host ""
if ($backupPath) {
    Write-Host "Settings backup: $backupPath"
}
Write-Host ""
Write-Status "Restart Claude Code to load the new hooks" "INFO"
Write-Status "Test with: node src/cli.js notify --type task-completed --message `"Test`"" "INFO"
Write-Host ""
Write-Status "To uninstall: .\uninstall\uninstall.ps1" "INFO"

exit 0
