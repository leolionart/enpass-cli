import { connect } from "node:net";
import { homedir } from "node:os";
import { join } from "node:path";

// One JSON line each way. The app never sends a password or a code: it types and copies by itself.
const socketPath = join(homedir(), "Library/Application Support/EnpassCompanion/raycast.sock");
export const bundleId = "com.github.leolionart.enpass-companion";

export type What = "password" | "login" | "both" | "signin" | "totp";

export interface Entry {
  uuid: string;
  title: string;
  login: string;
  host: string;
  category: string;
  favorite: boolean;
  here: boolean;
  password: boolean;
  code: boolean;
}

export interface Reply {
  ok: boolean;
  code?: "locked" | "unapproved" | "no_match" | "failed" | "absent" | "refused";
  error?: string;
  items?: Entry[];
  /** PNG in base64 by uuid; one that is not ready yet is missing. */
  icons?: Record<string, string>;
}

export interface Request {
  action: "connect" | "unlock" | "open" | "search" | "icons" | "fill" | "copy";
  query?: string;
  fresh?: boolean;
  uuid?: string;
  uuids?: string[];
  what?: What;
}

export function ask(request: Request): Promise<Reply> {
  return new Promise((resolve) => {
    const chunks: Buffer[] = [];
    let connected = false;
    const socket = connect(socketPath, () => {
      connected = true;
      socket.write(JSON.stringify(request) + "\n");
    });
    // the permission question waits for the user
    if (request.action !== "connect") socket.setTimeout(15_000, () => socket.destroy());
    socket.on("data", (chunk) => chunks.push(chunk));
    socket.on("error", () => {});
    socket.on("close", () => {
      if (!connected) return resolve({ ok: false, code: "absent", error: "Enpass Companion chưa chạy." });
      try {
        resolve(JSON.parse(Buffer.concat(chunks).toString("utf8")));
      } catch {
        resolve({ ok: false, code: "refused", error: "Enpass Companion không trả lời Raycast." });
      }
    });
  });
}
