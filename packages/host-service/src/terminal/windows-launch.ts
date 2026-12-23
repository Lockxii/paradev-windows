/**
 * Agent launches on Windows terminals.
 *
 * Launch commands are composed as POSIX shell text (env-assignment prefix,
 * single-quoted args, heredoc or `"$(cat file)"` prompt transports) and typed
 * into the terminal's shell. On Windows that shell is PowerShell, which parses
 * none of it — and Windows PowerShell 5.1 also mangles embedded double quotes
 * when it passes arguments to native programs.
 *
 * So for a PowerShell terminal the host parses the POSIX launch into
 * {env, argv, stdin}, stages it as a JSON spec, and types one short line that
 * runs a tiny Node launcher (the host's own runtime) on it. Node spawns the
 * agent directly with correct Windows argument quoting, attached to the same
 * ConPTY console, and exits with its code. The spec deletes itself on read.
 */
import { randomBytes } from "node:crypto";
import { readFileSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { parsePromptHeredocCommand } from "@superset/shared/agent-prompt-launch";
import { parse } from "shell-quote";

export interface ParsedLaunch {
	env: Record<string, string>;
	argv: string[];
	/** Bytes fed to the agent's stdin (stdin prompt transport). */
	stdin?: string;
}

const ENV_ASSIGNMENT = /^([A-Za-z_][A-Za-z0-9_]*)=([\s\S]*)$/;
const SINGLE_QUOTED = "'(?:[^']|'\\\\'')*'";
const ARGV_CAT_FILE = new RegExp(
	`^([\\s\\S]+?) "\\$\\(cat (${SINGLE_QUOTED})\\)"([^\\n]*)$`,
);
const STDIN_FILE = new RegExp(`^([\\s\\S]+?) < (${SINGLE_QUOTED})$`);

export function isPowerShellName(shellName: string): boolean {
	const name = shellName.toLowerCase().replace(/\.exe$/, "");
	return name === "powershell" || name === "pwsh";
}

function unquoteSingle(quoted: string): string {
	return quoted.slice(1, -1).replaceAll("'\\''", "'");
}

/** Plain words only: any shell operator means it isn't a simple launch. */
function words(text: string): string[] | null {
	const tokens = parse(text, (key) => `$${key}`);
	if (tokens.some((token) => typeof token !== "string")) return null;
	return tokens as string[];
}

/**
 * Parse a POSIX launch command. Returns null for anything that is not a
 * plain `[ENV=v …] program args… [prompt transport]` launch, and for
 * commands with no POSIX-only syntax — those are typed into PowerShell as
 * written (a user's own `--command` is PowerShell, not POSIX).
 */
export function parsePosixLaunch(commandText: string): ParsedLaunch | null {
	let head = commandText;
	let promptArg: string | undefined;
	let stdin: string | undefined;
	let suffix = "";
	let posixOnly = false;

	const heredoc = parsePromptHeredocCommand(commandText);
	if (heredoc) {
		posixOnly = true;
		head = heredoc.command;
		if (heredoc.transport === "stdin") stdin = heredoc.prompt;
		else {
			promptArg = heredoc.prompt;
			suffix = heredoc.suffix ?? "";
		}
	} else {
		const catArg = ARGV_CAT_FILE.exec(commandText);
		const stdinFile = catArg ? null : STDIN_FILE.exec(commandText);
		try {
			if (catArg?.[1] && catArg[2]) {
				posixOnly = true;
				head = catArg[1];
				promptArg = readFileSync(unquoteSingle(catArg[2]), "utf8").replace(
					/\n+$/,
					"",
				);
				suffix = catArg[3] ?? "";
			} else if (stdinFile?.[1] && stdinFile[2]) {
				posixOnly = true;
				head = stdinFile[1];
				stdin = readFileSync(unquoteSingle(stdinFile[2]), "utf8");
			}
		} catch {
			return null;
		}
	}

	const headWords = words(head);
	const suffixWords = suffix.trim() ? words(suffix) : [];
	if (!headWords || !suffixWords) return null;

	const env: Record<string, string> = {};
	let i = 0;
	for (; i < headWords.length; i++) {
		const match = ENV_ASSIGNMENT.exec(headWords[i] ?? "");
		if (!match?.[1]) break;
		env[match[1]] = match[2] ?? "";
		posixOnly = true;
	}
	const argv = headWords.slice(i);
	if (argv.length === 0) return null;
	if (promptArg !== undefined) argv.push(promptArg);
	argv.push(...suffixWords);

	// No env prefix or prompt transport: only quoting could differ. Quoted
	// args without backslashes mean the same in POSIX and here; anything else
	// (bare words, Windows paths) is better left to PowerShell as typed.
	if (!posixOnly && !(/['"]/.test(commandText) && !commandText.includes("\\")))
		return null;
	return { env, argv, ...(stdin !== undefined ? { stdin } : {}) };
}

const LAUNCHER_SOURCE = String.raw`"use strict";
const { spawn } = require("child_process");
const fs = require("fs");
const path = require("path");
const specPath = process.argv[2];
const spec = JSON.parse(fs.readFileSync(specPath, "utf8"));
try { fs.rmSync(specPath, { force: true }); } catch {}
// Windows env names are case-insensitive: an override replaces every casing.
const env = { ...process.env };
for (const [k, v] of Object.entries(spec.env || {})) {
  for (const existing of Object.keys(env)) if (existing.toUpperCase() === k.toUpperCase()) delete env[existing];
  env[k] = v;
}
delete env.ELECTRON_RUN_AS_NODE;
const pathKey = Object.keys(env).find((k) => k.toUpperCase() === "PATH") || "PATH";
function resolveProgram(cmd) {
  if (/[\\/]/.test(cmd)) return cmd;
  const exts = (env.PATHEXT || ".COM;.EXE;.BAT;.CMD").split(";").filter(Boolean);
  for (const dir of String(env[pathKey] || "").split(";")) {
    if (!dir) continue;
    const candidates = path.extname(cmd) ? [cmd] : exts.map((e) => cmd + e.toLowerCase());
    for (const c of candidates) {
      const p = path.join(dir, c);
      try { if (fs.statSync(p).isFile()) return p; } catch {}
    }
  }
  return cmd;
}
// cmd.exe quoting (cross-spawn's rules): batch shims can't take raw argv.
const META = /([()\][%!^"` + "`" + String.raw`<>&|;, *?])/g;
function cmdArg(arg) {
  let a = String(arg).replace(/\r?\n/g, " ");
  a = a.replace(/(?=(\\+?)?)\1"/g, '$1$1\\"').replace(/(?=(\\+?)?)\1$/, "$1$1");
  return ('"' + a + '"').replace(META, "^$1").replace(META, "^$1");
}
const program = resolveProgram(spec.argv[0]);
const args = spec.argv.slice(1);
const stdio = [spec.stdin === undefined ? "inherit" : "pipe", "inherit", "inherit"];
let child;
if (/\.(cmd|bat)$/i.test(program)) {
  const line = [program.replace(META, "^$1"), ...args.map(cmdArg)].join(" ");
  child = spawn(env.ComSpec || "cmd.exe", ["/d", "/s", "/c", '"' + line + '"'], { env, stdio, windowsVerbatimArguments: true });
} else {
  child = spawn(program, args, { env, stdio });
}
if (spec.stdin !== undefined) child.stdin.end(spec.stdin.endsWith("\n") ? spec.stdin : spec.stdin + "\n");
// Ctrl+C reaches every process on the console: let the agent decide.
process.on("SIGINT", () => {});
child.on("error", (e) => { process.stderr.write("[paradev] " + spec.argv[0] + ": " + e.message + "\r\n"); process.exit(127); });
child.on("exit", (code) => process.exit(code == null ? 1 : code));
`;

let launcherPath: string | null = null;

function ensureLauncher(): string {
	if (launcherPath) return launcherPath;
	const path = join(tmpdir(), `superset-win-launcher-${process.pid}.cjs`);
	writeFileSync(path, LAUNCHER_SOURCE, "utf8");
	launcherPath = path;
	return path;
}

function psQuote(value: string): string {
	return `'${value.replaceAll("'", "''")}'`;
}

/**
 * Stage `launch` and return the PowerShell line that runs it, or null when
 * staging failed (the caller then types the command as is).
 */
export function stageWindowsLaunch(
	terminalId: string,
	launch: ParsedLaunch,
	runtime: string = process.execPath,
): string | null {
	try {
		const launcher = ensureLauncher();
		const safeId = terminalId.replace(/[^\w-]/g, "_").slice(0, 40);
		const specPath = join(
			tmpdir(),
			`superset-launch-${safeId}-${randomBytes(4).toString("hex")}.json`,
		);
		writeFileSync(specPath, JSON.stringify(launch), {
			mode: 0o600,
			flag: "wx",
		});
		const run = `& ${psQuote(runtime)} ${psQuote(launcher)} ${psQuote(specPath)}`;
		// Under the desktop app the host runs inside Electron: make its binary
		// act as Node for this one call (the launcher strips it for the agent).
		return process.versions.electron && runtime === process.execPath
			? `$env:ELECTRON_RUN_AS_NODE='1'; ${run}; Remove-Item Env:ELECTRON_RUN_AS_NODE`
			: run;
	} catch (error) {
		console.error("[terminal] failed to stage Windows agent launch", error);
		return null;
	}
}
