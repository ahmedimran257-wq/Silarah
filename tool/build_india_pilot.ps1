param(
  [string]$Defines = "$env:USERPROFILE\silarah\config\staging-device.local.json",
  [switch]$DayPassPreview,
  [switch]$DayPassLicenseTest,
  [switch]$BuildRingTest,
  [switch]$ProfileSurfaceTest,
  [switch]$SignupStepTest,
  [string]$SdkConfig = 'config/dev.local.json'
)
$ErrorActionPreference = 'Stop'
Push-Location (Join-Path $PSScriptRoot '..')
$old = $env:SILARAH_QA_PACKAGE
$created = $false
try {
  $config = Get-Content -Raw -LiteralPath $Defines | ConvertFrom-Json
  $stagingSupabaseRef = 'ykmgkrveucslglxvcyss'
  if ([string]$config.SUPABASE_URL -cne "https://$stagingSupabaseRef.supabase.co") { throw 'Staging config required' }
  foreach ($name in @('SILARAH_INDIA_PILOT', 'SILARAH_INDIA_MEMBER_TOOLS', 'SILARAH_MEMBER_STAGING_REF', 'SILARAH_MEMBER_RELEASE_REF', 'SILARAH_LICENSE_DAY_PASS', 'SILARAH_PREVIEW_DAY_PASS')) {
    if ($config.PSObject.Properties.Name -contains $name) { throw "Unexpected staging override: $name" }
  }
  $local = 'android/app/src/debug/google-services.json'
  if (Test-Path -LiteralPath $local) {throw 'Existing Android debug configuration found'}
  $google = Get-Content -Raw -LiteralPath 'android/app/google-services.json' | ConvertFrom-Json
  if ($google.client.Count -ne 1 -or $google.project_info.project_id -ne $config.FIREBASE_PROJECT_ID -or
      $google.client[0].client_info.mobilesdk_app_id -ne $config.FIREBASE_ANDROID_APP_ID) {throw 'Unexpected Firebase configuration'}
  if ($SignupStepTest -and ($ProfileSurfaceTest -or $DayPassLicenseTest -or $BuildRingTest -or $DayPassPreview)) {
    throw 'Signup tests require a separate staging build'
  }
  if ($ProfileSurfaceTest -and ($DayPassLicenseTest -or $BuildRingTest -or $DayPassPreview)) {
    throw 'Profile UI tests require a separate staging build'
  }
  if ($DayPassLicenseTest) {
    if ($BuildRingTest) {throw 'The ring test requires the separate staging package'}
    if ($DayPassPreview) {throw 'License testing cannot use preview prices'}
    if ($google.client[0].client_info.android_client_info.package_name -cne 'com.silarah.app') {throw 'Play package mismatch'}
    & "$PSScriptRoot/verify_revenuecat_play_offering.ps1" -Config $SdkConfig -DayPassQA
    $sdk = Get-Content -Raw -LiteralPath $SdkConfig | ConvertFrom-Json
    if ($sdk.REVENUECAT_ANDROID_KEY -cnotmatch '^goog_[A-Za-z0-9]+$') {throw 'Expected a Play public SDK key'}
    # Pass only the public Play SDK key. Never inherit other fields from the SDK config.
    $env:SILARAH_QA_PACKAGE = 'play-license'
    flutter build apk --debug --no-pub --split-per-abi --target-platform android-arm64 "--dart-define-from-file=$Defines" --dart-define=SILARAH_INDIA_PILOT=true "--dart-define=SILARAH_MEMBER_STAGING_REF=$stagingSupabaseRef" "--dart-define=REVENUECAT_ANDROID_KEY=$($sdk.REVENUECAT_ANDROID_KEY)" --dart-define=REVENUECAT_TEST_KEY= --dart-define=SILARAH_LICENSE_DAY_PASS=true
    if ($LASTEXITCODE -ne 0) {throw 'Play license QA APK build failed'}
    New-Item -ItemType Directory -Path 'build/qa' -Force | Out-Null
    Move-Item -LiteralPath 'build/app/outputs/flutter-apk/app-arm64-v8a-debug.apk' -Destination 'build/qa/day-pass-license-arm64.apk' -Force
    Write-Host 'Billing QA build only. Requires a dedicated Play license tester device. Check the test card before proceeding.'
    return
  }
  $google.client[0].client_info.android_client_info.package_name = 'com.silarah.app.staging'
  [IO.File]::WriteAllText((Join-Path $PWD $local),($google | ConvertTo-Json -Depth 30),[Text.UTF8Encoding]::new($false))
  $created = $true
  $env:SILARAH_QA_PACKAGE = 'india-pilot'
  $previewOptions = @()
  if ($SignupStepTest) {
    $previewOptions = @('--target=integration_test/signup_steps_test.dart')
  }
  if ($ProfileSurfaceTest) {
    $previewOptions = @('--target=integration_test/profile_surfaces_test.dart')
  }
  if ($DayPassPreview) {
    $previewOptions = @('--dart-define=SILARAH_PREVIEW_DAY_PASS=true',
      '--dart-define=QA_PASS_PRICE=₹15','--dart-define=QA_MONTH_PRICE=₹299',
      '--dart-define=QA_QUARTER_PRICE=₹749')
  }
  flutter build apk --debug --no-pub --split-per-abi --target-platform android-arm64 "--dart-define-from-file=$Defines" --dart-define=SILARAH_INDIA_PILOT=true "--dart-define=SILARAH_MEMBER_STAGING_REF=$stagingSupabaseRef" --dart-define=REVENUECAT_ANDROID_KEY= --dart-define=REVENUECAT_TEST_KEY= @previewOptions
  if ($LASTEXITCODE -ne 0) {throw 'Staging APK build failed'}
  if ($BuildRingTest) {
    & ./android/gradlew.bat -p android :app:assembleDebugAndroidTest -Ptarget-platform=android-arm64 -Psplit-per-abi=true
    if ($LASTEXITCODE -ne 0) {throw 'Staging ring instrumentation build failed'}
  }
} finally {
  if ($created) {Remove-Item -LiteralPath $local}
  $env:SILARAH_QA_PACKAGE=$old
  Pop-Location
}
