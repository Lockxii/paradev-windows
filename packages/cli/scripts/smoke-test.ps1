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

Write-Host "[smoke] pty-daemon over named pipe"
$ptyJs = @'
const net = require("net"), { spawn } = require("child_process"), path = require("path");
const pipe = "\\\\.\\pipe\\superset-ptyd-smoke-" + process.pid;
const daemon = spawn(process.execPath, [path.join(process.argv[2], "lib", "pty-daemon.js"), "--socket=" + pipe],
  { stdio: ["ignore", "inherit", "inherit"], env: { ...process.env, NODE_PATH: path.join(process.argv[2], "lib", "node_modules") } });
const fail = (m) => { console.error("[smoke] pty-daemon FAIL: " + m); daemon.kill(); process.exit(1); };
setTimeout(() => fail("timeout"), 30000);
function frame(msg, payload) {
  const j = Buffer.from(JSON.stringify(msg)); const pl = payload ? Buffer.from(payload) : Buffer.alloc(0);
  const out = Buffer.alloc(8 + j.length + pl.length);
  out.writeUInt32BE(4 + j.length + pl.length, 0); out.writeUInt32BE(j.length, 4); j.copy(out, 8); pl.copy(out, 8 + j.length);
  return out;
}
let tries = 0;
(function connect() {
  const c = net.connect(pipe);
  c.on("error", () => { if (++tries > 60) fail("pipe never came up"); else setTimeout(connect, 250); });
  c.on("connect", () => {
    console.log("[smoke] pty-daemon pipe connect OK");
    let buf = Buffer.alloc(0), out = "", opened = { done: false };
    c.on("data", (d) => {
      buf = Buffer.concat([buf, d]);
      while (buf.length >= 4 && buf.length >= 4 + buf.readUInt32BE(0)) {
        const total = buf.readUInt32BE(0), jl = buf.readUInt32BE(4);
        const msg = JSON.parse(buf.subarray(8, 8 + jl).toString()); const pl = buf.subarray(8 + jl, 4 + total);
        buf = buf.subarray(4 + total);
        if (msg.type === "hello-ack") {
          c.write(frame({ type: "open", id: "s0", meta: { shell: "powershell.exe", argv: ["-NoLogo", "-NoProfile"], cols: 120, rows: 30 } }));
        } else if (msg.type === "open-ok") {
          console.log("[smoke] pty-daemon open OK");
          c.write(frame({ type: "subscribe", id: "s0", replay: true }));
          c.write(frame({ type: "input", id: "s0" }, "Write-Output ('PTY'+'_OK')\r\n"));
        } else if (msg.type === "output") {
          out += pl.toString();
          if (out.includes("PTY_OK") && !opened.done) {
            opened.done = true;
            console.log("[smoke] pty-daemon terminal round-trip OK");
            c.write(frame({ type: "list" }));
          }
        } else if (msg.type === "list-reply") {
          const s0 = (msg.sessions || []).find((x) => x.id === "s0");
          if (!s0 || !(s0.pid > 0)) fail("no live pid for s0: " + JSON.stringify(msg));
          console.log("[smoke] pty-daemon live ConPTY pid OK pid=" + s0.pid);
          c.write(frame({ type: "close", id: "s0" }));
          setTimeout(() => { daemon.kill(); process.exit(0); }, 300);
        } else if (msg.type === "error") { fail(JSON.stringify(msg)); }
      }
    });
    c.write(frame({ type: "hello", protocols: [2] }));
  });
})();
daemon.on("exit", (code) => fail("daemon exited " + code));
'@
$ptyJsPath = Join-Path $env:TEMP "smoke-ptyd.js"
Set-Content -Path $ptyJsPath -Value $ptyJs -Encoding UTF8
& "$Dist\lib\node.exe" $ptyJsPath $Dist
if ($LASTEXITCODE -ne 0) { throw "pty-daemon named-pipe check failed" }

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
