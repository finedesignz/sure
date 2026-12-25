#!/usr/bin/env node
// PreToolUse on the MCP Factory skills tool: log get/find/asset/bootstrap calls (JSONL) to measure
// which skills are used. Never prints, never blocks.
import { readInput, log } from './lib.mjs';
const inp = readInput();
const ti = inp.tool_input || {};
const a = ti.args || {};
// Search text is free-form and may hold private values, so only its length is kept. Action and skill
// are kept only when they look like identifiers.
const id = (v, re) => (typeof v === 'string' && v.length <= 80 && re.test(v) ? v : null);
log('skills-usage.jsonl', {
  ts: new Date().toISOString(), session: inp.session_id, cwd: inp.cwd, tool: inp.tool_name,
  action: id(ti.action, /^[a-z_]{1,32}$/),
  skill: id(a.skill || a.name, /^([a-z0-9-]+\/)?[a-z0-9-]+(:[a-z0-9-]+)?$/),
  query_chars: typeof a.query === 'string' ? a.query.length : null,
});
process.exit(0);
