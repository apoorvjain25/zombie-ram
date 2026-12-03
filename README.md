# zombie-ram

**Your AI coding agent isn't eating your RAM. A Windows driver is.**

If you run Claude Code, Codex, Cursor or any AI coding agent on Windows and your RAM fills up over a few hours, never comes back, and only a reboot fixes it, this is probably why.

Every time a program closes, Windows deletes its record from memory. A bug in AMD's graphics driver (`amdkmdag.sys`) holds on to every one of those records, so closed programs stay in memory forever. These are "zombie" processes.

A normal person starts a few hundred programs an hour, so they barely notice. An AI coding agent starts programs constantly: every tool call runs hooks, `git`, `bash`, `node`. On my machine, with a few agent sessions open, that was about **40 programs a second**. All of them stayed stuck.

| | Before the fix | After the fix |
|---|---|---|
| Leak test: closed programs that stayed stuck | 200 of 200 | 0 of 200 |
| Stuck programs, about an hour after a restart | 51,504 | 6 |
| RAM lost over a day of agent work | about 20 GB | stopped growing |

Task Manager can't show you this. The memory doesn't belong to any running program, so every app looks small while your RAM is full.

## Check your PC (30 seconds, no admin)

Open PowerShell and paste:

```powershell
& ([scriptblock]::Create((irm https://raw.githubusercontent.com/apoorvjain25/zombie-ram/main/zombie-ram.ps1)))
```

It starts 200 tiny programs, checks that each one really disappears after it closes, counts how many closed programs are stuck right now, and lists your graphics chips and their drivers. Then it tells you whether you are leaking and what to do. It changes nothing.

## Fix it

If the check says the cause is the AMD graphics built into your processor (very common on Ryzen desktops where the monitor is plugged into an NVIDIA or other card), open PowerShell **as administrator** and run:

```powershell
& ([scriptblock]::Create((irm https://raw.githubusercontent.com/apoorvjain25/zombie-ram/main/zombie-ram.ps1))) -Fix
```

It switches off the built-in AMD graphics that your monitor doesn't use, then reruns the leak test so you see the before and after. Restart once (Restart, not Shut down, because Fast Startup keeps the leaked memory) and the RAM you already lost comes back.

You lose nothing: that chip was not drawing anything. To turn it back on at any time:

```powershell
& ([scriptblock]::Create((irm https://raw.githubusercontent.com/apoorvjain25/zombie-ram/main/zombie-ram.ps1))) -Undo
```

The fix refuses to touch a chip that runs your monitor, or a separate AMD graphics card. In those cases it tells you to update the driver from [amd.com/support](https://www.amd.com/en/support) instead (Windows Update often installs an old one).

## Not AMD? Find the driver doing it

The same kind of bug can come from other drivers. In an admin PowerShell:

```powershell
& ([scriptblock]::Create((irm https://raw.githubusercontent.com/apoorvjain25/zombie-ram/main/zombie-ram.ps1))) -Find
```

It switches off each graphics chip that has no monitor for a few seconds, reruns the leak test, and switches it back on, until the leak stops. Add `-AllDrivers` to also test every non-Microsoft driver that Windows allows to be stopped (each is stopped for a few seconds and started again). It names the driver that is responsible.

## All options

| Command | What it does | Needs admin |
|---|---|---|
| *(none)* | Check for the leak and explain the cause | No |
| `-Fix` | Switch off the unused built-in AMD graphics, with a before and after test | Yes |
| `-Undo` | Switch it back on | Yes |
| `-Find` | Find which driver is responsible | Yes |
| `-Find -AllDrivers` | Also test other non-Microsoft drivers | Yes |
| `-Spawns 1000` | Use more test programs (default 200) | No |
| `-Yes` | Skip the "are you sure" question | No |

Prefer to read the code first? It is one file: [zombie-ram.ps1](zombie-ram.ps1). Download it and run `.\zombie-ram.ps1` the same way. If Windows blocks the file, run `powershell -ExecutionPolicy Bypass -File .\zombie-ram.ps1`.

## Who is affected

Windows PCs running AMD's graphics driver: Ryzen processors with built-in graphics (desktops and laptops, including Ryzen AI) and some Radeon cards. Macs, Linux, and Intel or NVIDIA-only PCs are not affected by this particular bug. AMD has reportedly fixed it in newer drivers, but older drivers are still widely installed, including through Windows Update.

## Credit

I didn't discover this bug. These people found and documented it first:

- Yngve at Vivaldi, [AMD, you infected my PC with zombies!](https://yngve.vivaldi.net/amd-you-infected-my-pc-with-zombies/) (January 2025), the first write-up I know of
- [yzx-deepseek/windows-zombie-process-leak](https://github.com/yzx-deepseek/windows-zombie-process-leak), a detailed diagnosis and self-check
- The reports on [Orca](https://github.com/stablyai/orca/issues/28293) and [Codex](https://github.com/openai/codex/issues/31212) that tied it to AI coding tools

What this repo adds: a check, a cause and a safe fix in one command, and a way to find the driver responsible when it isn't AMD.

## License

MIT
