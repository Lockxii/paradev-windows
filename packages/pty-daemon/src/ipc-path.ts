/**
 * Windows has no Unix-domain socket files for the daemon's control channel:
 * Node's `net` speaks named pipes (`\\\\.\\pipe\\<name>`) through the very same
 * `listen(path)` / `createConnection({ path })` API, but a pipe is not a file —
 * it cannot be unlinked, chmod-ed or created under a directory.
 */
export const WINDOWS_PIPE_PREFIX = "\\\\.\\pipe\\";

export function isWindowsPipePath(socketPath: string): boolean {
	return socketPath.startsWith(WINDOWS_PIPE_PREFIX);
}

/** `\\\\.\\pipe\\superset-ptyd-<id>` for a short, already-unique id. */
export function windowsPipePath(name: string): string {
	return `${WINDOWS_PIPE_PREFIX}${name}`;
}

/**
 * Whether PTY master fds can be handed to a successor daemon. ConPTY sessions
 * are pipe handles owned by node-pty's conpty agent, not inheritable fds, so a
 * Windows daemon update ends its sessions instead of adopting them.
 */
export const SUPPORTS_FD_HANDOFF = process.platform !== "win32";
