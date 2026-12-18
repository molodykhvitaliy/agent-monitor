# Codex hook payloads

The examples use invented values. The original cases follow the Codex hooks
reference as of 2026-08-26 with CLI 0.148.0. Three fixtures also reflect field
shapes checked against trusted local command hooks with CLI 0.177.3.
The subagent sequence was checked separately with CLI 0.177.4 installed.

## Field verification

On 2026-12-12, Codex CLI 0.177.3 delivered a real `SessionEnd`. The observed
string fields were `session_id`, `transcript_path`, `cwd`, `hook_event_name`
and `reason`. The hook omitted `model`, `turn_id` and `permission_mode`. The
single-event fixture reflects those field types and omissions. Unknown fields,
original key order and actual values are outside this comparison.

`session-with-question.json` follows a real turn from the same CLI version.
`SessionStart` had no `turn_id`. The prompt, two tool pairs and `Stop` shared
one turn ID. Each pair had its own matching `tool_use_id`. The first tool
name is a placeholder for an unrecorded name. Its `command` was a string.
The second tool was `request_user_input` with a `questions` array. Question
contents are synthetic. Both `tool_response` fields were strings, and
`last_assistant_message` was null. The older shell examples retain array
commands and structured responses to cover other possible shapes.

`session-with-permissions.json` follows a separate two-turn session. Both
permission requests carried a string command and a turn ID, without a tool
call ID. The approved call had a matching completion. The declined call had
none before the next prompt, which carried a different turn ID. No `Stop`
arrived between those prompts. The second turn had a paired call and a
string final message, followed by session exit. All names, commands, prompts
and responses are placeholders. The decisions were checked separately from
the hook sequence.

`session-with-subagent.json` follows a trusted delivery on 2026-12-14.
The parent and child shared a session ID and had different turn IDs.
The parent completed one call before the child started. Its second call
stayed open across the child's tool pair and `SubagentStop`. The child
kept its agent ID on all four events. Tool names and contents are invented.
The empty parent input objects stand in for unrecorded arguments. The
comparison did not cover `agent_transcript_path`.

For further checks, use an isolated project and review the exact commands
in `/hooks` before restarting Codex. Compare field names, types and optional
presence at the adapter boundary. Use per-run aliases to pair tool and
subagent events. Keep prompts, paths, raw identifiers, tool arguments and
responses out of recordings. See the [integration reference](../../../docs/dev/platform-integration.md#23-payload).

## What each file is

| File | Event |
|---|---|
| `session-start.json` | `SessionStart`, `source: startup` |
| `user-prompt-submit.json` | `UserPromptSubmit` |
| `pre-tool-use-shell.json` | `PreToolUse`, the shell tool with an argv `command` |
| `post-tool-use-shell.json` | `PostToolUse` closing the same `tool_use_id` |
| inline decoder cases | `PermissionRequest` and `request_user_input`, kept inline because their local rollout shapes are the regression under test |
| `pre-tool-use-apply-patch.json` | `PreToolUse` for a tool whose arguments carry a whole patch |
| `subagent-start.json` / `subagent-stop.json` | subagent context, with `agent_id` |
| `stop.json` | `Stop` |
| `session-end.json` | `SessionEnd` — verified field shape, no `model`, `turn_id` or `permission_mode` |
| `pre-compact.json` | an event AgentBar decodes and deliberately ignores |
| `session-with-question.json` | verified event sequence and selected field types through `Stop` |
| `session-with-permissions.json` | verified approval and refusal sequence through a new prompt and `SessionEnd` |
| `session-with-subagent.json` | verified parent and child sequence and selected field types through the parent's `Stop` |
| `session-with-tools.json` | synthetic session in delivery order |
