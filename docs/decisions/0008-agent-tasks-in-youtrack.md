# 0008 – Agent tasks in YouTrack

**Status**: valid
**Date**: 2026-12-30

Replaces [0002](0002-agent-tasks-in-vikunja-with-veans.md).

## Context
Tasks were in Vikunja, and agents used the `veans` CLI. The operator tried JetBrains YouTrack and
prefers it. Nobody in the household used Vikunja, so only the agent workflow depended on it.

## Decision
- The tasks of `gitops-lab`, `gitops-apps` and `nixos-config` are in one YouTrack project, Platform
  (`PLA`). A tag says in which repository the fix is made. Another product gets its own project.
- Agents use the MCP server that is part of YouTrack (`/mcp`), with a permanent token of the local
  user `claude-bot`. Not the operator's own account: that one is an administrator, and changes by an
  agent must be visible as such.
- The working rules are in the `AGENTS.md` of each repository. With `veans`, the tool printed them.
- The 66 open tasks were copied on 2026-12-30 with their comments and relations. Closed and scrapped
  tasks were not. Each copy ends with its Vikunja number.

## Consequences
- One bot for all repositories, so the user name does not show from which repository it worked.
- No setup per repository, but each workstation needs the MCP server and the token once
  (`docs/services/youtrack.md`).
- The MCP tools cannot delete issues or change projects; the operator does that.
- YouTrack is closed source, is free for up to 10 users and needs much more memory than Vikunja.
- When the platform is down, agents cannot reach tasks; the operator gives the task text instead.
- Vikunja stays for some weeks to read old tasks, and is then removed (PLA-72).
