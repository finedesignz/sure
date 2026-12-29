# AI on your own plans

Sure can run its AI on each person's Claude, ChatGPT (Codex), Grok or Antigravity plan instead of
an API key. A small service, `ai-cli`, runs each vendor's own command-line tool and holds each
person's sign-in. Sure never sees or stores a token.

## Turn it on

1. Set a shared token in `.env`: `AI_CLI_TOKEN=` followed by the output of `openssl rand -hex 32`.
2. Set `AI_CLI_URL=http://ai-cli:8787`.
3. Set `AI_RESPONSE_TIMEOUT=300`. A tool starts up before it answers.
4. Start the service with the rest: `docker compose --profile ai-subscriptions up -d`.

Keep the `ai-cli` port unpublished. Back up its `/data` volume only if you'd rather not have
people sign in again after a restore; it holds their sign-ins.

## Sign in

Each person opens **Settings → AI accounts**, picks a provider, follows the link, and either types
the shown code on the vendor's page or pastes the vendor's code back into Sure. With more than one
connected, the starred one is used first and the others take over when it's out of quota.

## Whose plan is used

| Work | Plan |
|---|---|
| Chat, bill setup: what a person starts | That person's |
| Categorization, merchant detection and other background work | A family admin's |

A person never runs on someone else's plan for what they start. Without a connected admin,
background AI work doesn't run.

## Limits

- No document search from these plans: it needs embeddings. Configure an embedding server if you
  want it (see [ai.md](ai.md)).
- PDF import reads a PDF's text. Scanned pages aren't read.
- Plans have usage limits set by the vendor. Sure records each call on the LLM Usage page, without
  a cost.
- Your vendor's terms and data settings apply to what is sent. Turn off training on your data in
  each account. Offering this to other companies as a hosted product may need the vendor's
  approval.
- If a sign-in lapses, Sure shows a notice and emails the person and the family admins.

## How the service is locked down

Each person's tools run as their own Linux user, with a home directory no one else can open, an
environment built from scratch, and every tool switched off: no shell, no files, no web. The
service has no database access and none of the app's secrets.
