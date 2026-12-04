# claude-disk-guard

A Claude Code `PreToolUse` hook that warns when the disk fills.

## Why

- Agents pull images, build and install without checking free space.
- On 2026-12-04 a session pulled test images onto a disk at 97%, and it filled.
- `sysmon warn` already flags disks above 85%, but only in a new shell's welcome message, which tmux hides.

## Behaviour

| Disk usage | Output | Who sees it |
|---|---|---|
| below 92% | nothing | nobody |
| 92% to 95% | `systemMessage` and `additionalContext` | the user and Claude |
| 96% and above | the same, the user's line in capitals | the user and Claude |

- It runs before every tool call: `"matcher": "*"` in `~/.claude/settings.json`.
- It never blocks a tool call: every path exits 0.
- A failure to read the disk prints nothing, so a broken `df` never interrupts a session.
- Claude's text states facts; imperative hook text can trip prompt-injection defences.
- One run takes about 5 ms.

## Settings

The hook entry, managed in `dot_claude/settings.json`:

```json
"hooks": {
  "PreToolUse": [
    { "matcher": "*",
      "hooks": [{ "type": "command", "command": "\"$HOME/.local/bin/claude-disk-guard\"", "timeout": 5 }] }
  ]
}
```

## Environment

| Variable | Default | Meaning |
|---|---|---|
| `CLAUDE_DISK_GUARD_PATH` | `/` | path whose filesystem is checked |
| `CLAUDE_DISK_GUARD_WARN` | `92` | percent at which to warn |
| `CLAUDE_DISK_GUARD_CRITICAL` | `96` | percent at which to warn in capitals |

## Test

`./tests/test.sh smoke` runs it against a fake `df` at 91%, 92% and 96%, and with a broken `df`.
