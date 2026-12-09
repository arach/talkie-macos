/**
 * Canonical MCP tool-name catalog. The stdio server registers these; the
 * seam test asserts `tools/list` returns exactly this set (no count literals).
 */
export const MCP_TOOL_NAMES = [
  "talkie_assets",
  "talkie_create_note",
  "talkie_devices",
  "talkie_dictate",
  "talkie_get",
  "talkie_list",
  "talkie_meeting_digest",
  "talkie_mic",
  "talkie_pending",
  "talkie_run_workflow",
  "talkie_search",
  "talkie_speak",
  "talkie_stats",
  "talkie_status",
  "talkie_transcript_versions",
  "talkie_workflow_runs",
  "talkie_workflows",
] as const;

export type McpToolName = (typeof MCP_TOOL_NAMES)[number];
