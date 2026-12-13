---
description: Spawn a background Claude Code session, or manage one that is already running.
argument-hint: <task-name> [prompt] [cwd] | list | read <name> | tell <name> "<text>" | close <name>
---

Use the `spawn-claude` skill: $ARGUMENTS

With a task name, spawn a detached session for it and report the ref plus how to read,
steer and close it. With `list`/`read`/`tell`/`wait`/`close`, act on an existing spawn.

Pick the backend automatically unless the user asks for one — T3 Code is the default when its
server answers (the spawn becomes a thread in the T3 app). Remember that `wait` means "idle"
on T3 and cmux but "finished" on tmux — say which one applies. On T3, `close`/`key` must be
done in the app.
