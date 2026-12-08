// Wire protocol between the hosted server and the Mac app.
// Keep in sync with mac/Sources/RelayCore (FileService.swift, RelayClient.swift).

export const PROTOCOL_VERSION = 1;

/** One file or folder, as the Mac app reports it. Paths are relative to iCloud Drive, "/"-separated. */
export interface Entry {
  name: string;
  path: string;
  kind: "file" | "folder";
  /** Bytes. Files only. */
  size?: number;
  /** ISO 8601. Pass it back as `ifModified` to write_file to avoid overwriting newer edits. */
  modified: string;
  /** False when the file lives only in iCloud and is not downloaded to the Mac yet. */
  downloaded: boolean;
}

export type Op =
  | { op: "list"; args: { path: string; limit: number; offset: number } }
  | { op: "search"; args: { query: string; kind: "name" | "content"; path: string; limit: number } }
  | { op: "stat"; args: { path: string } }
  | { op: "read"; args: { path: string; maxBytes: number } }
  | { op: "write"; args: { path: string; content: string; ifModified?: string; createOnly: boolean } }
  | { op: "mkdir"; args: { path: string } }
  | { op: "move"; args: { from: string; to: string } }
  | { op: "trash"; args: { path: string } };

export interface OpResult {
  list: { entries: Entry[]; total: number };
  search: { results: Entry[]; truncated: boolean };
  stat: Entry;
  read: {
    entry: Entry;
    mimeType: string;
    encoding: "utf8" | "base64";
    data: string;
    truncated: boolean;
  };
  write: Entry;
  mkdir: Entry;
  move: Entry;
  trash: { path: string };
}

/** Error codes the Mac app returns. */
export type ErrorCode =
  | "not_found"
  | "already_exists"
  | "not_a_folder"
  | "is_a_folder"
  | "outside_icloud"
  | "conflict"
  | "too_large"
  | "unsupported_type"
  | "download_timeout"
  | "permission_denied"
  | "bad_request"
  | "internal";

/** Server → Mac. */
export interface RequestMessage {
  type: "req";
  id: string;
  op: Op["op"];
  args: Op["args"];
}

/** Mac → server. */
export type MacMessage =
  | { type: "hello"; protocol: number; agentVersion: string; macName: string }
  | { type: "res"; id: string; ok: true; result: unknown }
  | { type: "res"; id: string; ok: false; error: { code: ErrorCode; message: string } };
