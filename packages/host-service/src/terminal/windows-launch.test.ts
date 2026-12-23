import { describe, expect, test } from "bun:test";
import { spawnSync } from "node:child_process";
import { mkdtempSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import {
	agentCommandText,
	buildPromptCommandString,
	envOverlayPrefix,
} from "@superset/shared/agent-prompt-launch";
import {
	isPowerShellName,
	parsePosixLaunch,
	stageWindowsLaunch,
} from "./windows-launch";

const TRICKY = `Fais "ça" avec l'apostrophe, $HOME, \`tick\`, C:\\chemin\\x\nligne 2 ; & | < > % ! ^`;
const ENV = { CODEX_HOME: "C:\\Users\\me\\.codex", QUOTE: "a'b" };
const BASE = `${envOverlayPrefix(ENV)}${agentCommandText("codex", ["--model", "gpt-6.3-astra", "--"])}`;

describe("parsePosixLaunch", () => {
	test("env prefix + inline single-quoted prompt", () => {
		const cmd = `${BASE} '${TRICKY.replaceAll("'", "'\\''")}'`;
		expect(parsePosixLaunch(cmd)).toEqual({
			env: ENV,
			argv: ["codex", "--model", "gpt-6.3-astra", "--", TRICKY],
		});
	});

	test("argv heredoc transport with suffix", () => {
		const cmd = buildPromptCommandString({
			command: BASE,
			suffix: "--json",
			transport: "argv",
			prompt: TRICKY,
			randomId: "abcd-1234",
		});
		expect(parsePosixLaunch(cmd)?.argv).toEqual([
			"codex",
			"--model",
			"gpt-6.3-astra",
			"--",
			TRICKY,
			"--json",
		]);
	});

	test("stdin heredoc transport", () => {
		const cmd = buildPromptCommandString({
			command: "amp",
			transport: "stdin",
			prompt: TRICKY,
			randomId: "1",
		});
		expect(parsePosixLaunch(cmd)).toEqual({
			env: {},
			argv: ["amp"],
			stdin: TRICKY,
		});
	});

	test("user commands are left to PowerShell", () => {
		for (const cmd of [
			"Write-Output ('a'+'b')",
			"git status",
			"Get-ChildItem 'C:\\x'",
			"npm run dev",
		]) {
			expect(parsePosixLaunch(cmd)).toBeNull();
		}
	});

	test("shell names", () => {
		expect(isPowerShellName("powershell.exe")).toBe(true);
		expect(isPowerShellName("pwsh")).toBe(true);
		expect(isPowerShellName("bash")).toBe(false);
	});
});

// End to end on Windows: PowerShell types the staged line, the launcher
// spawns a real program, and the program must see the exact argv and env.
describe.skipIf(process.platform !== "win32")("Windows launcher", () => {
	const dir = mkdtempSync(join(tmpdir(), "win-launch-"));
	const printer = join(dir, "print.js");
	writeFileSync(
		printer,
		"process.stdout.write(JSON.stringify({argv:process.argv.slice(2),env:process.env.QUOTE,codex:process.env.CODEX_HOME}))",
	);
	const node =
		spawnSync("where.exe", ["node"], { encoding: "utf8" })
			.stdout.split(/\r?\n/)[0]
			?.trim() || "node";

	function runLine(line: string): unknown {
		const res = spawnSync(
			"powershell.exe",
			["-NoProfile", "-NonInteractive", "-Command", line],
			{ encoding: "utf8", env: { ...process.env } },
		);
		const out = res.stdout.trim();
		if (!out.startsWith("{")) throw new Error(`no output: ${res.stderr}`);
		return JSON.parse(out.slice(out.indexOf("{")));
	}

	test(".exe gets the exact prompt", () => {
		const cmd = `${envOverlayPrefix(ENV)}${agentCommandText(node, [printer, "--"])} '${TRICKY.replaceAll("'", "'\\''")}'`;
		const launch = parsePosixLaunch(cmd);
		expect(launch).not.toBeNull();
		const line = stageWindowsLaunch("test-exe", launch!, node);
		expect(line).not.toBeNull();
		expect(runLine(line!)).toEqual({
			argv: ["--", TRICKY],
			env: ENV.QUOTE,
			codex: ENV.CODEX_HOME,
		});
	});

	test(".cmd shim (npm-style) gets the prompt, newlines as spaces", () => {
		const shim = join(dir, "agentshim.cmd");
		writeFileSync(shim, `@"${node}" "%~dp0print.js" %*\r\n`);
		const launch = parsePosixLaunch(
			`${envOverlayPrefix(ENV)}${agentCommandText("agentshim", ["--"])} '${TRICKY.replaceAll("'", "'\\''")}'`,
		);
		launch!.env.PATH = `${dir};${process.env.PATH ?? ""}`;
		const line = stageWindowsLaunch("test-cmd", launch!, node);
		expect(runLine(line!)).toEqual({
			argv: ["--", TRICKY.replace("\n", " ")],
			env: ENV.QUOTE,
			codex: ENV.CODEX_HOME,
		});
	});
});
