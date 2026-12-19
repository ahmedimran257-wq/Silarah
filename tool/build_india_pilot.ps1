param([string]$Defines = "$env:USERPROFILE\silarah\config\staging-device.local.json")
$ErrorActionPreference = 'Stop'
Push-Location (Join-Path $PSScriptRoot '..')
$old = $env:SILARAH_QA_PACKAGE
$created = $false
try {
  $config = Get-Content -Raw -LiteralPath $Defines | ConvertFrom-Json
  $stagingSupabaseRef = 'ykmgkrveucslglxvcyss'
  if ([string]$config.SUPABASE_URL -cne "https://$stagingSupabaseRef.supabase.co") { throw 'Staging config required' }
  foreach ($name in @('SILARAH_INDIA_PILOT', 'SILARAH_INDIA_MEMBER_TOOLS', 'SILARAH_MEMBER_STAGING_REF', 'SILARAH_MEMBER_RELEASE_REF')) {
    if ($config.PSObject.Properties.Name -contains $name) { throw "Unexpected staging override: $name" }
  }
  $local = 'android/app/src/debug/google-services.json'
  if (Test-Path -LiteralPath $local) {throw 'Existing Android debug configuration found'}
  $google = Get-Content -Raw -LiteralPath 'android/app/google-services.json' | ConvertFrom-Json
  if ($google.client.Count -ne 1 -or $google.project_info.project_id -ne $config.FIREBASE_PROJECT_ID -or
      $google.client[0].client_info.mobilesdk_app_id -ne $config.FIREBASE_ANDROID_APP_ID) {throw 'Unexpected Firebase configuration'}
  $google.client[0].client_info.android_client_info.package_name = 'com.silarah.app.staging'
  [IO.File]::WriteAllText((Join-Path $PWD $local),($google | ConvertTo-Json -Depth 30),[Text.UTF8Encoding]::new($false))
  $created = $true
  $env:SILARAH_QA_PACKAGE = 'india-pilot'
  flutter build apk --debug --no-pub --split-per-abi --target-platform android-arm64 "--dart-define-from-file=$Defines" --dart-define=SILARAH_INDIA_PILOT=true "--dart-define=SILARAH_MEMBER_STAGING_REF=$stagingSupabaseRef" --dart-define=REVENUECAT_ANDROID_KEY= --dart-define=REVENUECAT_TEST_KEY=
  if ($LASTEXITCODE -ne 0) {throw 'Staging APK build failed'}
} finally {
  if ($created) {Remove-Item -LiteralPath $local}
  $env:SILARAH_QA_PACKAGE=$old
  Pop-Location
}
