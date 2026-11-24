# Preserve Direct Terminal Interaction in Backport Workflow

## Context
During backporting (`Workflow#backport_single_commit`, `Linux#cherry_pick_one`, and `KernelSource#series_insert`), interactive confirmation prompts, Readline inputs, and conflict subshells (`PS1_WARNING='SCP FIX' bash`) are invoked directly within orchestration code. A proposal was made to abstract these behind a generic interaction adapter to decouple terminal I/O from domain workflows.

## Decision
We decided to retain direct, inline terminal interactions and subshell pauses in the backporting workflow rather than rewriting them into a generalized interaction adapter.

## Rationale
Kernel cherry-picking and patch extraction are critical operations where manual inspection is essential. Not all prompts are equal: critical decisions (inspecting diffs with `git show`, assigning specific bug reference tags, resolving cherry-pick conflicts in a shell) require deliberate human intervention and cannot be flattened into automated default answers. The existing solution is effective, safe for kernel maintenance, and does not warrant the overhead and risk of an abstraction rewrite.
