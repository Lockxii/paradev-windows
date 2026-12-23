# Windows twin of smoke-test.sh: proves a built win32 distribution runs
# natively (no WSL): CLI binary, bundled node.exe, native addons, a real
# ConPTY spawn, and a host-service boot that answers health.check.
#
# Usage: pwsh packages/cli/scripts/smoke-test.ps1 <dist-dir>
param([Parameter(Mandatory = $true)][string]$Dist)
$ErrorActionPreference = "Stop"
$Dist = (Resolve-Path $Dist).Path
Write-Host "[smoke] dist=$Dist"

& "$Dist\bin\superset.exe" --version
if ($LASTEXITCODE -ne 0) { throw "superset.exe --version failed" }
& "$Dist\bin\paradev.exe" --version
if ($LASTEXITCODE -ne 0) { throw "paradev.exe --version failed" }
& "$Dist\lib\node.exe" --version
foreach ($f in "lib\host-service.js", "lib\pty-daemon.js", "bin\superset-host.cmd") {
	if (-not (Test-Path "$Dist\$f")) { throw "missing $f" }
}

$env:NODE_PATH = "$Dist\lib\node_modules"
Push-Location $env:TEMP
try {
	& "$Dist\lib\node.exe" -e @'
for (const m of ["better-sqlite3", "node-pty", "@parcel/watcher"]) { require(m); console.log("[smoke]", m, "OK"); }
const pty = require("node-pty");
const t = pty.spawn("cmd.exe", ["/d", "/c", "echo SPAWN_OK"], { name: "xterm", cols: 80, rows: 24, cwd: process.cwd(), env: process.env });
let got = "";
t.onData((d) => { got += d; });
t.onExit((e) => setTimeout(() => {
	if (got.includes("SPAWN_OK")) { console.log("[smoke] conpty spawn OK"); process.exit(0); }
	console.error("[smoke] conpty spawn FAIL exit=" + e.exitCode + " got=" + JSON.stringify(got)); process.exit(1);
}, 200));
setTimeout(() => { console.error("[smoke] conpty spawn timeout got=" + JSON.stringify(got)); process.exit(1); }, 15000);
'@
	if ($LASTEXITCODE -ne 0) { throw "native addon / ConPTY probe failed" }
} finally { Pop-Location }

Write-Host "[smoke] booting host service"
$hs = Join-Path $env:TEMP ("hs-" + [guid]::NewGuid())
New-Item -ItemType Directory $hs | Out-Null
$port = & "$Dist\lib\node.exe" -e 'const s=require("net").createServer();s.listen(0,"127.0.0.1",()=>{console.log(s.address().port);s.close()})'
$env:ORGANIZATION_ID = "00000000-0000-4000-8000-0000000000aa"
$env:AUTH_TOKEN = "smoke-test-token"
$env:SUPERSET_API_URL = "https://api.superset.sh"
$env:PORT = $port; $env:HOST_SERVICE_PORT = $port
$env:HOST_SERVICE_SECRET = "smoke-test-secret"
$env:HOST_DB_PATH = "$hs\host.db"
$env:HOST_MIGRATIONS_FOLDER = "$Dist\share\migrations"
$proc = Start-Process -FilePath "$Dist\lib\node.exe" -ArgumentList "`"$Dist\lib\host-service.js`"" `
	-RedirectStandardOutput "$hs\host.log" -RedirectStandardError "$hs\host.err" -PassThru -NoNewWindow
try {
	$healthy = $false
	for ($i = 0; $i -lt 120; $i++) {
		try { Invoke-WebRequest -UseBasicParsing -TimeoutSec 2 "http://127.0.0.1:$port/trpc/health.check" | Out-Null; $healthy = $true; break } catch {}
		if ($proc.HasExited) { break }
		Start-Sleep -Milliseconds 500
	}
	if (-not $healthy) {
		Get-Content "$hs\host.log", "$hs\host.err" -ErrorAction SilentlyContinue | Write-Host
		throw "host service never reached a healthy listening state"
	}
	Write-Host "[smoke] host service boot OK"
	Invoke-WebRequest -UseBasicParsing -TimeoutSec 10 -Headers @{ Authorization = "Bearer smoke-test-secret" } `
		"http://127.0.0.1:$port/chat-v3/trpc/listSessions?input=%7B%7D" | Out-Null
	Write-Host "[smoke] chat.db open OK"
	Write-Host "[smoke] all checks passed"
} finally {
	if (-not $proc.HasExited) { Stop-Process -Id $proc.Id -Force }
	Get-Content "$hs\host.log", "$hs\host.err" -ErrorAction SilentlyContinue | Select-Object -Last 40 | Write-Host
}
