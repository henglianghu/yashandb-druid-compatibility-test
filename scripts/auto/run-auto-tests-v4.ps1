param(

    [string]$BaseUrl = 'http://localhost:18080'

)



$ErrorActionPreference = 'Stop'



function Section([string]$msg) {

    Write-Host ''

    Write-Host ('==== ' + $msg + ' ====') -ForegroundColor Cyan

}



function Check([bool]$cond, [string]$okMsg, [string]$failMsg) {

    if ($cond) {

        Write-Host ('[PASS] ' + $okMsg) -ForegroundColor Green

        return $true

    }

    Write-Host ('[FAIL] ' + $failMsg) -ForegroundColor Red

    return $false

}



function PostForm($url, $body) {

    return Invoke-RestMethod $url -Method POST -Body $body -ContentType 'application/x-www-form-urlencoded'

}



function Test-V4ApiPresent([string]$baseUrl) {

    try {

        $null = Invoke-WebRequest ($baseUrl + '/api/db/joinList') -Method GET -UseBasicParsing

        return $true

    } catch {

        $resp = $_.Exception.Response

        if ($null -ne $resp -and [int]$resp.StatusCode -eq 404) {

            return $false

        }

        throw

    }

}



$base = $BaseUrl.TrimEnd('/')

$v3Path = Join-Path $PSScriptRoot 'run-auto-tests-v3.ps1'



Section 'Prerequisite: run-auto-tests-v3 (full regression)'

$p = Start-Process -FilePath 'powershell.exe' -ArgumentList @(

    '-NoProfile',

    '-ExecutionPolicy', 'Bypass',

    '-File', $v3Path,

    '-BaseUrl', $base

) -Wait -PassThru -NoNewWindow



if ($p.ExitCode -ne 0) {

    Write-Host '[FAIL] v3 regression failed; skip v4 extensions.' -ForegroundColor Red

    exit $p.ExitCode

}



Section 'Preflight: v4 extension endpoints on server'

if (-not (Test-V4ApiPresent $base)) {

    Write-Host '[FAIL] GET /api/db/joinList returned 404.' -ForegroundColor Red

    Write-Host '       The running app is an older build without v4 REST APIs.' -ForegroundColor Yellow

    Write-Host '       Fix: in yashandb-druid-compatibility-test run: mvn package -DskipTests' -ForegroundColor Yellow

    Write-Host '       Then restart Spring Boot and run this script again.' -ForegroundColor Yellow

    exit 1

}



$allPass = $true



Section 'S-06 JOIN + second table (init + ref + joinList)'

Invoke-RestMethod ($base + '/api/db/init') -Method POST | Out-Null



$joinMainId = 401

$joinName = 'auto_join_main_v4'

$refId = 99001

$refNote = 'auto_join_ref_note_v4'



PostForm ($base + '/api/db/insert') @{ id = $joinMainId; name = $joinName } | Out-Null

$refIns = PostForm ($base + '/api/db/ref/insert') @{ refId = $refId; testId = $joinMainId; note = $refNote }

$allPass = (Check ($refIns.rows -eq 1) 'ref insert rows=1' 'ref insert rows != 1') -and $allPass



$jl = Invoke-RestMethod ($base + '/api/db/joinList') -Method GET

$joinFound = $false

foreach ($row in $jl) {

    if ($row.id -eq $joinMainId -and $row.note -eq $refNote) {

        $joinFound = $true

        break

    }

}

$allPass = (Check $joinFound 'joinList contains expected NOTE for main id' 'joinList missing expected row') -and $allPass



Section 'S-07 batch insert (Stat fingerprint diversity)'

$batchStart = 8101

$batchCount = 10

$prefix = 'vx4_'

$batchResp = PostForm ($base + '/api/db/batchInsert') @{ startId = $batchStart; count = $batchCount; namePrefix = $prefix }

$allPass = (Check ($batchResp.rows -eq $batchCount) 'batchInsert total rows' 'batchInsert rows mismatch') -and $allPass



$list = Invoke-RestMethod ($base + '/api/db/list') -Method GET

$batchFound = 0

foreach ($i in $batchStart..($batchStart + $batchCount - 1)) {

    foreach ($item in $list) {

        if ($item.id -eq $i -and $item.name -eq ($prefix + $i)) {

            $batchFound++

            break

        }

    }

}

$allPass = (Check ($batchFound -eq $batchCount) 'list verifies all batch rows' 'list missing some batch rows') -and $allPass



Section 'Cleanup extension test data'

Invoke-RestMethod ($base + '/api/db/ref/deleteByTestId?testId=' + $joinMainId) -Method DELETE | Out-Null

Invoke-RestMethod ($base + '/api/db/delete?id=' + $joinMainId) -Method DELETE | Out-Null

foreach ($i in $batchStart..($batchStart + $batchCount - 1)) {

    Invoke-RestMethod ($base + '/api/db/delete?id=' + $i) -Method DELETE | Out-Null

}



Section 'Result (v4)'

if ($allPass) {

    Write-Host '[AUTO TEST RESULT] PASS (v3 + v4 extensions)' -ForegroundColor Green

    exit 0

}

Write-Host '[AUTO TEST RESULT] FAIL (v4 extensions)' -ForegroundColor Red

exit 1


