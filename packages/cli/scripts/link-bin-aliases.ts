import { copyFileSync, rmSync, symlinkSync } from "node:fs";
import { join } from "node:path";
import { CLI_BIN_ALIASES } from "../src/lib/bin-aliases";

/**
 * Relative links, so the tarball, install.sh, Homebrew and `superset update` all carry them.
 * Windows has no unprivileged symlinks: copy `superset.exe` to `<alias>.exe` instead.
 */
export function linkBinAliases(binDir: string, windows = false): void {
	for (const alias of CLI_BIN_ALIASES) {
		if (windows) {
			const aliasPath = join(binDir, `${alias}.exe`);
			rmSync(aliasPath, { force: true });
			copyFileSync(join(binDir, "superset.exe"), aliasPath);
			continue;
		}
		const linkPath = join(binDir, alias);
		rmSync(linkPath, { force: true });
		symlinkSync("superset", linkPath);
	}
}
