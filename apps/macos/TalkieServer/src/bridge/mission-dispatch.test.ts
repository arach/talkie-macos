import { afterEach, expect, test } from "bun:test";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { MissionDispatchJournal, type MissionSend, type MissionTransport } from "./mission-dispatch";

const directories: string[] = [];
const journals: MissionDispatchJournal[] = [];
afterEach(() => {
  for (const journal of journals.splice(0)) journal.close();
  for (const directory of directories.splice(0)) rmSync(directory, { recursive: true });
});
function databasePath(): string {
  const directory = mkdtempSync(join(tmpdir(), "mission-outbox-test-"));
  directories.push(directory);
  return join(directory, "outbox.sqlite");
}
function open(path = databasePath()): MissionDispatchJournal {
  const journal = new MissionDispatchJournal(path);
  journals.push(journal);
  return journal;
}
const send: MissionSend = {
  clientMessageID: "message-one",
  destination: { provider: "scout", authorityID: "mac-a", agentID: "agent-a", sessionID: "session-a" },
  text: "Reply with the integration check result.",
};
const receipt = { messageID: "msg-a", conversationID: "conversation-a", flightID: "flight-a" };

test("two connections reserve one send before external I/O and retain its receipt", async () => {
  const path = databasePath();
  const first = open(path);
  const second = open(path);
  let calls = 0;
  let release!: () => void;
  const gate = new Promise<void>((resolve) => { release = resolve; });
  const transport: MissionTransport = {
    async submit() { calls++; await gate; return receipt; },
    async reconcile() { throw new Error("should not need reconciliation"); },
  };
  const pending = first.submit(send, transport);
  expect((await second.submit(send, transport)).state).toBe("uncertain");
  expect(calls).toBe(1);
  release();
  expect((await pending).receipt).toEqual(receipt);
  expect((await second.submit(send, transport)).receipt).toEqual(receipt);
  expect(calls).toBe(1);
});

test("lost acknowledgment survives restart and reconciles without another invocation", async () => {
  const path = databasePath();
  const first = open(path);
  let calls = 0;
  const transport: MissionTransport = {
    async submit() { calls++; throw new Error("connection lost after broker accepted"); },
    async reconcile(input) { expect(input).toEqual(send); return receipt; },
  };
  await expect(first.submit(send, transport)).rejects.toThrow("connection lost");
  journals.splice(journals.indexOf(first), 1);
  first.close();
  const restarted = open(path);
  expect((await restarted.submit(send, transport)).state).toBe("uncertain");
  expect((await restarted.reconcile(send.clientMessageID, transport)).receipt).toEqual(receipt);
  expect(calls).toBe(1);
});

test("same client identity cannot target another host, session, provider, agent, or body", async () => {
  const journal = open();
  let calls = 0;
  const transport: MissionTransport = {
    async submit() { calls++; return receipt; },
    async reconcile() { return null; },
  };
  await journal.submit(send, transport);
  for (const key of ["provider", "authorityID", "agentID", "sessionID"] as const) {
    await expect(journal.submit({ ...send, destination: { ...send.destination, [key]: "different" } }, transport))
      .rejects.toThrow("different send");
  }
  await expect(journal.submit({ ...send, text: "different" }, transport)).rejects.toThrow("different send");
  expect(calls).toBe(1);
});

test("no broker evidence keeps delivery uncertain without resubmitting", async () => {
  const journal = open();
  let calls = 0;
  const transport: MissionTransport = {
    async submit() { calls++; throw new Error("timeout"); },
    async reconcile() { return null; },
  };
  await expect(journal.submit(send, transport)).rejects.toThrow("timeout");
  expect((await journal.reconcile(send.clientMessageID, transport)).state).toBe("uncertain");
  expect((await journal.submit(send, transport)).state).toBe("uncertain");
  expect(calls).toBe(1);
});

test("invalid receipt does not erase the reservation or enable a retry", async () => {
  const journal = open();
  let calls = 0;
  const transport: MissionTransport = {
    async submit() { calls++; return { ...receipt, messageID: "" }; },
    async reconcile() { return receipt; },
  };
  await expect(journal.submit(send, transport)).rejects.toThrow("receipt message identity");
  expect((await journal.submit(send, transport)).state).toBe("uncertain");
  expect((await journal.reconcile(send.clientMessageID, transport)).state).toBe("accepted");
  expect(calls).toBe(1);
});
