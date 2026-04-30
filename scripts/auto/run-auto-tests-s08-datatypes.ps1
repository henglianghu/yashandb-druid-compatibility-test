param(
    [string]$BaseUrl = 'http://localhost:18080',
    [int]$StartId = 20000,
    [int]$Count = 30
)

$ErrorActionPreference = 'Stop'

function Assert-True([bool]$cond, [string]$msg) {
    if (-not $cond) {
        throw "[ASSERT FAIL] $msg"
    }
}

function PostForm($url, $body) {
    return Invoke-RestMethod $url -Method POST -Body $body -ContentType 'application/x-www-form-urlencoded'
}

$base = $BaseUrl.TrimEnd('/')

Write-Host "== S-08 Data types DML + complex SELECT ==" -ForegroundColor Cyan

# Ensure base tables exist (also used by other suites)
Invoke-RestMethod "$base/api/ping" -Method GET | Out-Null
try {
    Invoke-RestMethod "$base/api/db/meta" -Method GET | Out-Null
} catch {
    # ignore
}
Invoke-RestMethod "$base/api/db/init" -Method POST | Out-Null

# Init types table
try {
    Invoke-RestMethod "$base/api/db/types/init" -Method POST | Out-Null
} catch {
    if ($_.Exception.Message -match '\\(404\\)') {
        throw @"
[FAIL] /api/db/types/init returned 404 (endpoint not found).
This usually means the running Spring Boot app is an OLD build.

Fix:
- Rebuild and restart the app to load latest code, then rerun this script.

Self-check:
- GET  $base/api/ping
- POST $base/api/db/init

"@
    }
    throw
}

# Seed
$seed = PostForm "$base/api/db/types/seed" @{ startId = $StartId; count = $Count }
Assert-True ($seed.rows -eq $Count) ("seed rows expected=$Count actual=" + $seed.rows)

# Basic list
$list = Invoke-RestMethod "$base/api/db/types/list?limit=10" -Method GET
Assert-True ($list.Count -ge 1) "types/list should return rows"

# Complex select (subquery+agg+case+rownum)
$complex = Invoke-RestMethod "$base/api/db/types/selectComplex?minInt=3&prefix=txt_&limit=15" -Method GET
Assert-True ($complex.Count -ge 1) "types/selectComplex should return rows"

# Update by id
$idToUpdate = $StartId + 1
$upd = Invoke-RestMethod "$base/api/db/types/updateById?id=$idToUpdate&newText=upd" -Method PUT
Assert-True ($upd.rows -eq 1) ("updateById rows expected=1 actual=" + $upd.rows)

# Delete by int range
$delInt = Invoke-RestMethod "$base/api/db/types/deleteByIntRange?min=0&max=1" -Method DELETE
Assert-True ($delInt.rows -ge 0) "deleteByIntRange should not fail"

# Delete by varchar prefix (delete a small slice)
$delVc = Invoke-RestMethod "$base/api/db/types/deleteByVarcharPrefix?prefix=txt_$StartId" -Method DELETE
Assert-True ($delVc.rows -ge 0) "deleteByVarcharPrefix should not fail"

# Delete by date before (keep it safe: very old date -> usually 0; still validates predicate parsing)
$delDate = Invoke-RestMethod "$base/api/db/types/deleteByDateBefore?yyyyMMdd=2000-01-01" -Method DELETE
Assert-True ($delDate.rows -ge 0) "deleteByDateBefore should not fail"

# Delete by timestamp before (epoch 0 -> usually 0; validates timestamp bind)
$delTs = Invoke-RestMethod "$base/api/db/types/deleteByTimestampBefore?epochMs=0" -Method DELETE
Assert-True ($delTs.rows -ge 0) "deleteByTimestampBefore should not fail"

# Final list
$list2 = Invoke-RestMethod "$base/api/db/types/list?limit=10" -Method GET
Assert-True ($list2.Count -ge 0) "types/list after delete should not fail"

Write-Host "[PASS] S-08 data types suite done." -ForegroundColor Green

