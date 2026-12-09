import { Database } from "bun:sqlite";

/** Opaque provider identity. Names and terminal layout never participate in routing. */
export interface MissionDestination {
  provider: string;
  authorityID: string;
  agentID: string;
  sessionID: string;
}

export interface MissionSend {
  clientMessageID: string;
  destination: MissionDestination;
  text: string;
  taskTitle?: string;
}

export interface MissionReceipt {
  messageID: string;
  conversationID: string;
  invocationID?: string;
  flightID?: string;
}

export interface MissionDispatchRecord extends MissionSend {
  state: "uncertain" | "accepted";
  receipt: MissionReceipt | null;
}

export interface MissionTransport {
  /** Must honor the exact destination; fallback to a fresh session is forbidden. */
  submit(send: MissionSend): Promise<MissionReceipt>;
  /** Read-only reconciliation. A missing result never authorizes resubmission. */
  reconcile(send: MissionSend): Promise<MissionReceipt | null>;
}

interface StoredDispatch {
  client_id: string;
  payload: string;
  receipt: string | null;
}

function checkedText(value: string, name: string, maximum: number): string {
  if (typeof value !== "string" || !value.trim() || value.length > maximum) {
    throw new Error(`Invalid Mission ${name}.`);
  }
  return value;
}

function canonicalSend(send: MissionSend): MissionSend {
  return {
    clientMessageID: checkedText(send.clientMessageID, "message identity", 128),
    destination: {
      provider: checkedText(send.destination.provider, "provider", 128),
      authorityID: checkedText(send.destination.authorityID, "authority", 512),
      agentID: checkedText(send.destination.agentID, "agent identity", 512),
      sessionID: checkedText(send.destination.sessionID, "session identity", 512),
    },
    text: checkedText(send.text, "message", 100_000),
    ...(send.taskTitle ? {taskTitle: checkedText(send.taskTitle, "task title", 1000)} : {}),
  };
}

function checkedReceipt(receipt: MissionReceipt): MissionReceipt {
  return {
    messageID: checkedText(receipt.messageID, "receipt message identity", 512),
    conversationID: checkedText(receipt.conversationID, "conversation identity", 512),
    ...(receipt.invocationID ? {
      invocationID: checkedText(receipt.invocationID, "invocation identity", 512),
    } : {}),
    ...(receipt.flightID ? {
      flightID: checkedText(receipt.flightID, "flight identity", 512),
    } : {}),
  };
}

/**
 * Local outbox only: broker messages/flights remain Scout-owned records.
 * An attempt is committed before external I/O. Ambiguous failure is deliberately
 * sticky across process restarts; only an authoritative receipt resolves it.
 */
export class MissionDispatchJournal {
  private readonly database: Database;

  constructor(path: string) {
    this.database = new Database(path, { create: true });
    this.database.exec("PRAGMA journal_mode = WAL; PRAGMA synchronous = FULL; PRAGMA busy_timeout = 5000;");
    this.database.exec(`CREATE TABLE IF NOT EXISTS mission_dispatch (
      client_id TEXT PRIMARY KEY,
      payload TEXT NOT NULL,
      receipt TEXT,
      created_at INTEGER NOT NULL
    )`);
  }

  close(): void { this.database.close(); }

  read(clientMessageID: string): MissionDispatchRecord | null {
    const row = this.database.query<StoredDispatch, [string]>(
      "SELECT client_id, payload, receipt FROM mission_dispatch WHERE client_id = ?",
    ).get(clientMessageID);
    if (!row) return null;
    return {
      ...JSON.parse(row.payload) as MissionSend,
      state: row.receipt ? "accepted" : "uncertain",
      receipt: row.receipt ? JSON.parse(row.receipt) as MissionReceipt : null,
    };
  }

  createdAt(clientMessageID: string): number {
    return this.database.query<{created_at: number}, [string]>(
      "SELECT created_at FROM mission_dispatch WHERE client_id = ?",
    ).get(clientMessageID)?.created_at ?? Date.now();
  }

  async submit(input: MissionSend, transport: MissionTransport): Promise<MissionDispatchRecord> {
    const send = canonicalSend(input);
    const payload = JSON.stringify(send);
    const reservation = this.database.transaction(() => {
      const inserted = this.database.query(
        "INSERT OR IGNORE INTO mission_dispatch (client_id, payload, created_at) VALUES (?, ?, ?)",
      ).run(send.clientMessageID, payload, Date.now());
      const existing = this.read(send.clientMessageID)!;
      // One key cannot be reused against another host, session, or message body.
      const { state: _state, receipt: _receipt, ...storedSend } = existing;
      if (JSON.stringify(storedSend) !== payload) {
        throw new Error("This Mission message identity already belongs to a different send.");
      }
      return { inserted: inserted.changes === 1, existing };
    }).immediate();

    if (!reservation.inserted) return reservation.existing;
    // Do not delete the reservation on error: the provider may already have it.
    const receipt = checkedReceipt(await transport.submit(send));
    return this.accept(send.clientMessageID, receipt);
  }

  async reconcile(clientMessageID: string, transport: MissionTransport): Promise<MissionDispatchRecord> {
    const record = this.read(clientMessageID);
    if (!record) throw new Error("Unknown Mission message identity.");
    if (record.receipt) return record;
    const { state: _state, receipt: _receipt, ...send } = record;
    const receipt = await transport.reconcile(send);
    return receipt ? this.accept(clientMessageID, checkedReceipt(receipt)) : this.read(clientMessageID)!;
  }

  private accept(clientMessageID: string, receipt: MissionReceipt): MissionDispatchRecord {
    return this.database.transaction(() => {
      const existing = this.read(clientMessageID);
      if (!existing) throw new Error("Unknown Mission message identity.");
      if (existing.receipt && JSON.stringify(existing.receipt) !== JSON.stringify(receipt)) {
        throw new Error("Scout returned conflicting receipts for this Mission message.");
      }
      this.database.query("UPDATE mission_dispatch SET receipt = ? WHERE client_id = ?")
        .run(JSON.stringify(receipt), clientMessageID);
      return this.read(clientMessageID)!;
    }).immediate();
  }
}
