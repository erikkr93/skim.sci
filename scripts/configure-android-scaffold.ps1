[CmdletBinding()]
param(
    [string]$FlutterPath = ""
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$repoRoot = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path
$clientDir = Join-Path $repoRoot "client"
$androidDir = Join-Path $clientDir "android"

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
        $candidates.Add((Join-Path $env:FLUTTER_ROOT "bin\flutter"))
    }
    if (-not [string]::IsNullOrWhiteSpace($HOME)) {
        $candidates.Add((Join-Path $HOME "flutter\bin\flutter.bat"))
        $candidates.Add((Join-Path $HOME "flutter\bin\flutter"))
    }

    foreach ($candidate in $candidates) {
        if (Test-Path -LiteralPath $candidate -PathType Leaf) {
            return (Resolve-Path -LiteralPath $candidate).Path
        }
    }

    throw "Could not find Flutter SDK. Pass -FlutterPath or set FLUTTER_BIN / add flutter/bin to PATH."
}

# 1. Scaffold client/android/ from a temporary project if absent (never touches lib/ or pubspec.yaml).
if (-not (Test-Path -LiteralPath $androidDir -PathType Container)) {
    $flutter = Resolve-FlutterBinary -Requested $FlutterPath
    $pubspecContent = Get-Content -LiteralPath (Join-Path $clientDir "pubspec.yaml") -Raw
    $pkgName = "skim_sci"
    if ($pubspecContent -match '(?m)^name:\s*([A-Za-z0-9_]+)\s*$') {
        $pkgName = $Matches[1]
    }
    $tempRoot = if (-not [string]::IsNullOrWhiteSpace($env:RUNNER_TEMP)) {
        $env:RUNNER_TEMP
    } elseif (-not [string]::IsNullOrWhiteSpace($env:TEMP)) {
        $env:TEMP
    } else {
        [System.IO.Path]::GetTempPath()
    }
    $scaffoldDir = Join-Path $tempRoot "_skim_sci_android_scaffold"
    if (Test-Path -LiteralPath $scaffoldDir) {
        Remove-Item -LiteralPath $scaffoldDir -Recurse -Force
    }
    Write-Host "Scaffolding client/android/ runner for $pkgName..." -ForegroundColor Cyan
    & $flutter create --platforms=android --org sci.skim --project-name $pkgName $scaffoldDir | Out-Host
    if ($LASTEXITCODE -ne 0) {
        throw "flutter create android scaffold failed (exit $LASTEXITCODE)."
    }
    Copy-Item -Path (Join-Path $scaffoldDir "android") -Destination $androidDir -Recurse -Force
    Remove-Item -LiteralPath $scaffoldDir -Recurse -Force
}

# 2. Idempotently patch AndroidManifest.xml.
$manifestPath = Join-Path $androidDir "app\src\main\AndroidManifest.xml"
if (-not (Test-Path -LiteralPath $manifestPath -PathType Leaf)) {
    throw "AndroidManifest.xml not found at: $manifestPath"
}

$manifest = Get-Content -LiteralPath $manifestPath -Raw -Encoding UTF8

# Update app display label to skim.sci.
$manifest = [regex]::Replace(
    $manifest,
    'android:label="skim_sci"',
    'android:label="skim.sci"'
)

# Ensure required permissions exist before <application.
$requiredPermissions = @(
    "android.permission.INTERNET",
    "android.permission.POST_NOTIFICATIONS",
    "android.permission.RECEIVE_BOOT_COMPLETED",
    "android.permission.WAKE_LOCK",
    "android.permission.VIBRATE"
)

$missingPermLines = New-Object System.Collections.Generic.List[string]
foreach ($perm in $requiredPermissions) {
    if ($manifest -notmatch [regex]::Escape("android:name=""$perm""")) {
        $missingPermLines.Add("    <uses-permission android:name=""$perm""/>")
    }
}
if ($missingPermLines.Count -gt 0) {
    $permBlock = ($missingPermLines -join "`n") + "`n    <application"
    $manifest = $manifest.Replace("    <application", $permBlock)
    if ($manifest -notmatch [regex]::Escape($requiredPermissions[0])) {
        $permBlockFallback = ($missingPermLines -join "`n") + "`n<application"
        $manifest = $manifest.Replace("<application", $permBlockFallback)
    }
}

# Ensure <queries> includes VIEW intents for https/http so url_launcher works on Android 11+.
if ($manifest -notmatch 'android\.intent\.action\.VIEW') {
    $viewIntents = @"
        <intent>
            <action android:name="android.intent.action.VIEW"/>
            <data android:scheme="https"/>
        </intent>
        <intent>
            <action android:name="android.intent.action.VIEW"/>
            <data android:scheme="http"/>
        </intent>
    </queries>
"@
    if ($manifest -match '</queries>') {
        $manifest = $manifest.Replace("    </queries>", $viewIntents)
        if ($manifest -notmatch 'android\.intent\.action\.VIEW') {
            $manifest = $manifest.Replace("</queries>", $viewIntents)
        }
    } else {
        $queriesBlock = "    <queries>`n$viewIntents`n</manifest>"
        $manifest = $manifest.Replace("</manifest>", $queriesBlock)
    }
}

Set-Content -LiteralPath $manifestPath -Value $manifest -Encoding UTF8 -NoNewline

# 3. Idempotently patch app/build.gradle.kts (Flutter 3.50+ default) or app/build.gradle (Groovy).
$gradleKtsPath = Join-Path $androidDir "app\build.gradle.kts"
$gradleGroovyPath = Join-Path $androidDir "app\build.gradle"

if (Test-Path -LiteralPath $gradleKtsPath -PathType Leaf) {
    $gradle = Get-Content -LiteralPath $gradleKtsPath -Raw -Encoding UTF8

    # Ensure Kotlin Android plugin is applied when kotlin { ... } block is present
    # (Flutter 3.50 template sets android.builtInKotlin=false but omits the plugin id).
    if ($gradle -match '\bkotlin\s*\{' -and
        $gradle -notmatch 'org\.jetbrains\.kotlin\.android' -and
        $gradle -notmatch 'id\("kotlin-android"\)') {
        $gradle = [regex]::Replace(
            $gradle,
            '(id\("com\.android\.application"\))',
            "`$1`n    id(""org.jetbrains.kotlin.android"")",
            1
        )
    }

    # Ensure compileSdk >= 37 (required by flutter_local_notifications 23+ & androidx.core 1.19+).
    if ($gradle -match 'compileSdk\s*=\s*flutter\.compileSdkVersion') {
        $gradle = [regex]::Replace($gradle, 'compileSdk\s*=\s*flutter\.compileSdkVersion', 'compileSdk = 37')
    } elseif ($gradle -match 'compileSdk\s*=\s*(\d+)') {
        $currentCompile = [int]$Matches[1]
        if ($currentCompile -lt 37) {
            $gradle = [regex]::Replace($gradle, 'compileSdk\s*=\s*\d+', 'compileSdk = 37')
        }
    }

    # Ensure minSdk >= 24.
    if ($gradle -match 'minSdk\s*=\s*flutter\.minSdkVersion') {
        $gradle = [regex]::Replace($gradle, 'minSdk\s*=\s*flutter\.minSdkVersion', 'minSdk = 24')
    } elseif ($gradle -match 'minSdk\s*=\s*(\d+)') {
        $currentMin = [int]$Matches[1]
        if ($currentMin -lt 24) {
            $gradle = [regex]::Replace($gradle, 'minSdk\s*=\s*\d+', 'minSdk = 24')
        }
    }

    # Ensure multiDexEnabled = true inside defaultConfig.
    if ($gradle -notmatch 'multiDexEnabled\s*=\s*true') {
        $gradle = [regex]::Replace(
            $gradle,
            '(minSdk\s*=\s*[^\r\n]+)',
            "`$1`n        multiDexEnabled = true",
            1
        )
    }

    # Enable core library desugaring inside compileOptions (required by flutter_local_notifications).
    if ($gradle -notmatch 'isCoreLibraryDesugaringEnabled\s*=\s*true') {
        $gradle = [regex]::Replace(
            $gradle,
            '(compileOptions\s*\{)',
            "`$1`n        isCoreLibraryDesugaringEnabled = true",
            1
        )
    }

    # Keep minify/shrink disabled on release so WorkManager/Gson/entry points stay intact.
    if ($gradle -match 'buildTypes\s*\{[\s\S]*?release\s*\{') {
        if ($gradle -notmatch 'isMinifyEnabled\s*=') {
            $gradle = [regex]::Replace(
                $gradle,
                '(release\s*\{)',
                "`$1`n            isMinifyEnabled = false`n            isShrinkResources = false",
                1
            )
        } else {
            $gradle = [regex]::Replace($gradle, 'isMinifyEnabled\s*=\s*true', 'isMinifyEnabled = false')
            $gradle = [regex]::Replace($gradle, 'isShrinkResources\s*=\s*true', 'isShrinkResources = false')
        }
    }

    # Add desugar_jdk_libs dependency.
    $desugarDepKts = 'coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.4")'
    if ($gradle -notmatch 'desugar_jdk_libs') {
        if ($gradle -match 'dependencies\s*\{') {
            $gradle = [regex]::Replace(
                $gradle,
                '(dependencies\s*\{)',
                "`$1`n    $desugarDepKts",
                1
            )
        } else {
            $gradle = $gradle.TrimEnd() + "`n`ndependencies {`n    $desugarDepKts`n}`n"
        }
    }

    Set-Content -LiteralPath $gradleKtsPath -Value $gradle -Encoding UTF8 -NoNewline
    Write-Host "Configured Android Gradle Kotlin DSL: $gradleKtsPath" -ForegroundColor Green
} elseif (Test-Path -LiteralPath $gradleGroovyPath -PathType Leaf) {
    $gradle = Get-Content -LiteralPath $gradleGroovyPath -Raw -Encoding UTF8

    if ($gradle -match 'compileSdkVersion\s+flutter\.compileSdkVersion') {
        $gradle = [regex]::Replace($gradle, 'compileSdkVersion\s+flutter\.compileSdkVersion', 'compileSdkVersion 37')
    } elseif ($gradle -match 'compileSdk\s+flutter\.compileSdkVersion') {
        $gradle = [regex]::Replace($gradle, 'compileSdk\s+flutter\.compileSdkVersion', 'compileSdk 37')
    }

    if ($gradle -match 'minSdkVersion\s+flutter\.minSdkVersion') {
        $gradle = [regex]::Replace($gradle, 'minSdkVersion\s+flutter\.minSdkVersion', 'minSdkVersion 24')
    } elseif ($gradle -match 'minSdk\s+flutter\.minSdkVersion') {
        $gradle = [regex]::Replace($gradle, 'minSdk\s+flutter\.minSdkVersion', 'minSdk 24')
    }

    if ($gradle -notmatch 'multiDexEnabled\s+true') {
        $gradle = [regex]::Replace(
            $gradle,
            '(minSdk(?:Version)?\s+[^\r\n]+)',
            "`$1`n        multiDexEnabled true",
            1
        )
    }

    if ($gradle -notmatch 'coreLibraryDesugaringEnabled\s+true') {
        $gradle = [regex]::Replace(
            $gradle,
            '(compileOptions\s*\{)',
            "`$1`n        coreLibraryDesugaringEnabled true",
            1
        )
    }

    $desugarDepGroovy = "coreLibraryDesugaring 'com.android.tools:desugar_jdk_libs:2.1.4'"
    if ($gradle -notmatch 'desugar_jdk_libs') {
        if ($gradle -match 'dependencies\s*\{') {
            $gradle = [regex]::Replace(
                $gradle,
                '(dependencies\s*\{)',
                "`$1`n    $desugarDepGroovy",
                1
            )
        } else {
            $gradle = $gradle.TrimEnd() + "`n`ndependencies {`n    $desugarDepGroovy`n}`n"
        }
    }

    Set-Content -LiteralPath $gradleGroovyPath -Value $gradle -Encoding UTF8 -NoNewline
    Write-Host "Configured Android Gradle Groovy DSL: $gradleGroovyPath" -ForegroundColor Green
} else {
    throw "Could not find app/build.gradle.kts or app/build.gradle under $androidDir"
}

# 4. Idempotently raise compileSdk floor on plugin library subprojects (e.g. file_picker, printing).
$rootGradleKtsPath = Join-Path $androidDir "build.gradle.kts"
$rootGradleGroovyPath = Join-Path $androidDir "build.gradle"

if (Test-Path -LiteralPath $rootGradleKtsPath -PathType Leaf) {
    $rootGradle = Get-Content -LiteralPath $rootGradleKtsPath -Raw -Encoding UTF8
    if ($rootGradle -notmatch 'LibraryExtension') {
        $subprojectPatch = @"
subprojects {
    if (name != "app") {
        afterEvaluate {
            extensions.findByType(com.android.build.api.dsl.LibraryExtension::class.java)?.apply {
                if ((compileSdk ?: 0) < 37) {
                    compileSdk = 37
                }
            }
        }
    }
}

"@
        $evalAnchor = [regex]::Match($rootGradle, '(?m)^subprojects\s*\{\s*\r?\n\s*project\.evaluationDependsOn\(":app"\)')
        if ($evalAnchor.Success) {
            $rootGradle = $rootGradle.Insert($evalAnchor.Index, $subprojectPatch)
        } else {
            $rootGradle = $rootGradle.TrimEnd() + "`n`n" + $subprojectPatch
        }
        Set-Content -LiteralPath $rootGradleKtsPath -Value $rootGradle -Encoding UTF8 -NoNewline
        Write-Host "Patched plugin subproject compileSdk floor in: $rootGradleKtsPath" -ForegroundColor Green
    }
} elseif (Test-Path -LiteralPath $rootGradleGroovyPath -PathType Leaf) {
    $rootGradle = Get-Content -LiteralPath $rootGradleGroovyPath -Raw -Encoding UTF8
    if ($rootGradle -notmatch 'compileSdkVersion\s*=\s*37' -and $rootGradle -notmatch 'compileSdk\s*=\s*37') {
        $subprojectPatchGroovy = @"
subprojects {
    if (name != 'app') {
        afterEvaluate { project ->
            if (project.hasProperty('android') && project.android.hasProperty('compileSdkVersion')) {
                def current = project.android.compileSdkVersion?.toString()?.replaceAll('[^0-9]', '')
                if (!current || current.toInteger() < 37) {
                    project.android.compileSdk = 37
                }
            }
        }
    }
}

"@
        $evalAnchor = [regex]::Match($rootGradle, '(?m)^subprojects\s*\{\s*\r?\n\s*project\.evaluationDependsOn\([''"]?:app[''"]?\)')
        if ($evalAnchor.Success) {
            $rootGradle = $rootGradle.Insert($evalAnchor.Index, $subprojectPatchGroovy)
        } else {
            $rootGradle = $rootGradle.TrimEnd() + "`n`n" + $subprojectPatchGroovy
        }
        Set-Content -LiteralPath $rootGradleGroovyPath -Value $rootGradle -Encoding UTF8 -NoNewline
        Write-Host "Patched plugin subproject compileSdk floor in: $rootGradleGroovyPath" -ForegroundColor Green
    }
}

Write-Host "Android manifest and Gradle configuration ready." -ForegroundColor Green
