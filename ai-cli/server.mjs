// A small private service that holds each person's sign-in to the AI command-line tools and
// runs them on request. It has no database and none of the app's secrets, so a model that
// misbehaves has nothing of the app's to reach. Only the app's web and worker containers
// talk to it, with a shared bearer token. Never publish its port.
import { spawn } from "node:child_process";
import { createHash, timingSafeEqual } from "node:crypto";
import { existsSync, readFileSync, writeFileSync } from "node:fs";
import { chmod, lchown, mkdir, mkdtemp, readdir, rm } from "node:fs/promises";
import { createServer } from "node:http";
import { tmpdir } from "node:os";
import path from "node:path";
import { pathToFileURL } from "node:url";

import { CliError, PROVIDERS } from "./providers.mjs";

const OWNER = /^[A-Za-z0-9_-]{1,64}$/;
const BODY_LIMIT = 4 * 1024 * 1024;
const OUTPUT_LIMIT = 8 * 1024 * 1024;
const LOGIN_TIMEOUT = 15 * 60 * 1000;
const PASSTHROUGH = ["PATH", "HTTPS_PROXY", "HTTP_PROXY", "NO_PROXY", "NODE_EXTRA_CA_CERTS", "SSL_CERT_FILE", "CODEX_CA_CERTIFICATE"];
const STATUS = { bad_request: 400, not_signed_in: 401, not_found: 404, invalid_output: 422, rate_limited: 429, cli_failed: 502, timeout: 504 };
// The CLIs color their output; the sign-in URL and code are read from the plain text.
const ANSI = /\u001b\[[0-9;?]*[A-Za-z]/g;

export function createBridge({ token, dataDir, providers = PROVIDERS, concurrency = 4, isolate = process.getuid?.() === 0 }) {
  if (!token || token.length < 16) throw new Error("AI_CLI_TOKEN must be at least 16 characters");

  const logins = new Map();
  let running = 0;
  const waiting = [];

  // Each owner runs as its own unprivileged user, so one person's tool can't read another's
  // sign-in, or this process's token, even if it found a way to read files.
  function identity(owner) {
    if (!isolate) return {};
    const registry = path.join(dataDir, "uids.json");
    const uids = existsSync(registry) ? JSON.parse(readFileSync(registry, "utf8")) : {};
    if (!uids[owner]) {
      uids[owner] = 20000 + Object.keys(uids).length;
      writeFileSync(registry, JSON.stringify(uids), { mode: 0o600 });
    }
    return { uid: uids[owner], gid: uids[owner] };
  }

  async function ownerHome(owner, name) {
    const base = path.join(dataDir, "owners", owner);
    const home = path.join(base, name);
    await mkdir(home, { recursive: true, mode: 0o700 });
    const { uid, gid } = identity(owner);
    if (uid) {
      // The parent stays root's, so an owner's process can't swap a provider directory for a
      // link that this process would then follow.
      await chmod(base, 0o711);
      await lchown(home, uid, gid);
      await chmod(home, 0o700);
    }
    return home;
  }

  // Never follows a link: what an owner's process left there must not move ownership elsewhere.
  async function handOver(dir, ids) {
    if (!ids.uid) return;
    await lchown(dir, ids.uid, ids.gid);
    for (const entry of await readdir(dir, { withFileTypes: true })) {
      const file = path.join(dir, entry.name);
      if (entry.isDirectory()) await handOver(file, ids);
      else await lchown(file, ids.uid, ids.gid);
    }
  }

  function childEnv(provider, home) {
    const env = { HOME: home, LANG: "C.UTF-8", NO_COLOR: "1", ...provider.env(home) };
    for (const name of PASSTHROUGH) if (process.env[name]) env[name] = process.env[name];
    return env;
  }

  async function slot(work) {
    if (running >= concurrency) await new Promise((resolve) => waiting.push(resolve));
    else running += 1;
    try {
      return await work();
    } finally {
      const next = waiting.shift();
      if (next) next();
      else running -= 1;
    }
  }

  function run(command, args, { env, cwd, input, timeout, ids }) {
    return new Promise((resolve, reject) => {
      // Its own process group, so a timeout also stops anything the CLI started.
      const child = spawn(command, args, { env, cwd, detached: true, stdio: ["pipe", "pipe", "pipe"], ...ids });
      let stdout = "";
      let stderr = "";
      let failure = null;
      const stop = (error) => {
        failure = error;
        try {
          process.kill(-child.pid, "SIGKILL");
        } catch {
          child.kill("SIGKILL");
        }
      };
      const timer = setTimeout(() => stop(new CliError("timeout", "the answer took too long")), timeout);
      const collect = (chunk) => {
        if (stdout.length + stderr.length > OUTPUT_LIMIT) stop(new CliError("cli_failed", "the output was too large"));
        return chunk.toString();
      };
      child.stdout.on("data", (chunk) => (stdout += collect(chunk)));
      child.stderr.on("data", (chunk) => (stderr += collect(chunk)));
      child.stdin.on("error", () => {});
      child.on("error", (error) => {
        clearTimeout(timer);
        reject(new CliError("cli_failed", `couldn't start ${command}: ${error.code || error.message}`));
      });
      child.on("close", (status) => {
        clearTimeout(timer);
        if (failure) reject(failure);
        else resolve({ stdout, stderr, status });
      });
      child.stdin.end(input);
    });
  }

  async function generate(owner, name, body) {
    const provider = providers[name];
    const { prompt, system = "", schema = null, model = "" } = body;
    if (typeof prompt !== "string" || prompt === "") throw new CliError("bad_request", "prompt is required");
    if (model && !/^[A-Za-z0-9._:-]{1,80}$/.test(model)) throw new CliError("bad_request", "unknown model name");
    const timeout = Math.min(Math.max(Number(body.timeout) || 120, 5), 600) * 1000;

    return slot(async () => {
      const home = await ownerHome(owner, name);
      if (!provider.signedIn(home)) throw new CliError("not_signed_in", "not signed in");

      const ids = identity(owner);
      const workdir = await mkdtemp(path.join(tmpdir(), "ai-cli-"));
      try {
        await provider.prepare?.(home);
        const { args, input } = await provider.generate({ workdir, system, prompt, schema, model });
        await handOver(workdir, ids);
        await handOver(home, ids);
        const output = await run(provider.command, args, { env: childEnv(provider, home), cwd: workdir, input, timeout, ids });
        const answer = provider.parse(output);
        if (schema && !answer.json) throw new CliError("invalid_output", "the answer wasn't the JSON asked for");
        return answer;
      } finally {
        await rm(workdir, { recursive: true, force: true });
      }
    });
  }

  function loginView(login) {
    if (!login) return null;
    const { state, url, userCode, needsCode, error } = login;
    return { state, url: url || null, user_code: userCode || null, needs_code: needsCode, error: error || null };
  }

  function endLogin(key) {
    const login = logins.get(key);
    if (!login) return;
    clearTimeout(login.timer);
    if (login.child.exitCode === null) {
      try {
        process.kill(-login.child.pid, "SIGKILL");
      } catch {
        login.child.kill("SIGKILL");
      }
    }
    logins.delete(key);
  }

  async function startLogin(owner, name) {
    const provider = providers[name];
    const key = `${owner}/${name}`;
    const home = await ownerHome(owner, name);
    endLogin(key);
    await handOver(home, identity(owner));

    const child = spawn(provider.command, provider.login.args, {
      env: childEnv(provider, home), cwd: home, detached: true, stdio: ["pipe", "pipe", "pipe"], ...identity(owner),
    });
    const login = { child, state: "starting", needsCode: provider.login.needsCode };
    logins.set(key, login);

    let output = "";
    await new Promise((ready) => {
      const read = (chunk) => {
        output = (output + chunk.toString().replace(ANSI, "")).slice(-20000);
        // A URL counts once something follows it, so a chunk boundary can't cut it short.
        login.url ||= output.match(/https:\/\/[^\s"']+(?=\s)/)?.[0];
        if (provider.login.userCode) login.userCode ||= output.match(/(?<![\w=-])[A-Z0-9]{4}-[A-Z0-9]{4,6}(?![\w-])/)?.[0];
        if (login.url && (!provider.login.userCode || login.userCode) && login.state === "starting") {
          login.state = "waiting";
          ready();
        }
      };
      child.stdout.on("data", read);
      child.stderr.on("data", read);
      child.stdin.on("error", () => {});
      const finish = (status) => {
        clearTimeout(login.timer);
        if (status === 0 && provider.signedIn(home)) {
          login.state = "signed_in";
        } else if (login.state !== "signed_in") {
          login.state = "failed";
          login.error = output.trim().split("\n").at(-1)?.slice(0, 200) || "sign-in ended without signing in";
        }
        ready();
      };
      child.on("error", () => finish(1));
      child.on("close", finish);
      login.timer = setTimeout(() => endLogin(key), LOGIN_TIMEOUT);
      login.timer.unref();
      setTimeout(ready, 30000).unref();
    });
    return loginView(login);
  }

  async function submitCode(owner, name, code) {
    const login = logins.get(`${owner}/${name}`);
    if (!login || login.state !== "waiting") throw new CliError("not_found", "no sign-in is waiting for a code");
    if (typeof code !== "string" || !/^[^\s]{4,2048}$/.test(code.trim())) throw new CliError("bad_request", "that isn't a sign-in code");

    const closed = new Promise((resolve) => login.child.once("close", resolve));
    login.child.stdin.write(`${code.trim()}\n`);
    await Promise.race([closed, new Promise((resolve) => setTimeout(resolve, 30000).unref())]);
    return loginView(login);
  }

  async function status(owner) {
    const result = {};
    for (const [name, provider] of Object.entries(providers)) {
      const home = path.join(dataDir, "owners", owner, name);
      result[name] = { signed_in: provider.signedIn(home), login: loginView(logins.get(`${owner}/${name}`)) };
    }
    return { providers: result };
  }

  async function signOut(owner, name) {
    const provider = providers[name];
    const home = path.join(dataDir, "owners", owner, name);
    endLogin(`${owner}/${name}`);
    if (provider.logout && provider.signedIn(home)) {
      // Tells the vendor to drop the session; the files are removed whether or not that works.
      await run(provider.command, provider.logout, { env: childEnv(provider, home), cwd: home, input: "", timeout: 20000, ids: identity(owner) }).catch(() => {});
    }
    await rm(home, { recursive: true, force: true });
    return { signed_in: false };
  }

  async function route(method, segments, body) {
    const [v1, owners, owner, name, action] = segments;
    if (v1 !== "v1" || owners !== "owners" || !OWNER.test(owner || "")) throw new CliError("not_found", "no such path");
    if (!name && method === "GET") return status(owner);
    if (!Object.hasOwn(providers, name || "")) throw new CliError("not_found", "no such provider");

    if (method === "POST" && action === "login") return startLogin(owner, name);
    if (method === "DELETE" && action === "login") {
      endLogin(`${owner}/${name}`);
      return {};
    }
    if (method === "POST" && action === "code") return submitCode(owner, name, body.code);
    if (method === "POST" && action === "generate") return generate(owner, name, body);
    if (method === "DELETE" && !action) return signOut(owner, name);
    throw new CliError("not_found", "no such path");
  }

  const digest = (value) => createHash("sha256").update(value).digest();
  const expected = digest(`Bearer ${token}`);

  const server = createServer(async (request, response) => {
    const send = (code, payload) => {
      response.writeHead(code, { "content-type": "application/json", "cache-control": "no-store" });
      response.end(JSON.stringify(payload));
    };
    try {
      const { pathname } = new URL(request.url, "http://bridge");
      if (request.method === "GET" && pathname === "/health") return send(200, { ok: true });
      if (!timingSafeEqual(digest(request.headers.authorization || ""), expected)) {
        return send(403, { error: { type: "forbidden", message: "wrong bridge token" } });
      }

      let raw = "";
      for await (const chunk of request) {
        raw += chunk;
        if (raw.length > BODY_LIMIT) return send(413, { error: { type: "bad_request", message: "the request is too long" } });
      }
      let body = {};
      try {
        if (raw) body = JSON.parse(raw);
      } catch {
        throw new CliError("bad_request", "the body isn't JSON");
      }
      send(200, await route(request.method, pathname.split("/").filter(Boolean), body));
    } catch (error) {
      const type = error instanceof CliError ? error.type : "cli_failed";
      if (!(error instanceof CliError)) console.error(JSON.stringify({ level: "error", msg: error.message }));
      send(STATUS[type] || 500, { error: { type, message: error instanceof CliError ? error.message : "the bridge failed" } });
    }
  });

  server.on("close", () => [...logins.keys()].forEach(endLogin));
  return server;
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const dataDir = process.env.AI_CLI_DATA_DIR || "/data";
  // Owners' processes must be able to pass through to their own directories, and nothing more.
  await mkdir(path.join(dataDir, "owners"), { recursive: true, mode: 0o711 });
  await chmod(dataDir, 0o711);
  await chmod(path.join(dataDir, "owners"), 0o711);
  const port = Number(process.env.PORT || 8787);
  createBridge({ token: process.env.AI_CLI_TOKEN, dataDir }).listen(port, "0.0.0.0", () => {
    console.log(JSON.stringify({ level: "info", msg: "ai-cli listening", port }));
  });
}
