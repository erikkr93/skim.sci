[CmdletBinding()]
param(
    [switch]$Clean,
    [switch]$Install,
    [switch]$SplitPerAbi,
    [string]$FlutterPath = ""
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$repoRoot = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path
$clientDir = Join-Path $repoRoot "client"
$definesPath = Join-Path $clientDir ".dart_defines.local.json"
$pubspecLockPath = Join-Path $clientDir "pubspec.lock"
$apkOutputDir = Join-Path $clientDir "build\app\outputs\flutter-apk"
$distDir = Join-Path $repoRoot "dist\skim-sci-android"
$distApk = Join-Path $distDir "skim-sci-release.apk"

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

function Resolve-JavaHome {
    $candidates = New-Object System.Collections.Generic.List[string]
    if (-not [string]::IsNullOrWhiteSpace($env:JAVA_HOME)) {
        $candidates.Add($env:JAVA_HOME.Trim())
    }
    if (-not [string]::IsNullOrWhiteSpace($HOME)) {
        $candidates.Add((Join-Path $HOME "jdk-17"))
    }
    $candidates.Add("C:\Program Files\Android\Android Studio\jbr")
    $candidates.Add("C:\Program Files\Eclipse Adoptium\jdk-17")

    foreach ($candidate in $candidates) {
        $javaExe = Join-Path $candidate "bin\java.exe"
        if (Test-Path -LiteralPath $javaExe -PathType Leaf) {
            return (Resolve-Path -LiteralPath $candidate).Path
        }
    }
    return ""
}

function Resolve-AndroidSdk {
    $candidates = New-Object System.Collections.Generic.List[string]
    if (-not [string]::IsNullOrWhiteSpace($env:ANDROID_HOME)) {
        $candidates.Add($env:ANDROID_HOME.Trim())
    }
    if (-not [string]::IsNullOrWhiteSpace($env:ANDROID_SDK_ROOT)) {
        $candidates.Add($env:ANDROID_SDK_ROOT.Trim())
    }
    if (-not [string]::IsNullOrWhiteSpace($env:LOCALAPPDATA)) {
        $candidates.Add((Join-Path $env:LOCALAPPDATA "Android\Sdk"))
    }

    foreach ($candidate in $candidates) {
        if (Test-Path -LiteralPath $candidate -PathType Container) {
            return (Resolve-Path -LiteralPath $candidate).Path
        }
    }
    return ""
}

$flutter = Resolve-FlutterBinary -Requested $FlutterPath
Write-Host "Using Flutter: $flutter" -ForegroundColor Cyan

$javaHome = Resolve-JavaHome
if (-not [string]::IsNullOrWhiteSpace($javaHome)) {
    $env:JAVA_HOME = $javaHome
    $javaBin = Join-Path $javaHome "bin"
    if ($env:PATH -notlike "$javaBin*") {
        $env:PATH = "$javaBin;$env:PATH"
    }
    Write-Host "Using JAVA_HOME: $javaHome" -ForegroundColor Cyan
}

$androidSdk = Resolve-AndroidSdk
if (-not [string]::IsNullOrWhiteSpace($androidSdk)) {
    $env:ANDROID_HOME = $androidSdk
    $env:ANDROID_SDK_ROOT = $androidSdk
    Write-Host "Using ANDROID_HOME: $androidSdk" -ForegroundColor Cyan
}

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

# Ensure Android runner scaffold exists and manifest/Gradle are patched idempotently.
& (Join-Path $PSScriptRoot "configure-android-scaffold.ps1") -FlutterPath $flutter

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

    $buildArgs = New-Object System.Collections.Generic.List[string]
    $buildArgs.Add("build")
    $buildArgs.Add("apk")
    $buildArgs.Add("--release")
    if ($SplitPerAbi) {
        $buildArgs.Add("--split-per-abi")
    }
    foreach ($arg in $defineArgs) {
        $buildArgs.Add($arg)
    }

    Write-Host "Building Android release APK..." -ForegroundColor Cyan
    & $flutter @buildArgs | Out-Host
    if ($LASTEXITCODE -ne 0) {
        throw "flutter build apk --release failed (exit $LASTEXITCODE)."
    }
} finally {
    Pop-Location
    if (-not $hadPubspecLock -and (Test-Path -LiteralPath $pubspecLockPath -PathType Leaf)) {
        Remove-Item -LiteralPath $pubspecLockPath -Force
    }
}

if (Test-Path -LiteralPath $distDir) {
    Remove-Item -LiteralPath $distDir -Recurse -Force
}
New-Item -ItemType Directory -Path $distDir -Force | Out-Null

if ($SplitPerAbi) {
    $abiApks = @(Get-ChildItem -LiteralPath $apkOutputDir -Filter "app-*-release.apk" -ErrorAction SilentlyContinue)
    if ($abiApks.Count -eq 0) {
        throw "Build completed without producing expected ABI APKs in: $apkOutputDir"
    }
    Write-Host ""
    Write-Host "Build succeeded!" -ForegroundColor Green
    foreach ($apk in $abiApks) {
        $dest = Join-Path $distDir $apk.Name.Replace("app-", "skim-sci-")
        Copy-Item -LiteralPath $apk.FullName -Destination $dest -Force
        $info = Get-Item -LiteralPath $dest
        $sizeMb = [math]::Round($info.Length / 1MB, 2)
        Write-Host "  APK        : $($info.FullName) ($sizeMb MB)"
    }
} else {
    $builtApk = Join-Path $apkOutputDir "app-release.apk"
    if (-not (Test-Path -LiteralPath $builtApk -PathType Leaf)) {
        throw "Build completed without producing expected APK: $builtApk"
    }
    Copy-Item -LiteralPath $builtApk -Destination $distApk -Force
    $apkInfo = Get-Item -LiteralPath $distApk
    $sizeMb = [math]::Round($apkInfo.Length / 1MB, 2)
    Write-Host ""
    Write-Host "Build succeeded!" -ForegroundColor Green
    Write-Host "  APK        : $($apkInfo.FullName)"
    Write-Host "  Size       : $sizeMb MB"
    Write-Host "  Built at   : $($apkInfo.LastWriteTime.ToString('yyyy-MM-dd HH:mm:ss'))"
}

if ($Install) {
    $adbCmd = Get-Command adb -ErrorAction SilentlyContinue
    $adb = if ($null -ne $adbCmd -and -not [string]::IsNullOrWhiteSpace($adbCmd.Source)) {
        $adbCmd.Source
    } elseif (-not [string]::IsNullOrWhiteSpace($androidSdk)) {
        Join-Path $androidSdk "platform-tools\adb.exe"
    } else {
        ""
    }
    if ([string]::IsNullOrWhiteSpace($adb) -or -not (Test-Path -LiteralPath $adb -PathType Leaf)) {
        throw "Could not find adb.exe to install APK. Install Android Platform-Tools or sideload manually from $distDir."
    }
    $targetApk = if ($SplitPerAbi) {
        $arm64 = Join-Path $distDir "skim-sci-arm64-v8a-release.apk"
        if (Test-Path -LiteralPath $arm64 -PathType Leaf) { $arm64 } else { (Get-ChildItem -LiteralPath $distDir -Filter "*.apk" | Select-Object -First 1).FullName }
    } else {
        $distApk
    }
    Write-Host "Installing $targetApk via adb..." -ForegroundColor Cyan
    & $adb install -r $targetApk | Out-Host
    if ($LASTEXITCODE -ne 0) {
        throw "adb install failed (exit $LASTEXITCODE)."
    }
    Write-Host "Installed on connected Android device!" -ForegroundColor Green
}
