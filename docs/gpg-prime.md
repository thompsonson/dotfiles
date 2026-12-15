# gpg-prime

Unlocks a GPG signing key in `gpg-agent`'s cache, once a day.

**Source:** `~/.local/bin/gpg-prime` (`dot_local/bin/executable_gpg-prime` in chezmoi)

## Why

- Agent and CI sessions have no terminal or display, so no pinentry can ask them for a passphrase.
- Signing in those sessions works only while the agent has the passphrase cached.
- `gpg-prime` puts it there, by hand, at the start of the day.

## Synopsis

```bash
gpg-prime                  # Prompt for the passphrase, unless the cache is already warm
gpg-prime --status         # Report warm or cold; never prompt
gpg-prime --key <id>       # Use this key, not the configured one
gpg-prime --help           # Show usage
pass show gpg | gpg-prime  # Read the passphrase from stdin (one line)
```

## Daily use

1. Run `gpg-prime` in a terminal each morning.
2. Type the passphrase at the `pass` prompt; nothing is echoed.
3. It prints `cache primed`; signing then works for a day of idle time.

From a script or agent session, check before signing:

```bash
gpg-prime --status >/dev/null || echo "run gpg-prime in a terminal first"
```

## Exit status

| Code | Meaning |
|------|---------|
| 0 | Signing works |
| 1 | Signing does not work: a cold cache, a bad passphrase, or a key problem |
| 2 | Usage error |

## Which key

The first of these wins:

1. `--key <id>`
2. `$GPG_PRIME_KEY`
3. The first non-comment line of `${XDG_CONFIG_HOME:-~/.config}/gpg-prime/key`
4. `git config user.signingkey`, read in the current directory

- The key file is per machine and not in this repository.
- Run inside a repository, step 4 uses that repository's own key, including one set by `includeIf`.
- A repository that signs with ssh (`gpg.format ssh`) is skipped at step 4.

## Compared with `echo … | gpg`

- Both sign once with the passphrase, which leaves it in the agent's cache.
- `gpg-prime` reads the passphrase at a hidden prompt, so it never reaches shell history or a command line.
- It checks the cache first, and does not prompt when it is already warm.
- It checks the agent kept the passphrase, rather than assuming so.
- A key that no passphrase can fix (expired, revoked, missing) is reported with gpg's own message.

## Cache lifetime

Set in `~/.gnupg/gpg-agent.conf` (`private_dot_gnupg/private_gpg-agent.conf.tmpl`):

- `default-cache-ttl 86400`: forgotten after 1 day without a signature.
- `max-cache-ttl 172800`: forgotten after 2 days, whatever the use.
- `gpg-prime --status` signs a test message, so it restarts the idle timer.

## Troubleshooting

| Message | Meaning |
|---------|---------|
| `no signing key configured` | None of the four key sources gave a key |
| `no such key in this keyring` | The key id is not in `gpg --list-keys` |
| `gpg cannot sign with this key` | Expired, revoked, no secret key, or no agent; gpg's message follows |
| `the agent did not keep it` | Check `default-cache-ttl` in `gpg-agent.conf` |
