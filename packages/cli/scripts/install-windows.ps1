# Installe la CLI et le host Paradev en natif sur Windows (sans WSL).
#
#   powershell -ExecutionPolicy Bypass -File install-windows.ps1 [-Archive <superset-win32-x64.tar.gz>] [-Org <organizationId>] [-ApiKey <sk_live_...>]
#
# - Sans -Archive : télécharge la dernière build de la branche windows-natif
#   depuis les releases du fork (tag `windows-natif-latest`).
# - Installe dans %LOCALAPPDATA%\Paradev\cli et ajoute bin\ au PATH utilisateur.
# - Connecte la CLI (clé API si fournie, sinon `paradev auth login`).
# - Enregistre la tâche planifiée « Paradev Host » : démarre à l'ouverture de
#   session, sans fenêtre, et redémarre en cas d'échec.
param(
	[string]$Archive,
	[string]$Org,
	[string]$ApiKey,
	[string]$Repo = "Lockxii/paradev-windows",
	[string]$InstallDir = (Join-Path $env:LOCALAPPDATA "Paradev\cli")
)
$ErrorActionPreference = "Stop"
$ProgressPreference = "SilentlyContinue"

function Step($msg) { Write-Host "==> $msg" -ForegroundColor Cyan }

if (-not $Archive) {
	Step "Téléchargement de la dernière build ($Repo, windows-natif-latest)"
	$Archive = Join-Path $env:TEMP "superset-win32-x64.tar.gz"
	Invoke-WebRequest -UseBasicParsing -OutFile $Archive `
		"https://github.com/$Repo/releases/download/windows-natif-latest/superset-win32-x64.tar.gz"
}
$Archive = (Resolve-Path $Archive).Path

# Arrêter un host déjà installé avant de remplacer ses fichiers.
$task = Get-ScheduledTask -TaskName "Paradev Host" -ErrorAction SilentlyContinue
if ($task) {
	Step "Arrêt du host en cours"
	Stop-ScheduledTask -TaskName "Paradev Host" -ErrorAction SilentlyContinue
	Get-Process node, superset -ErrorAction SilentlyContinue |
		Where-Object { $_.Path -and $_.Path.StartsWith($InstallDir, [StringComparison]::OrdinalIgnoreCase) } |
		Stop-Process -Force -ErrorAction SilentlyContinue
	Start-Sleep -Seconds 1
}

Step "Installation dans $InstallDir"
if (Test-Path $InstallDir) { Remove-Item -Recurse -Force $InstallDir }
New-Item -ItemType Directory -Force $InstallDir | Out-Null
tar -xzf $Archive -C $InstallDir
if ($LASTEXITCODE -ne 0) { throw "Extraction impossible : $Archive" }
$bin = Join-Path $InstallDir "bin"
$exe = Join-Path $bin "superset.exe"
& $exe --version

$userPath = [Environment]::GetEnvironmentVariable("Path", "User")
if (-not (($userPath -split ";") -contains $bin)) {
	Step "Ajout de $bin au PATH utilisateur"
	[Environment]::SetEnvironmentVariable("Path", (($userPath.TrimEnd(";"), $bin) -join ";"), "User")
}
$env:Path = "$bin;$env:Path"

if ($ApiKey) {
	Step "Connexion avec la clé API"
	$env:PARADEV_API_KEY = $ApiKey
} else {
	& $exe auth whoami --json 2>$null | Out-Null
	if ($LASTEXITCODE -ne 0) {
		Step "Connexion à ton compte Paradev (une fenêtre de navigateur va s'ouvrir)"
		& $exe auth login
		if ($LASTEXITCODE -ne 0) { throw "Connexion Paradev échouée" }
	}
}
if (-not $Org) {
	$Org = (& $exe auth whoami --json | ConvertFrom-Json).organizationId
}
if (-not $Org) { throw "Organisation introuvable : passe -Org <organizationId>" }

Step "Tâche planifiée « Paradev Host » (organisation $Org)"
$argsLine = "start --org $Org"
$action = New-ScheduledTaskAction -Execute $exe -Argument $argsLine -WorkingDirectory $env:USERPROFILE
$trigger = New-ScheduledTaskTrigger -AtLogOn -User $env:USERNAME
$settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
	-StartWhenAvailable -RestartCount 999 -RestartInterval (New-TimeSpan -Minutes 1) `
	-ExecutionTimeLimit ([TimeSpan]::Zero) -MultipleInstances IgnoreNew
# S4U : tourne sans fenêtre de console, sans stocker de mot de passe.
$principal = New-ScheduledTaskPrincipal -UserId "$env:USERDOMAIN\$env:USERNAME" -LogonType S4U -RunLevel Limited
if ($ApiKey) {
	# La tâche n'hérite pas de la variable de session : la clé est stockée dans la config CLI par `auth login --api-key` si dispo.
	& $exe auth login --api-key $ApiKey 2>$null | Out-Null
}
Register-ScheduledTask -TaskName "Paradev Host" -Action $action -Trigger $trigger -Settings $settings `
	-Principal $principal -Description "Paradev host natif (fork windows-natif)" -Force | Out-Null
Start-ScheduledTask -TaskName "Paradev Host"

Step "Vérification"
$ok = $false
for ($i = 0; $i -lt 40; $i++) {
	Start-Sleep -Milliseconds 750
	$status = & $exe status --json 2>$null | ConvertFrom-Json -ErrorAction SilentlyContinue
	if ($status -and $status.healthy) { $ok = $true; break }
}
if ($ok) {
	Write-Host "Paradev host natif opérationnel (hostId $($status.hostId))." -ForegroundColor Green
} else {
	Write-Warning "Le host ne répond pas encore. Journal : $env:USERPROFILE\.superset\host\$Org\host-service.log"
}
