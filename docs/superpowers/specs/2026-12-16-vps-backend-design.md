# TalkFlow backend on the VPS: PoC design (2026-12-16)

## Intent
Put the TalkFlow backend back on the Contabo VPS so the owner can (1) let testers use the app without giving them a Gemini key, and (2) benchmark latency variants from the VPS. First deploy with the current quality pipeline (variant A1), then test variants.

## Goals / non-goals
| Goals | Non-goals (PoC) |
| :--- | :--- |
| Server mode in the iOS app, keyboard and Mac app, beside the existing local direct mode | Removing local direct mode (must stay, AGENTS.md) |
| One admin account (owner) + admin can create/disable tester accounts | Self sign-up, email verification, billing |
| A1: whole audio, `gemini-3.8-flash`, structured JSON, `thinkingBudget: 0` | Streaming / chunked upload (later, measured first) |
| `Server-Timing` header on `/v1/transcribe` (read, gemini, total ms) | Cloud history sync UI (server keeps per-user history already) |

Anti-goal: the server path must not be noticeably slower than local direct mode (target: under +300 ms median on the same audio).

## Approaches considered
| Approach | Verdict |
| :--- | :--- |
| Reuse private repo `talkflow-api` (FastAPI + SQLite + Docker), add admin role | **Chosen**: accounts, sessions, rate limits, Gemini client already exist |
| New server from scratch | Rejected: rewrites working, hardened code |
| Restore client code wholesale from `archive/vps-api-v2` | Rejected: `main` diverged heavily (keyboard, history). Port pieces only |

## Server (`../talkflow-api`, Docker)
- `users.is_admin` (bool) and `users.disabled` (bool), additive SQLite migration.
- Bootstrap: `docker compose exec api python -m app.admin create-admin --email <e>` reads the password from stdin. No admin password in env or repo.
- Admin endpoints (Bearer, admin only, 403 otherwise):
  - `GET /v1/admin/users` -> list (id, email, display_name, is_admin, disabled, created_at, total_dictations)
  - `POST /v1/admin/users` `{email, display_name}` -> `{user, temporary_password}` (random 16+ chars, shown once)
  - `PATCH /v1/admin/users/{id}` `{disabled?: bool, reset_password?: bool}` -> `{user, temporary_password?}`; disabling revokes sessions
- `POST /v1/auth/register` (shared invite code) is removed or returns 410.
- `UserPublic` gains `is_admin`.
- `/v1/transcribe` accepts optional form field `system_prompt` (max 16 000 chars): the client sends the prompt built by `TalkFlowCore` (`DictationStyle.buildSystemPrompt`) so both modes stay identical. The server falls back to its own prompt if absent.
- `Server-Timing: read;dur=…, gemini;dur=…, total;dur=…` on `/v1/transcribe`.
- Reuse one `httpx.AsyncClient` (HTTP/2 if available) to keep the TLS connection to Google warm.

## Deployment
- `/opt/talkflow/app` (code), `/opt/talkflow/.env` (chmod 600: Gemini key, DOMAIN), `/opt/talkflow/data` (SQLite).
- TalkFlow no longer runs its own Caddy. The `api` container joins the external Docker network `deploy_pepsi_net`; a `talk.contabo.youssef-aitelourf.com` block is added to `/opt/pepsi/repo/deploy/Caddyfile` (`reverse_proxy talkflow-api:8000`, 55 MB body limit, same security headers). Pepsi's Caddy is restarted once (a few seconds of downtime for Pepsi).
- The same Caddy block must be mirrored in the pepsi repo later, or a Pepsi redeploy will drop it.

## Clients (`whispr-flow`)
- `TranscriptionProvider.talkflowServer` ("Serveur TalkFlow"), default base URL `https://talk.contabo.youssef-aitelourf.com`.
- `TalkFlowCore`: `TalkFlowServerClient` (login, logout, me, transcribe multipart with `style`, `system_prompt`, `device`, `duration_seconds`, admin calls). Tests with a stubbed `URLProtocol`.
- Session token in the Keychain (app, Mac). The keyboard gets it through the existing encrypted App Group config, never in plain `UserDefaults`.
- iOS app: Settings > "Serveur TalkFlow": email/password login, logout, account; if admin, an "Accounts" screen (list, create with temporary password shown once, disable, reset password).
- Mac app: provider choice + login only (admin UI on iOS is enough for the PoC).
- Keyboard stays UIKit-only.

## Then: variants (on the VPS, after deploy)
A1 baseline vs A2 (Flash-Lite + tuned prompt) vs A3 (chunks sent while speaking). Any other model is proposed to the owner with its price before testing.

## Left to the builder
Exact SQL migration, password hashing reuse (PBKDF2 already there), UI layout details.
