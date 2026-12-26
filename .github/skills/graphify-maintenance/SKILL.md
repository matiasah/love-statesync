---
name: graphify-maintenance
description: Refresh or rebuild the love-statesync Graphify graph when it is stale, inconsistent, missing, or otherwise needs maintenance.
---

# Graphify maintenance

Use this skill when asked to build, refresh, troubleshoot, or rebuild the
repository's Graphify graph, including when graph results appear incomplete or
inconsistent. Run commands from the repository root and use its absolute path
when calling Graphify MCP tools.

1. Inspect the existing `graphify-out/` and repository state before changing
   anything. Existing graph artifacts may be untracked user data; preserve them.
   Check `graph_stats` with the repository's `project_path`, and compare its
   build revision with `HEAD` if a revision is reported. Also consider uncommitted
   changes, missing nodes, errors, and any `graphify-out/needs_update` marker;
   a matching revision alone does not prove that the graph is current.
2. Verify that `graphify` is available. If it is not on PATH, locate the
   installed executable or report the missing prerequisite. On Windows with a
   uv tool installation, it may be at
   `%USERPROFILE%\.local\bin\graphify.exe`.
3. If the graph exists and code needs refreshing, run `graphify update .`.
   If it is missing, run `graphify extract . --code-only` to create a local
   code-only graph. Do not send repository contents to external services.
4. If a normal update does not resolve a code-index inconsistency, preserve a
   backup of the existing `graphify-out/` outside that directory, then run
   `graphify extract . --code-only --force` for a full code re-scan. This
   retains an existing semantic layer rather than rebuilding it; it cannot
   repair stale or inconsistent semantic data. Never delete or overwrite a
   user's existing backup.
5. Check command errors and query `graph_stats` again. Verify the affected
   symbols or files with Graphify and compare them against the source. Report
   what was rebuilt, any skipped files or remaining inconsistencies, and
   whether documentation or other semantic content still needs re-extraction.

Do not silently enable an LLM backend or run semantic extraction that sends
repository contents to a third party. If local code-only maintenance cannot
resolve the problem, explain the limitation rather than claiming success.
