# Installs the APK on the connected phone and starts it. The keys are entered in the app's own setup screen.
param([string]$Apk = "$PSScriptRoot\build\app\outputs\flutter-apk\app-arm64-v8a-release.apk")
$ErrorActionPreference = "Stop"
adb install -r -g $Apk
adb shell am start -n dev.orion.vision.os/dev.orion.vision.MainActivity | Out-Null
Write-Host "Orion Vision started"
