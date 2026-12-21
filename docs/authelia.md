# Two-Factor Login with Authelia

Portainer, Grafana, the Welcome page and OpenClaw are reachable from the internet behind a single password and have no two-factor login of their own here. [Authelia](https://www.authelia.com) adds a login portal in front of them: password plus a one-time code (TOTP) or a passkey/security key. One login covers every protected service on your domain.

It is off by default. Without the `authelia` profile nothing in the stack changes.

## Turn it on

1. Make sure `auth.yourdomain.com` points to the server (a wildcard DNS record already covers it). To use another name, set `AUTHELIA_HOSTNAME` in `.env`; it must be under `USER_DOMAIN_NAME`.
2. Run `make update` and select **Authelia** in the wizard.
3. Choose the services to protect. The list shows only the services you run.
4. The final report prints the portal address, the username (your email) and the initial password.

### First login

Open a protected service and enter the password. To register an authenticator app, the portal first asks for an identity code. The stack has no mail server, so the code is written to a file on the server:

```bash
docker exec authelia cat /config/notification.txt
```

After entering it, scan the QR code and confirm with the code from the app. The session lasts 12 hours, or 1 hour without activity.

## What can be protected

| Service | Default | Note |
| --- | --- | --- |
| Portainer, Grafana | on | |
| Welcome, Prometheus, Temporal UI, OpenClaw | on | The existing basic auth stays: it asks first, then Authelia |
| Dify, NocoDB, Langfuse, Appsmith | off | Also blocks API clients, SDKs, share links and public apps **from outside** |

Requests inside the Docker network (for example n8n calling `http://nocodb:8080`) never pass through Authelia and keep working. Anything that calls the public address (`https://nocodb.yourdomain.com`) is blocked, even from this server: switch it to the internal one first. API clients cannot log in to the portal, not even with a valid API key of the service, so leave the last group off if anything outside the server uses it.

The same applies to Grafana service-account tokens, Portainer API keys and webhooks, Prometheus queries with basic auth and any OpenClaw client other than the browser, when used from outside.

n8n, Open WebUI, Uptime Kuma and Databasus have their own two-factor login; turn it on there. Services with API keys (Ollama, Qdrant, Weaviate, WAHA and others) are used by programs and are not offered. Nothing else is covered (for example Supabase Studio, Flowise or Postiz).

To change the choice, run `make update` again, or edit the `<SERVICE>_2FA` variables in `.env` (`true` / `false`) and run `make restart`.

## Lost phone

Remove the registered app, then log in and register a new one:

```bash
docker exec authelia authelia storage user totp delete you@example.com
docker exec authelia authelia storage user webauthn delete you@example.com --all   # passkeys and security keys
```

Sessions that are already signed in stay valid. Run `docker restart authelia` to sign everyone out, and change the password (see below) if the phone had it too.

## Users and passwords

Users live in `authelia/users_database.yml`. The installer creates it once and never overwrites it. Changing `AUTHELIA_PASSWORD` in `.env` later has no effect: edit the file instead. Create a password hash with:

```bash
docker exec -it authelia authelia crypto hash generate argon2
```

Then add or change a user and run `docker restart authelia`:

```yaml
users:
  'you@example.com':
    displayname: 'Admin'
    password: '$2a$14$...'
    email: 'you@example.com'
  'colleague@example.com':
    displayname: 'Colleague'
    password: '$argon2id$...'
    email: 'colleague@example.com'
```

Every user can open every protected service. A restart signs everyone out. A new user's identity code lands in the same file on the server, so you have to pass it on.

## Locked out

If Authelia is not running, protected services answer 502 and the rest of the stack keeps working. See `make logs s=authelia`. To open a service without 2FA, set its `<SERVICE>_2FA=false` in `.env` over SSH and run `make restart`.

**The right password is refused**: after 3 wrong attempts in a short time the account is banned for 5 minutes. Anyone who knows the username can cause this. `make logs s=authelia` shows the ban; to lift it:

```bash
docker exec authelia authelia storage bans user revoke you@example.com
```

`make doctor` requests every protected host and reports an error if it answers without sending you to the portal. A host that does not answer is only a warning.

## Limits

- **Cloudflare Tunnel**: routes that point straight at a container (`http://portainer:9000`) skip Caddy, and with it Authelia. Use [Cloudflare Access](https://developers.cloudflare.com/cloudflare-one/applications/) for those. The Welcome page goes through Caddy, so it can be protected; add a tunnel route for `auth.yourdomain.com` to `http://authelia:9091`.
- **Ports published past Caddy**: Dify publishes its own ports on all interfaces, where Authelia does not apply. See [security notes](security.md).
- **One domain**: a host outside `USER_DOMAIN_NAME` cannot share the login session, so the installer does not offer it.
- **Settings**: `make update` overwrites `authelia/configuration.yml`, and mail (SMTP) is not supported. Do not add `AUTHELIA_NOTIFIER_SMTP_*` variables: Authelia refuses to start with two notifiers, and every protected service answers 502.
