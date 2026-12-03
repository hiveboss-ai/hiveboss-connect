// HiveBoss Connect plugin: how this Claude Code session runs, shared by the hooks that only speak to a person
// (session-log.mjs's diary ask, session-state.mjs's publish offer). No side effects on import.

const envOf = (env, name) => (typeof env[name] === "string" && env[name] !== "" ? env[name] : "");

/** A run nobody is watching: `claude -p` and the SDK (CLAUDE_CODE_ENTRYPOINT sdk-*), or a listener wake (HIVEBOSS_WAKE_ID). */
export function headless(env) {
	return /^sdk/i.test(envOf(env, "CLAUDE_CODE_ENTRYPOINT")) || envOf(env, "HIVEBOSS_WAKE_ID") !== "";
}

/** The plugin's off-switch values: off, false, 0, no (any case, trimmed). */
export const isOff = (v) => ["off", "false", "0", "no"].includes(String(v ?? "").trim().toLowerCase());
