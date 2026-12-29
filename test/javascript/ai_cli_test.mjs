// The AI sign-in service (ai-cli/) against stand-in command-line tools that answer the way
// each vendor's does.
import assert from "node:assert/strict";
import { chmod, mkdir, mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import path from "node:path";
import { after, before, describe, it } from "node:test";

import { classify, PROVIDERS } from "../../ai-cli/providers.mjs";
import { createBridge } from "../../ai-cli/server.mjs";

const TOKEN = "test-bridge-token-0123456789";

const CLAUDE = `#!/usr/bin/env node
const fs = require("fs"), path = require("path");
const args = process.argv.slice(2);
const creds = path.join(process.env.CLAUDE_CONFIG_DIR, ".credentials.json");
if (args[0] === "auth" && args[1] === "login") {
  process.stdout.write("Opening browser\\nIf the browser didn't open, visit:\\nhttps://claude.ai/oauth/authorize?code=true\\nPaste code here if prompted > ");
  process.stdin.once("data", (data) => {
    if (data.toString().trim() !== "good-code") { console.error("Login failed: invalid code"); process.exit(1); }
    fs.mkdirSync(path.dirname(creds), { recursive: true });
    fs.writeFileSync(creds, '{"claudeAiOauth":{}}');
    process.exit(0);
  });
} else if (args[0] === "auth") {
  process.exit(0);
} else {
  const input = fs.readFileSync(0, "utf8");
  if (input.includes("quota")) console.log(JSON.stringify({ is_error: true, result: "You've hit your usage limit" }));
  else if (input.includes("expired")) console.log(JSON.stringify({ is_error: true, result: "Not logged in · Please run /login" }));
  else console.log(JSON.stringify({ is_error: false, result: "ok", structured_output: { echo: input, args, env: Object.keys(process.env) }, usage: { input_tokens: 3, output_tokens: 2 } }));
}
`;

const CODEX = `#!/usr/bin/env node
const fs = require("fs"), path = require("path");
const args = process.argv.slice(2);
if (args[0] === "login") {
  console.log("Open \\u001b[94mhttps://auth.openai.com/codex/device\\u001b[0m\\nEnter this one-time code\\n  \\u001b[94mTHT5-S0O0D\\u001b[0m");
  setTimeout(() => { fs.writeFileSync(path.join(process.env.CODEX_HOME, "auth.json"), '{"tokens":{}}'); process.exit(0); }, 300);
} else if (args[0] === "exec") {
  const input = fs.readFileSync(0, "utf8");
  console.log(JSON.stringify({ type: "item.completed", item: { type: "agent_message", text: JSON.stringify({ input, args }) } }));
  console.log(JSON.stringify({ type: "turn.completed", usage: { input_tokens: 5, output_tokens: 4 } }));
}
`;

const GROK = `#!/usr/bin/env node
const fs = require("fs");
const args = process.argv.slice(2);
const prompt = fs.readFileSync(args[args.indexOf("--prompt-file") + 1], "utf8");
console.log(JSON.stringify({ text: "x", structuredOutput: { prompt, args }, usage: { input_tokens: 1, output_tokens: 1 } }));
`;

const AGY = `#!/usr/bin/env node
const fs = require("fs"), path = require("path");
const message = JSON.parse(fs.readFileSync(0, "utf8"));
const settings = JSON.parse(fs.readFileSync(path.join(process.env.HOME, ".gemini/antigravity-cli/settings.json"), "utf8"));
console.log(JSON.stringify({ event: "init", init: {} }));
console.log(JSON.stringify({ event: "result", result: { status: "SUCCESS", response: "\`\`\`json\\n" + JSON.stringify({ content: message.message.content, deny: settings.permissions.deny }) + "\\n\`\`\`", usage: { input_tokens: 7, output_tokens: 6 } } }));
`;

describe("ai-cli bridge", () => {
  let root, server, base, previousPath;

  before(async () => {
    root = await mkdtemp(path.join(tmpdir(), "ai-cli-test-"));
    const bin = path.join(root, "bin");
    await mkdir(bin);
    for (const [name, source] of Object.entries({ claude: CLAUDE, codex: CODEX, grok: GROK, agy: AGY })) {
      await writeFile(path.join(bin, name), source);
      await chmod(path.join(bin, name), 0o755);
    }
    previousPath = process.env.PATH;
    process.env.PATH = `${bin}:${previousPath}`;
    process.env.SECRET_KEY_BASE = "must-not-reach-a-tool";

    server = createBridge({ token: TOKEN, dataDir: path.join(root, "data"), isolate: false });
    await new Promise((resolve) => server.listen(0, "127.0.0.1", resolve));
    base = `http://127.0.0.1:${server.address().port}`;
  });

  after(async () => {
    server.close();
    process.env.PATH = previousPath;
    delete process.env.SECRET_KEY_BASE;
    await rm(root, { recursive: true, force: true });
  });

  async function call(method, pathname, body, token = TOKEN) {
    const response = await fetch(`${base}${pathname}`, {
      method,
      headers: { authorization: `Bearer ${token}`, "content-type": "application/json" },
      body: body && JSON.stringify(body),
    });
    return { status: response.status, body: await response.json() };
  }

  const credential = async (owner, provider, file, content = '{"tokens":{}}') => {
    const target = path.join(root, "data", "owners", owner, provider, file);
    await mkdir(path.dirname(target), { recursive: true });
    await writeFile(target, content);
  };

  it("refuses a wrong token and an owner that isn't a plain id", async () => {
    assert.equal((await call("GET", "/v1/owners/u1", undefined, "nope")).status, 403);
    assert.equal((await call("GET", "/v1/owners/..%2F..%2Fetc")).status, 404);
    assert.equal((await call("POST", "/v1/owners/u1/constructor/generate", { prompt: "x" })).status, 404);
  });

  it("signs in to Claude with a pasted code, then signs out", async () => {
    const started = await call("POST", "/v1/owners/alice/claude/login", {});
    assert.equal(started.body.state, "waiting");
    assert.equal(started.body.needs_code, true);
    assert.equal(started.body.url, "https://claude.ai/oauth/authorize?code=true");

    const done = await call("POST", "/v1/owners/alice/claude/code", { code: "good-code" });
    assert.equal(done.body.state, "signed_in");
    assert.equal((await call("GET", "/v1/owners/alice")).body.providers.claude.signed_in, true);

    await call("DELETE", "/v1/owners/alice/claude");
    assert.equal((await call("GET", "/v1/owners/alice")).body.providers.claude.signed_in, false);
  });

  it("reports a sign-in that fails", async () => {
    await call("POST", "/v1/owners/bob/claude/login", {});
    const done = await call("POST", "/v1/owners/bob/claude/code", { code: "bad-code" });
    assert.equal(done.body.state, "failed");
    assert.match(done.body.error, /invalid code/);
  });

  it("shows Codex's device code and notices when the sign-in finishes", async () => {
    const started = await call("POST", "/v1/owners/alice/codex/login", {});
    assert.equal(started.body.url, "https://auth.openai.com/codex/device");
    assert.equal(started.body.user_code, "THT5-S0O0D");
    assert.equal(started.body.needs_code, false);

    await new Promise((resolve) => setTimeout(resolve, 700));
    const status = await call("GET", "/v1/owners/alice");
    assert.equal(status.body.providers.codex.signed_in, true);
    assert.equal(status.body.providers.codex.login.state, "signed_in");
  });

  it("answers only for an owner who signed in, with every tool off and none of the app's secrets", async () => {
    assert.equal((await call("POST", "/v1/owners/carol/claude/generate", { prompt: "hi" })).status, 401);

    await credential("carol", "claude", "config/.credentials.json", '{"claudeAiOauth":{}}');
    const answer = await call("POST", "/v1/owners/carol/claude/generate", { prompt: "hi", system: "be brief", schema: { type: "object" } });
    assert.equal(answer.status, 200);
    assert.equal(answer.body.json.echo, "hi");
    assert.deepEqual(answer.body.usage, { input_tokens: 3, output_tokens: 2 });
    const { args, env } = answer.body.json;
    assert.equal(args[args.indexOf("--tools") + 1], "");
    assert.ok(args.includes("--strict-mcp-config"));
    assert.ok(!env.includes("SECRET_KEY_BASE"));
    assert.ok(!env.includes("AI_CLI_TOKEN"));
  });

  it("names a spent plan and an expired sign-in", async () => {
    await credential("dan", "claude", "config/.credentials.json", '{"claudeAiOauth":{}}');
    assert.equal((await call("POST", "/v1/owners/dan/claude/generate", { prompt: "quota" })).status, 429);
    assert.equal((await call("POST", "/v1/owners/dan/claude/generate", { prompt: "expired" })).status, 401);
  });

  it("runs Codex read-only with its shell off", async () => {
    await credential("erin", "codex", "auth.json");
    const answer = await call("POST", "/v1/owners/erin/codex/generate", { prompt: "p", system: "s", schema: { type: "object" } });
    assert.equal(answer.status, 200);
    assert.equal(answer.body.json.input, "<instructions>\ns\n</instructions>\n\np");
    assert.ok(answer.body.json.args.join(" ").includes("--sandbox read-only"));
    assert.ok(answer.body.json.args.join(" ").includes("--disable shell_tool"));
  });

  it("runs Grok with its tools removed and denied", async () => {
    await credential("fay", "grok", "auth.json");
    const answer = await call("POST", "/v1/owners/fay/grok/generate", { prompt: "p", schema: { type: "object" } });
    assert.equal(answer.body.json.prompt, "p");
    assert.ok(answer.body.json.args.includes("--deny"));
    assert.ok(answer.body.json.args[answer.body.json.args.indexOf("--disallowed-tools") + 1].includes("read_file"));
  });

  it("writes Antigravity's deny rules before each call", async () => {
    await credential("gus", "antigravity", ".gemini/antigravity-cli/antigravity-oauth-token", "t");
    const answer = await call("POST", "/v1/owners/gus/antigravity/generate", { prompt: "p", schema: { type: "object" } });
    assert.equal(answer.body.json.content, "p");
    assert.ok(answer.body.json.deny.includes("read_file(*)"));
    assert.ok(answer.body.json.deny.includes("command(*)"));
    const settings = await readFile(path.join(root, "data/owners/gus/antigravity/.gemini/antigravity-cli/settings.json"), "utf8");
    assert.deepEqual(JSON.parse(settings).permissions.allow, []);
  });

  it("refuses a missing prompt and an odd model name", async () => {
    await credential("hal", "codex", "auth.json");
    assert.equal((await call("POST", "/v1/owners/hal/codex/generate", {})).status, 400);
    assert.equal((await call("POST", "/v1/owners/hal/codex/generate", { prompt: "p", model: "a b" })).status, 400);
  });
});

describe("ai-cli error classes", () => {
  it("tells a spent plan from a lost sign-in from anything else", () => {
    assert.equal(classify("429 RESOURCE_EXHAUSTED: Individual quota reached").type, "rate_limited");
    assert.equal(classify("Not signed in. Run grok login").type, "not_signed_in");
    assert.equal(classify("Your session has expired").type, "not_signed_in");
    assert.equal(classify("segmentation fault").type, "cli_failed");
  });

  it("covers the four providers", () => {
    assert.deepEqual(Object.keys(PROVIDERS), ["claude", "codex", "grok", "antigravity"]);
  });
});
