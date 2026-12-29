// How to drive each vendor's own command-line tool: where it keeps a sign-in, how it signs
// in, and how to ask it one question with every tool switched off.
//
// The server never reads, copies or forwards a token. Each CLI signs in through its vendor's
// own flow and keeps its credentials in a directory that belongs to one owner.
import { existsSync, readdirSync, readFileSync } from "node:fs";
import { mkdir, realpath, rm, writeFile } from "node:fs/promises";
import path from "node:path";

export class CliError extends Error {
  constructor(type, message) {
    super(message);
    this.type = type;
  }
}

const QUOTA = /quota|rate.?limit|usage limit|limit reached|too many requests|\b429\b|RESOURCE_EXHAUSTED/i;
const AUTH = /not (signed|logged) in|please (run )?\/?log ?in|\b401\b|\b403\b|unauthorized|unauthenticated|authentication|(token|session|credentials?)\b[^.]{0,40}\b(expired|invalid|revoked)/i;

// Only ever given the CLI's own error text, never a model's answer.
export function classify(message) {
  const text = String(message || "").trim().slice(0, 500) || "the command failed";
  if (QUOTA.test(text)) return new CliError("rate_limited", text);
  if (AUTH.test(text)) return new CliError("not_signed_in", text);
  return new CliError("cli_failed", text);
}

export function parseJson(text) {
  if (text && typeof text === "object") return text;
  const source = String(text || "").trim();
  const candidates = [
    source,
    source.match(/```(?:json)?\s*([[{][\s\S]*[\]}])\s*```/)?.[1],
    source.match(/\{[\s\S]*\}/)?.[0],
  ];
  for (const candidate of candidates) {
    if (!candidate) continue;
    try {
      const parsed = JSON.parse(candidate);
      if (parsed && typeof parsed === "object") return parsed;
    } catch {
      // the next candidate
    }
  }
  return null;
}

export function jsonLines(text) {
  return String(text || "")
    .split("\n")
    .map((line) => {
      try {
        return JSON.parse(line);
      } catch {
        return null;
      }
    })
    .filter((value) => value && typeof value === "object");
}

function hasContent(file) {
  try {
    const text = readFileSync(file, "utf8").trim();
    return text !== "" && text !== "{}";
  } catch {
    return false;
  }
}

const usage = (input, output) => ({
  input_tokens: Number(input) || 0,
  output_tokens: Number(output) || 0,
});

const combined = (system, prompt) => (system ? `<instructions>\n${system}\n</instructions>\n\n${prompt}` : prompt);

// Codex features that give the model a way to run commands, read files or reach the network.
const CODEX_DISABLED = [
  "shell_tool", "unified_exec", "view_image", "apps", "plugins", "remote_plugin", "multi_agent",
  "computer_use", "browser_use", "in_app_browser", "image_generation", "sleep_tool",
  "code_mode_host", "hooks", "tool_suggest", "skill_search", "goals",
];

const GROK_DISABLED = [
  "run_terminal_cmd", "read_file", "grep", "list_dir", "search_replace", "write", "web_search",
  "web_fetch", "task", "use_tool", "search_tool", "image_gen", "image_to_video", "monitor",
  "scheduler_create", "workflow",
];
const GROK_DENIED = ["Bash", "Edit", "Write", "Read", "Grep", "WebFetch", "MCPTool"];

const AGY_DENIED = ["command(*)", "read_file(*)", "write_file(*)", "read_url(*)", "execute_url(*)", "mcp(*)"];

export const PROVIDERS = {
  claude: {
    command: "claude",
    env: (home) => ({
      CLAUDE_CONFIG_DIR: path.join(home, "config"),
      CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC: "1",
      DISABLE_AUTOUPDATER: "1",
    }),
    signedIn: (home) => hasContent(path.join(home, "config", ".credentials.json")),
    login: { args: ["auth", "login", "--claudeai"], needsCode: true },
    logout: ["auth", "logout"],
    async generate({ workdir, system, prompt, schema, model }) {
      const args = [
        "-p", "--output-format", "json", "--tools", "", "--strict-mcp-config", "--setting-sources", "",
        "--disable-slash-commands", "--no-session-persistence",
      ];
      if (system) {
        const file = path.join(workdir, "system.txt");
        await writeFile(file, system);
        args.push("--system-prompt-file", file);
      }
      if (schema) args.push("--json-schema", JSON.stringify(schema));
      if (model) args.push("--model", model);
      return { args, input: prompt };
    },
    parse({ stdout, stderr }) {
      const result = parseJson(stdout);
      if (!result) throw classify(stderr || stdout);
      if (result.is_error) throw classify(`${result.api_error_status || ""} ${result.result || result.subtype || ""}`);
      return {
        text: String(result.result || ""),
        json: result.structured_output ?? parseJson(result.result),
        usage: usage(result.usage?.input_tokens, result.usage?.output_tokens),
      };
    },
  },

  codex: {
    command: "codex",
    env: (home) => ({ CODEX_HOME: home }),
    signedIn: (home) => hasContent(path.join(home, "auth.json")),
    login: { args: ["login", "--device-auth"], needsCode: false, userCode: true },
    logout: ["logout"],
    async generate({ workdir, system, prompt, schema, model }) {
      const args = [
        "exec", "--skip-git-repo-check", "--ephemeral", "--ignore-user-config", "--ignore-rules",
        "--sandbox", "read-only", "--json", "-c", 'web_search="disabled"',
        ...CODEX_DISABLED.flatMap((feature) => ["--disable", feature]),
      ];
      if (schema) {
        const file = path.join(workdir, "schema.json");
        await writeFile(file, JSON.stringify(schema));
        args.push("--output-schema", file);
      }
      if (model) args.push("--model", model);
      args.push("-");
      return { args, input: combined(system, prompt) };
    },
    parse({ stdout, stderr, status }) {
      const events = jsonLines(stdout);
      const answers = events.filter((e) => e.type === "item.completed" && e.item?.type === "agent_message");
      const done = events.find((e) => e.type === "turn.completed");
      if (!done || status !== 0) {
        const failure = events.find((e) => e.type === "turn.failed")?.error?.message ??
          events.find((e) => e.type === "error")?.message;
        throw classify(failure || stderr);
      }
      const text = String(answers.at(-1)?.item.text || "");
      return { text, json: parseJson(text), usage: usage(done.usage?.input_tokens, done.usage?.output_tokens) };
    },
  },

  grok: {
    command: "grok",
    env: (home) => ({ GROK_HOME: home }),
    signedIn: (home) => hasContent(path.join(home, "auth.json")),
    login: { args: ["login", "--device-auth"], needsCode: false, userCode: true },
    logout: ["logout"],
    async generate({ workdir, system, prompt, schema, model }) {
      const file = path.join(workdir, "prompt.txt");
      await writeFile(file, prompt);
      const args = [
        "--prompt-file", file, "--output-format", "json", "--max-turns", "3", "--permission-mode", "dontAsk",
        "--disable-web-search", "--no-subagents", "--no-memory", "--no-plan",
        "--disallowed-tools", GROK_DISABLED.join(","),
        ...GROK_DENIED.flatMap((rule) => ["--deny", rule]),
      ];
      if (system) {
        const systemFile = path.join(workdir, "system.txt");
        await writeFile(systemFile, system);
        args.push("--system-prompt-file", systemFile);
      }
      if (schema) args.push("--json-schema", JSON.stringify(schema));
      if (model) args.push("--model", model);
      return { args, input: "" };
    },
    parse({ stdout, stderr, status }) {
      const result = parseJson(stdout);
      if (!result || result.type === "error" || result.is_error || status !== 0) {
        throw classify(result?.message || result?.errors?.join(" ") || stderr || stdout);
      }
      const text = String(result.text ?? result.result ?? "");
      return {
        text,
        json: result.structured_output ?? result.structuredOutput ?? parseJson(text),
        usage: usage(result.usage?.input_tokens, result.usage?.output_tokens),
      };
    },
  },

  antigravity: {
    command: "agy",
    env: () => ({}),
    signedIn: (home) => {
      const dir = path.join(home, ".gemini", "antigravity-cli");
      return existsSync(dir) && readdirSync(dir).some((name) => name.startsWith("antigravity-oauth-token"));
    },
    login: { args: ["login", "--no-browser"], needsCode: true },
    logout: null,
    // Antigravity offers many tools and has no flag to remove them, so its permission rules deny
    // each kind. Written before every call, so nothing a session saved can widen it.
    async prepare(home) {
      const dir = path.join(home, ".gemini", "antigravity-cli");
      await mkdir(dir, { recursive: true });
      // This process may be root: refuse a directory or file that links out of the owner's home.
      if (!(await realpath(dir)).startsWith(`${await realpath(home)}${path.sep}`)) {
        throw new CliError("cli_failed", "the settings directory isn't where it should be");
      }
      const file = path.join(dir, "settings.json");
      await rm(file, { force: true });
      await writeFile(file, JSON.stringify({ permissions: { allow: [], ask: [], deny: AGY_DENIED } }), { flag: "wx", mode: 0o600 });
    },
    async generate({ system, prompt, schema, model }) {
      const args = ["--input-format", "stream-json", "--output-format", "stream-json", "--sandbox", "--no-server"];
      if (schema) args.push("--json-schema", JSON.stringify(schema));
      if (model) args.push("--model", model);
      const input = `${JSON.stringify({ event: "user", message: { content: combined(system, prompt) } })}\n`;
      return { args, input };
    },
    parse({ stdout, stderr }) {
      const result = jsonLines(stdout).findLast((e) => e.event === "result")?.result;
      if (!result || result.status === "ERROR") throw classify(result?.error || stderr);
      const text = String(result.response || "");
      return {
        text,
        json: result.structured_output ?? parseJson(text),
        usage: usage(result.usage?.input_tokens, result.usage?.output_tokens),
      };
    },
  },
};
