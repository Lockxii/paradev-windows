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
	[string]$InstallDir = (Join-Path $env:LOCALAPPDATA "Paradev\cli"),
	# CI : pas de connexion au compte, la tâche est enregistrée puis retirée sans être lancée.
	[switch]$CiCheck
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

# Extraire d'abord à côté : l'ancienne installation reste en place (et le host
# en ligne) pendant l'extraction, qui est longue sous Windows Defender.
$staging = "$InstallDir.new"
$backup = "$InstallDir.old"
Step "Extraction de la nouvelle version"
if (Test-Path $staging) { Remove-Item -Recurse -Force $staging }
New-Item -ItemType Directory -Force $staging | Out-Null
tar -xzf $Archive -C $staging
if ($LASTEXITCODE -ne 0) { throw "Extraction impossible : $Archive" }
& (Join-Path $staging "bin\superset.exe") --version
if ($LASTEXITCODE -ne 0) { throw "La nouvelle version ne démarre pas" }

$task = Get-ScheduledTask -TaskName "Paradev Host" -ErrorAction SilentlyContinue
function Stop-InstalledHost {
	if ($task) { Stop-ScheduledTask -TaskName "Paradev Host" -ErrorAction SilentlyContinue }
	for ($i = 0; $i -lt 20; $i++) {
		$procs = Get-Process -ErrorAction SilentlyContinue |
			Where-Object { $_.Path -and $_.Path.StartsWith("$InstallDir\", [StringComparison]::OrdinalIgnoreCase) }
		if (-not $procs) { return }
		$procs | Stop-Process -Force -ErrorAction SilentlyContinue
		Start-Sleep -Milliseconds 500
	}
}

Step "Remplacement de l'installation"
if (Test-Path $InstallDir) {
	Stop-InstalledHost
	if (Test-Path $backup) { Remove-Item -Recurse -Force $backup -ErrorAction SilentlyContinue }
	$moved = $false
	for ($i = 0; $i -lt 20 -and -not $moved; $i++) {
		try { Rename-Item $InstallDir (Split-Path $backup -Leaf) -ErrorAction Stop; $moved = $true }
		catch { Start-Sleep -Milliseconds 500; Stop-InstalledHost }
	}
	if (-not $moved) {
		# Fichier verrouillé : on relance l'ancienne version plutôt que de tout casser.
		if ($task) { Start-ScheduledTask -TaskName "Paradev Host" }
		throw "Impossible de remplacer $InstallDir (fichier verrouillé). Ancienne version relancée."
	}
}
Rename-Item $staging (Split-Path $InstallDir -Leaf)
if (Test-Path $backup) { Remove-Item -Recurse -Force $backup -ErrorAction SilentlyContinue }
$bin = Join-Path $InstallDir "bin"
$exe = Join-Path $bin "superset.exe"
& $exe --version

$userPath = [Environment]::GetEnvironmentVariable("Path", "User")
if (-not (($userPath -split ";") -contains $bin)) {
	Step "Ajout de $bin au PATH utilisateur"
	[Environment]::SetEnvironmentVariable("Path", (($userPath.TrimEnd(";"), $bin) -join ";"), "User")
}
$env:Path = "$bin;$env:Path"

if ($CiCheck) {
	if (-not $Org) { throw "-CiCheck demande -Org" }
} elseif ($ApiKey) {
	# Stockée dans la config CLI : la tâche planifiée n'hérite pas des variables de cette session.
	Step "Connexion avec la clé API"
	& $exe auth login --api-key $ApiKey
	if ($LASTEXITCODE -ne 0) { throw "Clé API refusée" }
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
# conhost --headless : console invisible (Windows 10 1809+), pas de fenêtre au démarrage.
$argsLine = "--headless `"$exe`" start --org $Org"
$action = New-ScheduledTaskAction -Execute "$env:SystemRoot\System32\conhost.exe" -Argument $argsLine -WorkingDirectory $env:USERPROFILE
$trigger = New-ScheduledTaskTrigger -AtLogOn -User $env:USERNAME
$settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
	-StartWhenAvailable -RestartCount 999 -RestartInterval (New-TimeSpan -Minutes 1) `
	-ExecutionTimeLimit ([TimeSpan]::Zero) -MultipleInstances IgnoreNew
# Session interactive de l'utilisateur : pas de droits admin requis, pas de mot de passe stocké.
$principal = New-ScheduledTaskPrincipal -UserId "$env:USERDOMAIN\$env:USERNAME" -LogonType Interactive -RunLevel Limited
Register-ScheduledTask -TaskName "Paradev Host" -Action $action -Trigger $trigger -Settings $settings `
	-Principal $principal -Description "Paradev host natif (fork windows-natif)" -Force | Out-Null
if ($CiCheck) {
	$t = Get-ScheduledTask -TaskName "Paradev Host"
	if ($t.Actions[0].Arguments -notmatch [regex]::Escape($exe)) { throw "Action de tâche inattendue : $($t.Actions[0].Arguments)" }
	Unregister-ScheduledTask -TaskName "Paradev Host" -Confirm:$false
	Write-Host "[install] CI OK : install, PATH et tâche planifiée vérifiés" -ForegroundColor Green
	exit 0
}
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
