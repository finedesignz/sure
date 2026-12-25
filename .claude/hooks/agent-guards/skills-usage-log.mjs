#!/usr/bin/env node
// PreToolUse on the MCP Factory skills tool: log get/find/asset/bootstrap calls (JSONL) to measure
// which skills are used. Never prints, never blocks.
import { readInput, log } from './lib.mjs';
const inp = readInput();
const ti = inp.tool_input || {};
const a = ti.args || {};
// Search text and paths are free-form and may hold private values, so only the search text's length is
// kept. Action and skill are kept only when they look like identifiers.
const id = (v, re) => (typeof v === 'string' && v.length <= 80 && re.test(v) && !/[0-9a-f]{32}/.test(v) ? v : null);
log('skills-usage.jsonl', {
  ts: new Date().toISOString(), session: inp.session_id, tool: inp.tool_name,
  action: id(ti.action, /^[a-z_]{1,32}$/),
  skill: id(a.skill || a.name, /^([a-z0-9-]+\/)?[a-z0-9-]+:[a-z0-9-]+$/),
  query_chars: typeof a.query === 'string' ? a.query.length : null,
});
process.exit(0);
