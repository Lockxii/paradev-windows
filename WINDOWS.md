# Paradev en natif sur Windows

Fork de [ParadevAI/Paradev](https://github.com/ParadevAI/Paradev) (MIT), branche `windows-natif`.
Pas de WSL : le host, les terminaux et l'app tournent directement sur Windows 10/11 x64.

## Installation

Tout est dans la release [`windows-natif-latest`](https://github.com/Lockxii/paradev-windows/releases/tag/windows-natif-latest),
reconstruite et testée par la CI à chaque push.

**Host + CLI** (indispensable pour que la machine soit pilotable depuis Paradev) — dans PowerShell :

```powershell
irm https://github.com/Lockxii/paradev-windows/releases/download/windows-natif-latest/install-windows.ps1 -OutFile $env:TEMP\install-paradev.ps1
powershell -ExecutionPolicy Bypass -File $env:TEMP\install-paradev.ps1
```

Le script :

- installe dans `%LOCALAPPDATA%\Paradev\cli` et ajoute `bin\` au PATH ;
- ouvre la connexion au compte Paradev (une fois) ;
- crée la tâche planifiée **Paradev Host**, qui démarre à l'ouverture de session, sans fenêtre, et redémarre en cas d'échec.

Pour vérifier : `paradev status`.

**App desktop** : `Paradev-Setup-win-x64.exe`, dans la même release. L'installateur n'est pas signé, donc
SmartScreen affiche un avertissement : *Informations complémentaires → Exécuter quand même*.
Il n'y a pas de mise à jour automatique sous Windows : relance l'installateur pour mettre à jour.

## Ce que le portage change

| Unix (upstream) | Windows (ce fork) |
| --- | --- |
| Socket Unix du démon PTY | Named pipe `\\.\pipe\superset-ptyd-…` |
| Passage des fd PTY au successeur | Désactivé (ConPTY ne le permet pas) : une mise à jour du démon redémarre les terminaux |
| `ps`, groupes de processus, tty | `Get-CimInstance Win32_Process`, `taskkill /T` |
| Shell `$SHELL` / login shell | PowerShell 7 (`pwsh`) si présent, sinon Windows PowerShell. `SUPERSET_WINDOWS_SHELL` force un autre shell |
| Snapshot d'environnement du login shell | Environnement du processus (déjà complet sous Windows) |
| Jobs d'agents en `bash -c` | `powershell -Command` |
| `systemd` / `launchd` | Tâche planifiée « Paradev Host » |
| Node `.tar.xz`, `superset-host` en shell | Node `.zip`, `superset-host.cmd`, `paradev.exe` |

## CI

`.github/workflows/windows-natif.yml`, sur `windows-latest` :

1. Build de la CLI et du host (`build:dist --target=win32-x64`), puis test de fumée `packages/cli/scripts/smoke-test.ps1`, qui vérifie :
   - le chargement des modules natifs ;
   - un spawn ConPTY ;
   - un aller-retour dans un vrai terminal PowerShell à travers le démon PTY sur named pipe ;
   - le démarrage du host et la base de chat.
2. Build de l'app Electron et de l'installateur NSIS.
3. Publication des deux dans la release `windows-natif-latest`.

## Limites connues

- Les sandboxes et l'archivage de sandbox restent Linux uniquement (comme upstream).
- `paradev hosts add` (installation par SSH) ne cible que macOS/Linux : pour Windows, utilise le script ci-dessus.
- Les fonctions macOS de l'app (transcription, réglages de notifications natifs) sont absentes, comme sous Linux.
