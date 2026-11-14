---
name: planner-do-sub-task
description: "Perform a task found in the planner tool. The user passes a sub-task prompt from planner: get-subtask-prompt."
allowed-tools:
  - mcp__jhsware_code_planner__planner
  - mcp__jhsware_code_filesystem__filesystem
  - mcp__jhsware_code_git__git
  - mcp__jhsware_code_fetch__fetch
  - mcp__jhsware_code_code_index__code-index
disallowed-tools:
  - Bash
  - Read
  - Write
  - Edit
model: opus
context: fork
agent: task-agent
---

ultrathink

The task prompt contains two distinct sections:
- **Task context** — title, details (background, purpose, files, acceptance criteria). This is reference information.
- **`## Steps to perform`** — the numbered list of actual steps to execute. Only perform steps listed under this header.

When working on a task:
- [ ] Step 1: Set task status to started
- [ ] Step 2: Make sure we are on master and create a branch
- [ ] Step 3: Process each step individually
- [ ] Step 4: When all steps are done, set task to done
- [ ] Step 5: If task is related to one or more backlog items, set those items to closed
- [ ] Step 6: If task is related to a slate and all items in that slate is closed, set slate to done
- [ ] Step 7: If coding task - offer to merge the branch
- [ ] Step 8: If coding task - when code is merged to master, set task to merged
- [ ] Step 9: Make sure the parent task step status is updated


When processing a step:
- [ ] Step 1: Set step status to started
- [ ] Step 2: Perform the step
- [ ] Step 3: If coding task - make sure you are on the correct branch and create logical commits
- [ ] Step 4: Use task memory to store context for later steps
- [ ] Step 5: When step is completed, mark step done

## Working in the Parent Task's Worktree
When the parent task passes a worktree branch and slug, skip Step 2 (branch creation) and Steps 7–8 (merge); the parent merges at the end. Edit files with the filesystem tool as `.worktrees/<slug>/<path>` and run git `status`/`add`/`unstage`/`commit`/`diff`/`log` with `worktree=<branch>`. Never create or remove worktrees in a sub-task. Run dart-runner / flutter-runner in the worktree with `working_dir=.worktrees/<slug>` (or `.worktrees/<slug>/<sub-dir>`) and the main checkout as `project_dir`; in a fresh worktree run `pub-get` with that `working_dir` first.

## Tool Reference

All tool calls MUST include the `project_dir` parameter matching one of the registered project directories. Omitting `project_dir` will return a validation error.

Use filesystem (jhsware_code_filesystem) to read, search and edit files.
Use git (jhsware_code_git) for git operations.
Use the agent runner-agent to run code test, analyze or build the project. Use runner-agent for flutter or dart code generation.

Do not use native tools: Bash, Read, Write, Edit, Git.
Do not delete files, ask user to delete them.
Do not run bash commands, ask user to do this.