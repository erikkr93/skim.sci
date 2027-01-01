[CmdletBinding()]
param(
    [switch]$Clean,
    [switch]$Launch,
    [switch]$StopRunning,
    [string]$FlutterPath = ""
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$repoRoot = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path
$clientDir = Join-Path $repoRoot "client"
$windowsDir = Join-Path $clientDir "windows"
$definesPath = Join-Path $clientDir ".dart_defines.local.json"
$pubspecLockPath = Join-Path $clientDir "pubspec.lock"
$releaseSrcDir = Join-Path $clientDir "build\windows\x64\runner\Release"
$distDir = Join-Path $repoRoot "dist\skim-sci-windows"
$distExe = Join-Path $distDir "skim_sci.exe"

function Resolve-FlutterBinary {
    param([string]$Requested)

    $candidates = New-Object System.Collections.Generic.List[string]
    if (-not [string]::IsNullOrWhiteSpace($Requested)) {
        $candidates.Add($Requested.Trim())
    }
    if (-not [string]::IsNullOrWhiteSpace($env:FLUTTER_BIN)) {
        $candidates.Add($env:FLUTTER_BIN.Trim())
    }
    $cmd = Get-Command flutter -ErrorAction SilentlyContinue
    if ($null -ne $cmd -and -not [string]::IsNullOrWhiteSpace($cmd.Source)) {
        $candidates.Add($cmd.Source)
    }
    if (-not [string]::IsNullOrWhiteSpace($env:FLUTTER_ROOT)) {
        $candidates.Add((Join-Path $env:FLUTTER_ROOT "bin\flutter.bat"))
    }
    if (-not [string]::IsNullOrWhiteSpace($HOME)) {
        $candidates.Add((Join-Path $HOME "flutter\bin\flutter.bat"))
    }

    foreach ($candidate in $candidates) {
        if (Test-Path -LiteralPath $candidate -PathType Leaf) {
            return (Resolve-Path -LiteralPath $candidate).Path
        }
    }

    throw "Could not find Flutter SDK (flutter.bat). Pass -FlutterPath or set FLUTTER_BIN / add flutter\bin to PATH."
}

$flutter = Resolve-FlutterBinary -Requested $FlutterPath
Write-Host "Using Flutter: $flutter" -ForegroundColor Cyan

# Load compile-time Supabase defines from client\.dart_defines.local.json or env vars.
$defines = [ordered]@{}
if (Test-Path -LiteralPath $definesPath -PathType Leaf) {
    $rawJson = Get-Content -LiteralPath $definesPath -Raw -Encoding UTF8
    $parsed = $rawJson | ConvertFrom-Json
    foreach ($prop in $parsed.PSObject.Properties) {
        if ($null -ne $prop.Value -and ($prop.Value -is [string] -or $prop.Value -is [int] -or $prop.Value -is [long] -or $prop.Value -is [double] -or $prop.Value -is [bool])) {
            $defines[$prop.Name] = [string]$prop.Value
        }
    }
} else {
    if (-not [string]::IsNullOrWhiteSpace($env:SUPABASE_URL)) {
        $defines["SUPABASE_URL"] = $env:SUPABASE_URL.Trim()
    }
    if (-not [string]::IsNullOrWhiteSpace($env:SUPABASE_ANON_KEY)) {
        $defines["SUPABASE_ANON_KEY"] = $env:SUPABASE_ANON_KEY.Trim()
    }
}

foreach ($requiredKey in @("SUPABASE_URL", "SUPABASE_ANON_KEY")) {
    if (-not $defines.Contains($requiredKey) -or [string]::IsNullOrWhiteSpace($defines[$requiredKey])) {
        throw "Missing required define '$requiredKey'. Copy client\.dart_defines.example.json to client\.dart_defines.local.json and populate it (or set env vars)."
    }
    $val = $defines[$requiredKey]
    if ($val -match "YOUR_" -or $val -match "placeholder") {
        throw "Define '$requiredKey' still contains a placeholder value. Update client\.dart_defines.local.json before building."
    }
}

$defineArgs = New-Object System.Collections.Generic.List[string]
foreach ($entry in $defines.GetEnumerator()) {
    $defineArgs.Add("--dart-define=$($entry.Key)=$($entry.Value)")
}

# Ensure Windows desktop support is enabled.
& $flutter config --enable-windows-desktop | Out-Host
if ($LASTEXITCODE -ne 0) {
    throw "flutter config --enable-windows-desktop failed (exit $LASTEXITCODE)."
}

# Scaffold client\windows\ from a temp folder on first run without touching lib\ or pubspec.yaml.
if (-not (Test-Path -LiteralPath $windowsDir -PathType Container)) {
    $pubspecContent = Get-Content -LiteralPath (Join-Path $clientDir "pubspec.yaml") -Raw
    $pkgName = "skim_sci"
    if ($pubspecContent -match '(?m)^name:\s*([A-Za-z0-9_]+)\s*$') {
        $pkgName = $Matches[1]
    }
    $scaffoldDir = Join-Path $env:TEMP "_skim_sci_win_scaffold"
    if (Test-Path -LiteralPath $scaffoldDir) {
        Remove-Item -LiteralPath $scaffoldDir -Recurse -Force
    }
    Write-Host "Scaffolding client\windows\ runner for $pkgName..." -ForegroundColor Cyan
    & $flutter create --platforms=windows --project-name $pkgName $scaffoldDir | Out-Host
    if ($LASTEXITCODE -ne 0) {
        throw "flutter create scaffold failed (exit $LASTEXITCODE)."
    }
    Copy-Item -Path (Join-Path $scaffoldDir "windows") -Destination $windowsDir -Recurse -Force
    Remove-Item -LiteralPath $scaffoldDir -Recurse -Force
}

$hadPubspecLock = Test-Path -LiteralPath $pubspecLockPath -PathType Leaf

Push-Location $clientDir
try {
    if ($Clean) {
        Write-Host "Running flutter clean..." -ForegroundColor Cyan
        & $flutter clean | Out-Host
        if ($LASTEXITCODE -ne 0) {
            throw "flutter clean failed (exit $LASTEXITCODE)."
        }
    }

    Write-Host "Fetching Flutter dependencies..." -ForegroundColor Cyan
    & $flutter pub get | Out-Host
    if ($LASTEXITCODE -ne 0) {
        throw "flutter pub get failed (exit $LASTEXITCODE)."
    }

    Write-Host "Building Windows release binary..." -ForegroundColor Cyan
    & $flutter build windows --release @defineArgs | Out-Host
    if ($LASTEXITCODE -ne 0) {
        throw "flutter build windows --release failed (exit $LASTEXITCODE)."
    }
} finally {
    Pop-Location
    if (-not $hadPubspecLock -and (Test-Path -LiteralPath $pubspecLockPath -PathType Leaf)) {
        Remove-Item -LiteralPath $pubspecLockPath -Force
    }
}

$builtExe = Join-Path $releaseSrcDir "skim_sci.exe"
if (-not (Test-Path -LiteralPath $builtExe -PathType Leaf)) {
    throw "Build completed without producing expected executable: $builtExe"
}

# Detect whether dist\skim-sci-windows\skim_sci.exe is currently running and locked.
$runningMatches = @(
    Get-Process -Name "skim_sci" -ErrorAction SilentlyContinue | Where-Object {
        try {
            $null -ne $_.Path -and [string]::Equals($_.Path, $distExe, [System.StringComparison]::OrdinalIgnoreCase)
        } catch {
            $false
        }
    }
)

$stagedToDist = $false
if ($runningMatches.Count -gt 0) {
    if ($StopRunning) {
        Write-Host "Stopping running skim_sci.exe before updating dist\..." -ForegroundColor Yellow
        $runningMatches | Stop-Process -Force
        Start-Sleep -Milliseconds 600
    } else {
        Write-Warning "skim_sci.exe is currently running from $distExe. Close it or re-run with -StopRunning to update dist\."
        Write-Host "Fresh build is available at: $builtExe" -ForegroundColor Yellow
    }
}

$stillRunning = @(
    Get-Process -Name "skim_sci" -ErrorAction SilentlyContinue | Where-Object {
        try {
            $null -ne $_.Path -and [string]::Equals($_.Path, $distExe, [System.StringComparison]::OrdinalIgnoreCase)
        } catch {
            $false
        }
    }
)

if ($stillRunning.Count -eq 0) {
    if (Test-Path -LiteralPath $distDir) {
        Remove-Item -LiteralPath $distDir -Recurse -Force
    }
    New-Item -ItemType Directory -Path $distDir -Force | Out-Null
    Copy-Item -Path (Join-Path $releaseSrcDir "*") -Destination $distDir -Recurse -Force
    $stagedToDist = $true
}

$finalExe = if ($stagedToDist) { $distExe } else { $builtExe }
$exeInfo = Get-Item -LiteralPath $finalExe
$sizeMb = [math]::Round($exeInfo.Length / 1MB, 2)
Write-Host ""
Write-Host "Build succeeded!" -ForegroundColor Green
Write-Host "  Executable : $($exeInfo.FullName)"
Write-Host "  Size       : $sizeMb MB"
Write-Host "  Built at   : $($exeInfo.LastWriteTime.ToString('yyyy-MM-dd HH:mm:ss'))"

if ($Launch) {
    Write-Host "Launching $($exeInfo.FullName)..." -ForegroundColor Cyan
    Start-Process -FilePath $exeInfo.FullName -WorkingDirectory $exeInfo.DirectoryName | Out-Null
}
