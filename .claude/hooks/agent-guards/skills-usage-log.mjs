#!/usr/bin/env node
// PreToolUse on the MCP Factory skills tool: log get/find/asset/bootstrap calls (JSONL) to measure
// which skills are used and which should fire but don't. Never prints, never blocks.
import { readInput, log } from './lib.mjs';
const inp = readInput();
const ti = inp.tool_input || {};
const a = ti.args || {};
// Search text is free-form, so keep emails and long token-like strings out of the log.
const query = typeof a.query === 'string'
  ? a.query.replace(/[\w.+-]+@[\w.-]+|[\w+/=-]{24,}/g, '[redacted]').slice(0, 200)
  : null;
log('skills-usage.jsonl', { ts: new Date().toISOString(), session: inp.session_id, cwd: inp.cwd, tool: inp.tool_name, action: ti.action || null, skill: a.skill || a.name || null, query });
process.exit(0);
