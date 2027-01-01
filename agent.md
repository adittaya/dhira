# Agent.md — Dhira Project

## Current State (last completed work)
- Git repo initialized at `/home/limitlessjourney829/dhira` on branch `main`
- Remote: `origin` → `https://github.com/adittaya/dhira.git` (private)
- Initial commit `057ca8b` pushed: `.gitignore` + `environmental-variable/environmental-variable-example/` (`.env.example` files only)
- **Actual variables folder `environmental-variable/environmental-variable/` is gitignored and NOT committed** (contains real `.env` files)
- GitHub CLI (`gh`) is logged in as `adittaya`
- Cloudflare CLI and Tigris CLI are already logged in

## Project Structure
```
dhira/
├── agent.md                      <-- this file (keep updated)
├── .gitignore
├── environmental-variable/
│   ├── environmental-variable/          <-- ACTUAL .env files (GITIGNORED, never commit)
│   │   ├── codespace-1.env ... codespace-11.env
│   │   ├── cloudflare.env, render.env, frontend.env
│   └── environmental-variable-example/  <-- .env.example files (committed)
│       ├── codespace-1.env.example ... codespace-11.env.example
│       ├── cloudflare.env.example, render.env.example, frontend.env.example
```

## Rules
1. **Cloudflare CLI** — use `wrangler` / Cloudflare CLI for any Cloudflare-related work. Already logged in.
2. **Tigris CLI** — storage provider is Tigris CLI. Already logged in. Use it for storage operations.
3. **Home disk space is limited** — any build, test, or artifact generation MUST use a temporary directory (e.g. `/tmp/opencode/...` or `mktemp -d`). Never build in the home/workspace disk.
4. **Actual variables never commit** — `environmental-variable/environmental-variable/` stays gitignored. Only `.env.example` files go to the repo.
5. **Update agent.md** — whenever work progresses, update this file so it can be continued from exactly where it stopped.

## How to Continue From Here
- `git status` — check working tree
- `git log --oneline -5` — see recent commits
- `gh auth status` — confirm GitHub login
- `wrangler --version` / `tigris --version` — confirm CLIs available
- For builds/tests: `TMPDIR=$(mktemp -d)` then run build inside it; clean up after.

## Next Steps (suggested)
- Add application source code
- Configure Cloudflare/Tigris integration as needed
- Run builds/tests in a temp directory
- Commit and push: `git add . && git commit -m "..." && git push origin main`