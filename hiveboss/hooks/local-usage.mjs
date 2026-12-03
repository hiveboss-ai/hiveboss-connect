// HiveBoss Connect plugin: a person's own Claude token counts for their work diary (Polis agents-log-work-sessions
// REQ-ALS18, a SHOULD awaiting Adam's yes; canon skills/diary step 5: a person's own AI cost and tokens, from their own
// sessions on their own machine). Off by default; opt-in per person: "localSpend": true in ~/.config/hiveboss/diary.json
// (the canon skill's own config file), or HIVEBOSS_DIARY_LOCAL_SPEND=on. A Hive owner can turn on "Share token counts"
// for the whole Hive (diary_settings); then it is on for every member unless they opted out ("localSpend": false or
// HIVEBOSS_DIARY_LOCAL_SPEND=off), which always wins.
//
// Code only, never a model: it reads this computer's Claude Code transcripts (~/.claude/projects/*/*.jsonl, or
// $CLAUDE_CONFIG_DIR/projects), takes only each assistant message's usage token counts (input, output, cache write,
// cache read) and model for the local day, counts each message once, and sums them. No text, no file contents, no
// command lines are read into the result. The cost stays "not connected" (plan users pay no per-token price): no
// dollar figure is ever derived. Files modified today only: every session file (projects/<folder>/*.jsonl) and every
// subagent file (projects/<folder>/<session>/subagents/**/*.jsonl), with no file or byte cap (defect
// diary-token-count-complete, decision 2026-12-02-diary-token-count-complete). Each file is read line by line through
// one small buffer, never loaded whole; an unreadable file or a bad line is skipped. The hook gives the read a deadline:
// past it, no counts at all, never a partial total.
import { closeSync, openSync, readdirSync, readFileSync, readSync, statSync } from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";

export const LOCAL_USAGE_SOURCE = "local transcript";
/** The read buffer: memory stays at this plus the longest single line, whatever the file size. */
const CHUNK_BYTES = 1024 * 1024;
/** How deep the walk goes below <session>/subagents/ (only there; tool-results/, memory/ and the rest are never opened). */
const SUBAGENT_DEPTH = 3;

const envOf = (env, name) => (typeof env[name] === "string" && env[name] !== "" ? env[name] : "");
const isOn = (v) => ["on", "true", "1", "yes"].includes(String(v ?? "").trim().toLowerCase());

/** The local date (YYYY-MM-DD) of a time. */
export function localDateOf(ms) {
	const d = new Date(ms);
	return `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, "0")}-${String(d.getDate()).padStart(2, "0")}`;
}

const isOffWord = (v) => ["off", "false", "0", "no"].includes(String(v ?? "").trim().toLowerCase());

/**
 * REQ-ALS18: the person's own choice on this computer: true (opted in), false (opted out: "localSpend": false in
 * ~/.config/hiveboss/diary.json or HIVEBOSS_DIARY_LOCAL_SPEND=off), or null (no choice made). The environment wins.
 */
export function localSpendChoice(env = process.env) {
	if (isOn(env.HIVEBOSS_DIARY_LOCAL_SPEND)) return true;
	if (isOffWord(env.HIVEBOSS_DIARY_LOCAL_SPEND)) return false;
	try {
		const cfg = JSON.parse(readFileSync(join(envOf(env, "HOME") || homedir(), ".config", "hiveboss", "diary.json"), "utf8"));
		if (cfg?.localSpend === true) return true;
		if (cfg?.localSpend === false) return false;
	} catch {}
	return null;
}

/**
 * REQ-ALS18: whether this computer adds the person's token counts. Off by default. With the Hive's "Share token counts"
 * on (decision 2026-11-26-hive-share-token-counts), on unless the person opted out; with it off, only their own opt-in.
 */
export function localSpendOn(env = process.env, hiveShares = false) {
	const choice = localSpendChoice(env);
	return choice === null ? hiveShares === true : choice;
}

const n = (v) => (typeof v === "number" && Number.isFinite(v) && v >= 0 ? Math.round(v) : 0);

/**
 * Calls onLine(text) for each line of a file that contains one of `needles` (all lines when none), reading through one
 * reused buffer: a file is never loaded whole. A line that spans reads is joined once and searched whole, so a needle
 * split across two reads is still found. Returns "done", "error" (the file could not be opened or read; it is closed)
 * or "late" (the real clock passed deadlineAt, checked once per read). Never throws (an onLine error ends it as "error").
 */
export function forEachLine(path, onLine, { needles = [], chunkBytes = CHUNK_BYTES, deadlineAt = Infinity } = {}) {
	const pins = needles.map((x) => Buffer.from(x, "utf8"));
	const hit = (b) => pins.length === 0 || pins.some((p) => b.indexOf(p) !== -1);
	const emit = (b) => {
		if (hit(b)) onLine(b.toString("utf8"));
	};
	let fd;
	try {
		fd = openSync(path, "r");
		const buf = Buffer.allocUnsafe(Math.max(1, chunkBytes | 0));
		let pieces = [];
		for (;;) {
			if (Date.now() > deadlineAt) return "late";
			const got = readSync(fd, buf, 0, buf.length, null);
			if (got === 0) break;
			let from = 0;
			for (;;) {
				const nl = buf.indexOf(0x0a, from);
				if (nl === -1 || nl >= got) break;
				if (pieces.length) {
					pieces.push(Buffer.from(buf.subarray(from, nl)));
					emit(Buffer.concat(pieces));
					pieces = [];
				} else emit(buf.subarray(from, nl));
				from = nl + 1;
			}
			if (from < got) pieces.push(Buffer.from(buf.subarray(from, got)));
		}
		if (pieces.length) emit(Buffer.concat(pieces));
		return "done";
	} catch {
		return "error";
	} finally {
		if (fd !== undefined)
			try {
				closeSync(fd);
			} catch {}
	}
}

const listDir = (dir) => {
	try {
		return readdirSync(dir);
	} catch {
		return [];
	}
};

/** Today's transcript files: projects/<folder>/*.jsonl and projects/<folder>/<entry>/subagents/**\/*.jsonl. */
function todaysFiles(root, startOfDay) {
	const files = [];
	const take = (path) => {
		try {
			const st = statSync(path);
			if (st.isFile() && st.mtimeMs >= startOfDay) files.push(path);
		} catch {}
	};
	const walk = (dir, depth) => {
		for (const name of listDir(dir)) {
			if (name.endsWith(".jsonl")) take(join(dir, name));
			else if (depth < SUBAGENT_DEPTH) walk(join(dir, name), depth + 1);
		}
	};
	for (const p of listDir(root)) {
		for (const name of listDir(join(root, p))) {
			if (name.endsWith(".jsonl")) take(join(root, p, name));
			else walk(join(root, p, name, "subagents"), 1);
		}
	}
	return files;
}

/**
 * Today's token counts from this computer's Claude Code transcripts: { usage, late }. usage is null when there are none,
 * and always null when late (the deadline passed: never a partial total). opts: deadlineAt (real clock, ms), chunkBytes.
 */
export function localUsageRead(env = process.env, now = Date.now(), opts = {}) {
	const root = join(envOf(env, "CLAUDE_CONFIG_DIR") || join(envOf(env, "HOME") || homedir(), ".claude"), "projects");
	const today = localDateOf(now);
	const startOfDay = new Date(new Date(now).setHours(0, 0, 0, 0)).getTime();
	const seen = new Set();
	const sum = { input: 0, output: 0, cacheWrite: 0, cacheRead: 0 };
	const models = new Set();
	/** The same counts per model (at most 10 models; the rest under "other models"; at most 12 rows), so a reader can see Opus versus Sonnet. */
	const perModel = new Map();
	const readOpts = { needles: ['"usage"'], chunkBytes: opts.chunkBytes, deadlineAt: opts.deadlineAt };
	for (const path of todaysFiles(root, startOfDay)) {
		const status = forEachLine(
			path,
			(line) => {
				let d;
				try {
					d = JSON.parse(line);
				} catch {
					return;
				}
				const m = d?.message;
				const u = m?.usage;
				if (d?.type !== "assistant" || !u || typeof u !== "object") return;
				const at = Date.parse(d.timestamp ?? "");
				if (!Number.isFinite(at) || localDateOf(at) !== today) return;
				// One message is written as several lines with the same usage: count it once (across files too).
				const id = typeof m.id === "string" ? m.id : typeof d.requestId === "string" ? d.requestId : `${path}:${d.uuid ?? line.length}`;
				if (seen.has(id)) return;
				seen.add(id);
				sum.input += n(u.input_tokens);
				sum.output += n(u.output_tokens);
				sum.cacheWrite += n(u.cache_creation_input_tokens);
				sum.cacheRead += n(u.cache_read_input_tokens);
				const model = typeof m.model === "string" && m.model ? m.model.slice(0, 80) : "";
				if (model && models.size < 10) models.add(model);
				const key = !model ? "model not reported" : perModel.has(model) || perModel.size < 10 ? model : "other models";
				const pm = perModel.get(key) ?? { model: key, input: 0, output: 0, cacheWrite: 0, cacheRead: 0 };
				pm.input += n(u.input_tokens);
				pm.output += n(u.output_tokens);
				pm.cacheWrite += n(u.cache_creation_input_tokens);
				pm.cacheRead += n(u.cache_read_input_tokens);
				perModel.set(key, pm);
			},
			readOpts,
		);
		// An unreadable file is skipped; out of time means no counts at all.
		if (status === "late") return { usage: null, late: true };
	}
	if (seen.size === 0) return { usage: null, late: false };
	return { usage: { ...sum, ...(models.size ? { models: [...models] } : {}), ...(perModel.size ? { byModel: [...perModel.values()] } : {}), source: LOCAL_USAGE_SOURCE }, late: false };
}

/** Today's token counts from this computer's Claude Code transcripts, or null when there are none (or out of time). */
export function localUsageToday(env = process.env, now = Date.now(), opts = {}) {
	return localUsageRead(env, now, opts).usage;
}
