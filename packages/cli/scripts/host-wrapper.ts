import { chmodSync, writeFileSync } from "node:fs";
import { join } from "node:path";

/** Homebrew links to this wrapper from its own `bin/`, so it follows links to find the `lib/` beside its real path. */
export const HOST_WRAPPER = `#!/bin/sh
self="$0"
while [ -L "$self" ]; do
	target="$(readlink "$self")"
	case "$target" in
		/*) self="$target" ;;
		*) self="$(dirname "$self")/$target" ;;
	esac
done
ROOT="$(cd -P "$(dirname "$self")/.." && pwd)"
export NODE_PATH="$ROOT/lib/node_modules"
exec "$ROOT/lib/node" "$ROOT/lib/host-service.js" "$@"
`;

/** Windows twin of HOST_WRAPPER: `bin\\superset-host.cmd` runs `lib\\node.exe lib\\host-service.js`. */
export const HOST_WRAPPER_CMD = [
	"@echo off",
	"setlocal",
	'set "ROOT=%~dp0.."',
	'set "NODE_PATH=%ROOT%\\lib\\node_modules"',
	'"%ROOT%\\lib\\node.exe" "%ROOT%\\lib\\host-service.js" %*',
	"",
].join("\r\n");

export function writeHostWrapper(binDir: string, windows = false): void {
	if (windows) {
		writeFileSync(join(binDir, "superset-host.cmd"), HOST_WRAPPER_CMD);
		return;
	}
	const wrapperPath = join(binDir, "superset-host");
	writeFileSync(wrapperPath, HOST_WRAPPER, { mode: 0o755 });
	chmodSync(wrapperPath, 0o755);
}
