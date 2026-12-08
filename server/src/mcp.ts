import { McpServer } from "@modelcontextprotocol/sdk/server/mcp.js";
import type { CallToolResult } from "@modelcontextprotocol/sdk/types.js";
import { McpAgent } from "agents/mcp";
import { z } from "zod";
import type { Env, Props } from "./env";
import type { Entry, Op, OpResult } from "./protocol";
import { allowed } from "./limits";
import type { CallResult } from "./relay";

const MB = 1_000_000;

/** A path inside iCloud Drive: "" or "/" is the top, "Documents/Notes/todo.md" a file. */
const pathSchema = z
  .string()
  .max(1024)
  .describe(
    'Path inside iCloud Drive, "/"-separated, e.g. "Documents/Projects/plan.md" or "Obsidian/Vault/note.md" ' +
      '(app folders are top-level). Use "" for the top level.',
  );

const HINTS: Record<string, string> = {
  not_found: "Use list_folder or search_files to find the right path.",
  conflict: "The file changed since it was read. Read it again, then retry with the new `modified` value.",
  mac_offline: "Ask the user to wake their Mac and open the iRelay app.",
  too_large: "Raise max_bytes (up to 5 MB), or ask the user for a smaller file.",
  download_timeout: "The file is still downloading from iCloud. Try again in a minute.",
  rate_limited: "Wait a minute before the next request.",
};

function errorResult(code: string, message: string): CallToolResult {
  const hint = HINTS[code] ? ` ${HINTS[code]}` : "";
  return { isError: true, content: [{ type: "text", text: `${message} (${code}).${hint}` }] };
}

function json(value: unknown): CallToolResult {
  return { content: [{ type: "text", text: JSON.stringify(value, null, 2) }] };
}

export class ICloudMCP extends McpAgent<Env, unknown, Props> {
  server = new McpServer(
    { name: "icloud-drive", version: "0.1.0" },
    {
      instructions:
        "Files in the user's iCloud Drive, reached through their Mac. Paths are relative to iCloud Drive. " +
        "Apps' own iCloud folders (for example an Obsidian vault, Pages documents) are top-level folders named after the app. " +
        "Files marked downloaded:false live only in iCloud; reading them downloads them first, which can take a while.",
    },
  );

  /** Send one operation to this user's Mac. */
  private async mac<K extends Op["op"]>(
    op: K,
    args: Extract<Op, { op: K }>["args"],
  ): Promise<{ ok: true; result: OpResult[K] } | { ok: false; code: string; message: string }> {
    const deviceId = this.props?.deviceId;
    if (!deviceId) return { ok: false, code: "unauthorized", message: "This connection is not linked to a Mac" };
    if (!(await allowed(this.env, "TOOL_LIMIT", deviceId))) {
      return { ok: false, code: "rate_limited", message: "Too many requests to this Mac in the last minute" };
    }
    const relay = this.env.DEVICE_RELAY.get(this.env.DEVICE_RELAY.idFromName(deviceId));
    // Reads of files that are only in iCloud may need to download first: allow longer.
    const timeout = op === "read" ? 90_000 : 30_000;
    // RPC stubs widen the union, so narrow on the field rather than on `ok`.
    const answer = (await relay.call({ op, args } as Op, timeout)) as CallResult;
    if ("result" in answer) return { ok: true, result: answer.result as OpResult[K] };
    return { ok: false, code: answer.error.code, message: answer.error.message };
  }

  async init(): Promise<void> {
    this.server.registerTool(
      "get_status",
      {
        title: "Check Mac connection",
        description:
          "Report whether the user's Mac is connected and can serve iCloud Drive files, and its name. " +
          "Use it when another tool reports the Mac offline.",
        inputSchema: {},
        annotations: { readOnlyHint: true, destructiveHint: false, openWorldHint: false },
      },
      async () => {
        const deviceId = this.props?.deviceId;
        if (!deviceId) return errorResult("unauthorized", "This connection is not linked to a Mac");
        const relay = this.env.DEVICE_RELAY.get(this.env.DEVICE_RELAY.idFromName(deviceId));
        return json(await relay.status());
      },
    );

    this.server.registerTool(
      "list_folder",
      {
        title: "List folder",
        description:
          "List the files and folders directly inside one iCloud Drive folder, folders first, then by name. " +
          "Does not look inside subfolders: use search_files to find something by name or content.",
        inputSchema: {
          path: pathSchema.default(""),
          limit: z.number().int().min(1).max(500).default(100).describe("Max entries to return."),
          offset: z.number().int().min(0).default(0).describe("Skip this many entries, to page through big folders."),
        },
        annotations: { readOnlyHint: true, destructiveHint: false, openWorldHint: false },
      },
      async ({ path, limit, offset }) => {
        const r = await this.mac("list", { path, limit, offset });
        if (!r.ok) return errorResult(r.code, r.message);
        const shown = r.result.entries.length;
        const more = offset + shown < r.result.total ? ` Use offset ${offset + shown} for the next page.` : "";
        return {
          content: [
            { type: "text", text: `${shown} of ${r.result.total} entries in "${path || "iCloud Drive"}".${more}` },
            { type: "text", text: JSON.stringify(r.result.entries, null, 2) },
          ],
        };
      },
    );

    this.server.registerTool(
      "search_files",
      {
        title: "Search files",
        description:
          "Search iCloud Drive with the Mac's Spotlight index. kind 'name' matches file and folder names; " +
          "kind 'content' also matches text inside documents (PDF, Pages, Word, Markdown, plain text).",
        inputSchema: {
          query: z.string().min(1).max(200).describe("Words to look for."),
          kind: z.enum(["name", "content"]).default("name").describe("Match names only, or names and file contents."),
          path: pathSchema.default("").describe("Only search inside this folder. Defaults to all of iCloud Drive."),
          limit: z.number().int().min(1).max(100).default(25).describe("Max results."),
        },
        annotations: { readOnlyHint: true, destructiveHint: false, openWorldHint: false },
      },
      async (args) => {
        const r = await this.mac("search", args);
        if (!r.ok) return errorResult(r.code, r.message);
        const note = r.result.truncated ? ` More matches exist: narrow the query or the folder.` : "";
        return {
          content: [
            { type: "text", text: `${r.result.results.length} matches for "${args.query}".${note}` },
            { type: "text", text: JSON.stringify(r.result.results, null, 2) },
          ],
        };
      },
    );

    this.server.registerTool(
      "get_file_info",
      {
        title: "Get file info",
        description: "Get size, last-modified time and download state of one file or folder, without reading it.",
        inputSchema: { path: pathSchema },
        annotations: { readOnlyHint: true, destructiveHint: false, openWorldHint: false },
      },
      async ({ path }) => {
        const r = await this.mac("stat", { path });
        return r.ok ? json(r.result) : errorResult(r.code, r.message);
      },
    );

    this.server.registerTool(
      "read_file",
      {
        title: "Read file",
        description:
          "Read one file. Text files (txt, md, csv, json, code…) come back as text, cut at max_bytes if longer; " +
          "images (png, jpg, gif, webp, heic) as images; PDFs as a PDF document. Other binary formats are not supported. " +
          "Files that are only in iCloud are downloaded first.",
        inputSchema: {
          path: pathSchema,
          max_bytes: z
            .number()
            .int()
            .min(1_000)
            .max(5 * MB)
            .default(1 * MB)
            .describe("Text is cut after this many bytes. Images and PDFs larger than this are refused."),
        },
        annotations: { readOnlyHint: true, destructiveHint: false, openWorldHint: false },
      },
      async ({ path, max_bytes }) => {
        const r = await this.mac("read", { path, maxBytes: max_bytes });
        if (!r.ok) return errorResult(r.code, r.message);
        const { entry, mimeType, encoding, data, truncated } = r.result;
        const header = `${entry.path} · ${entry.size ?? "?"} bytes · modified ${entry.modified}`;
        if (encoding === "utf8") {
          const cut = truncated ? `\n\n[Cut at ${max_bytes} bytes of ${entry.size}. Raise max_bytes to read more.]` : "";
          return { content: [{ type: "text", text: `${header}\n\n${data}${cut}` }] };
        }
        if (mimeType.startsWith("image/")) {
          return { content: [{ type: "text", text: header }, { type: "image", data, mimeType }] };
        }
        return {
          content: [
            { type: "text", text: header },
            { type: "resource", resource: { uri: `icloud:///${encodeURI(entry.path)}`, mimeType, blob: data } },
          ],
        };
      },
    );

    this.server.registerTool(
      "write_file",
      {
        title: "Write text file",
        description:
          "Create a text file, or replace the whole contents of an existing one, in iCloud Drive. " +
          "Pass if_modified (the `modified` value from read_file or get_file_info) when replacing, so newer edits " +
          "made elsewhere are not overwritten. Text only.",
        inputSchema: {
          path: pathSchema,
          content: z.string().max(5 * MB).describe("The full new contents, UTF-8 text."),
          if_modified: z
            .string()
            .datetime({ offset: true })
            .optional()
            .describe("Only write if the file's modified time still equals this. Omit for a new file."),
          create_only: z.boolean().default(false).describe("Fail instead of replacing if the file already exists."),
        },
        annotations: { readOnlyHint: false, destructiveHint: true, idempotentHint: true, openWorldHint: false },
      },
      async ({ path, content, if_modified, create_only }) => {
        const r = await this.mac("write", { path, content, ifModified: if_modified, createOnly: create_only });
        return r.ok ? json({ written: r.result }) : errorResult(r.code, r.message);
      },
    );

    this.server.registerTool(
      "create_folder",
      {
        title: "Create folder",
        description: "Create a folder in iCloud Drive, including any missing parent folders. Succeeds if it already exists.",
        inputSchema: { path: pathSchema },
        annotations: { readOnlyHint: false, destructiveHint: false, idempotentHint: true, openWorldHint: false },
      },
      async ({ path }) => {
        const r = await this.mac("mkdir", { path });
        return r.ok ? json({ created: r.result }) : errorResult(r.code, r.message);
      },
    );

    this.server.registerTool(
      "move_item",
      {
        title: "Move or rename",
        description:
          "Move or rename a file or folder inside iCloud Drive. Fails if something already exists at the destination.",
        inputSchema: {
          from: pathSchema.describe("Current path."),
          to: pathSchema.describe("New path, including the name."),
        },
        annotations: { readOnlyHint: false, destructiveHint: true, idempotentHint: false, openWorldHint: false },
      },
      async ({ from, to }) => {
        const r = await this.mac("move", { from, to });
        return r.ok ? json({ moved: r.result }) : errorResult(r.code, r.message);
      },
    );

    this.server.registerTool(
      "trash_item",
      {
        title: "Move to Trash",
        description:
          "Move a file or folder to the Mac's Trash, where the user can restore it. Never deletes permanently.",
        inputSchema: { path: pathSchema },
        annotations: { readOnlyHint: false, destructiveHint: true, idempotentHint: false, openWorldHint: false },
      },
      async ({ path }) => {
        const r = await this.mac("trash", { path });
        return r.ok ? json({ trashed: r.result.path }) : errorResult(r.code, r.message);
      },
    );
  }
}

export type { Entry };
