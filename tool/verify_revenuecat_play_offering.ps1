param(
    [string]$Config = 'config/prod.local.json',
    [switch]$DayPassQA,
    [switch]$BeforeDayPassLaunch
)

$ErrorActionPreference = 'Stop'
$configPath = Resolve-Path -LiteralPath $Config -ErrorAction Stop
$configuration = Get-Content -LiteralPath $configPath -Raw | ConvertFrom-Json
$publicKey = [string]$configuration.REVENUECAT_ANDROID_KEY
if (-not $publicKey.StartsWith('goog_')) {
    throw 'REVENUECAT_ANDROID_KEY must be a Google Play app key.'
}

# Only read offering configuration. This does not purchase or grant access.
$headers = @{
    Authorization = "Bearer $publicKey"
    'X-Platform' = 'android'
}
$syntheticUser = "pre-release-offering-check-$([guid]::NewGuid())"
$response = Invoke-RestMethod -Headers $headers -Uri (
    "https://api.revenuecat.com/v1/subscribers/$syntheticUser/offerings"
)
$current = @($response.offerings | Where-Object identifier -eq $response.current_offering_id)
if ($current.Count -ne 1) {
    throw 'Expected exactly one current Google Play offering.'
}
$expected = @{
    '$rc_monthly' = @('silarah_monthly', 'monthly')
    '$rc_three_month' = @('silarah_three_month', 'three-month')
}
if ($current[0].identifier -cne 'default') {
    throw 'The live Play offering must be the public default.'
}
if (-not $BeforeDayPassLaunch) {
    $expected['day_pass'] = @('silarah_day_pass', 'day-pass')
}
$packages = @($current[0].packages)
if ($packages.Count -ne $expected.Count) {
    throw "Expected $($expected.Count) packages in the public Play offering."
}
foreach ($packageId in $expected.Keys) {
    $matching = @($packages | Where-Object identifier -eq $packageId)
    if ($matching.Count -ne 1) {
        throw "Missing or duplicate Play package: $packageId"
    }
    $package = $matching[0]
    if ($package.platform_product_identifier -cne $expected[$packageId][0] -or
        $package.platform_product_plan_identifier -cne $expected[$packageId][1]) {
        throw "Incorrect Play product/base-plan mapping for $packageId"
    }
    Write-Host "$packageId -> $($package.platform_product_identifier):$($package.platform_product_plan_identifier)"
}
Write-Host "Google Play offering verified: $($current[0].identifier)"
if ($DayPassQA) {
    $qaId = 'qa_india_day_pass'
    $isolated = @($response.offerings | Where-Object identifier -CEQ $qaId)
    if ($isolated.Count -ne 1 -or $response.current_offering_id -ceq $qaId) {
        throw 'Expected a separate, non-current day pass offering.'
    }
    $expected['day_pass'] = @('silarah_day_pass', 'day-pass')
    $qaPackages = @($isolated[0].packages)
    if ($qaPackages.Count -ne $expected.Count) {
        throw 'Expected three subscription packages in the day pass QA offering.'
    }
    foreach ($id in $expected.Keys) {
        $items = @($qaPackages | Where-Object identifier -CEQ $id)
        if ($items.Count -ne 1 -or
            $items[0].platform_product_identifier -cne $expected[$id][0] -or
            $items[0].platform_product_plan_identifier -cne $expected[$id][1]) {
            throw "Incorrect QA product/base-plan mapping for $id"
        }
    }
    Write-Host "Verified $qaId with all three Play product and plan IDs."
}
Write-Host 'This is configuration evidence, not a Play purchase or entitlement test.'
