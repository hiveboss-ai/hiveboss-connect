#!/usr/bin/env node
// HiveBoss Connect plugin: F55's local door mark, run with Node like every plugin hook (decision
// 2026-11-04-plugin-hooks-node).
//
//   door-state.mjs mark-door   PostToolUse on door_open: a door_open that worked, so the session has a HiveBoss room
//
// The mark is an empty file <session>.door in session-state.mjs's sessions folder (${CLAUDE_PLUGIN_DATA}/sessions,
// mode 700, pruned with the rest after 7 days). session-state.mjs reads it: a session in a room leaves its handoff
// in the room (the server's hook_handoff), so pre-compact marks nothing for it and after-compact stays quiet. A
// refused door_open marks nothing. Its own file rather than a session-state.mjs subcommand: session-state.mjs is the
// port of session-state.sh with its seven subcommands (connector-plugin-hooks-node.test.ts), and F55 plugs in beside it.
//
// Runs on this machine only: no network, no token; reads only the hook's JSON. Never blocks: every path exits 0 and
// prints nothing.
import { realpathSync, readFileSync } from "node:fs";
import { join } from "node:path";
import { fileURLToPath } from "node:url";

import { inputOf, SID_OK, sessionsDir, stringField, touch } from "./session-state.mjs";

/** One hook call: the action, the raw hook JSON and the environment in; exit code 0 and no stdout out. */
export function run(action, raw, env = process.env) {
	const out = { exitCode: 0, stdout: "" };
	try {
		if (action !== "mark-door") return out;
		const input = inputOf(raw);
		const sid = stringField(input, raw, "session_id");
		if (!SID_OK.test(sid)) return out;
		// A refused open is an error result (isError) or the door's own refusal ("ok":false inside its text).
		const flat = raw.replace(/\n/g, "");
		if (/"isError"\s*:\s*true|\\?"ok\\?"\s*:\s*false/.test(flat)) return out;
		// F55 (review of PR #2171): only an open HiveBoss can bind exactly, by this call's tool use id, makes this a room
		// session. Without it the binding may fail, and HiveBoss then has no note to give, so the STATE.md reminder stays.
		if (!stringField(input, raw, "tool_use_id")) return out;
		if (!/\\?"handoffBinding\\?"\s*:\s*\\?"tool_use/.test(flat)) return out;
		const dir = sessionsDir(env, sid);
		if (dir) touch(join(dir, `${sid}.door`));
		return out;
	} catch {
		return { exitCode: 0, stdout: "" };
	}
}

function readStdin() {
	try {
		return readFileSync(0, "utf8");
	} catch {
		return "";
	}
}

/** True when Node was started with this file (not when a test imports it). Symlinks and, on Windows, drive-letter case do not matter. */
function invokedDirectly() {
	try {
		const argv1 = process.argv[1];
		if (!argv1) return false;
		const a = realpathSync(argv1);
		const b = realpathSync(fileURLToPath(import.meta.url));
		return process.platform === "win32" ? a.toLowerCase() === b.toLowerCase() : a === b;
	} catch {
		return false;
	}
}

if (invokedDirectly()) {
	run(process.argv[2] || "", readStdin());
	process.exitCode = 0;
}
