#!/usr/bin/env node
// PostToolUse (all tools): count the main session's tool calls and add a checkpoint note every N calls,
// plus a transcript-size note. Replaces the status-line context trigger, which is unproven in cloud.
// Warn-only. N = AGENT_GUARDS_CHECKPOINT_EVERY (default 150); size note at AGENT_GUARDS_TRANSCRIPT_MB (default 4).
import { statSync, appendFileSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { readInput, warn, stateDir } from './lib.mjs';
const inp = readInput();
if (inp.agent_id) process.exit(0); // subagents share the session id; the checkpoint is for the main context
const every = Number(process.env.AGENT_GUARDS_CHECKPOINT_EVERY || 150);
const mbLimit = Number(process.env.AGENT_GUARDS_TRANSCRIPT_MB || 4);
const sid = String(inp.session_id || 'unknown').replace(/[^\w-]/g, '').slice(0, 80) || 'unknown';
const base = join(stateDir(), `ctx-${sid}`);
// Parallel tool calls run this hook concurrently. Appending one byte per call never loses a count,
// and an exclusive create raises each note at most once. Calls that land together share the newest note.
appendFileSync(`${base}.calls`, '.');
const calls = statSync(`${base}.calls`).size;
const once = name => { try { writeFileSync(`${base}.${name}`, '', { flag: 'wx' }); return true; } catch { return false; } };
let mb = 0;
try { if (inp.transcript_path) mb = statSync(inp.transcript_path).size / 1048576; } catch { /* no transcript */ }
const notes = [];
const bucket = every > 0 ? Math.floor(calls / every) : 0;
if (bucket > 0 && once(`n${bucket}`)) notes.push(`${calls} tool calls this session.`);
if (mb >= mbLimit && once('size')) notes.push(`transcript is ${mb.toFixed(1)} MB.`);
if (notes.length) warn('PostToolUse', `context checkpoint: ${notes.join(' ')} If context is past ~40%, write the resume point to .planning/STATE.md, then /compact with a focus hint or continue in a fresh session; use subagents for exploration.`);
