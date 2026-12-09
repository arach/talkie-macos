import { existsSync, readFileSync, mkdirSync } from "node:fs";
import { homedir } from "node:os";
import { dirname, join } from "node:path";
import { MissionDispatchJournal, type MissionDestination, type MissionDispatchRecord, type MissionReceipt, type MissionSend, type MissionTransport } from "../mission-dispatch";

// Matches Scout's public protocol/src/broker-routes.ts. The origin is host configuration,
// never supplied by the paired client, and no endpoint credentials leave this module.
const paths = { catalog: "/v1/routing/catalog", snapshot: "/v1/snapshot", messages: "/v1/messages", deliver: "/v1/deliver", invocations: "/v1/invocations" };
const offlineStates = new Set(["offline","stopped","error","failed","unreachable"]);
// What Talkie can honestly drive through Scout today, per harness. Scout's
// deliver path is a follow-up message: no native steer, queue, interrupt or
// attachments yet. Widen a harness here only once Scout exposes the verb.
function harnessCapabilities(_harness: string) {
  return { send: true, history: true, attachments: false, steer: false, queue: false, stop: false };
}
function transportLabel(transport: unknown): string {
  switch (transport) {
    case "claude_stream_json": return "Claude Code session";
    case "codex_app_server": return "Codex session";
    case "tmux": return "terminal session";
    default: return "session";
  }
}
type ObjectMap = Record<string, any>;
const object = (value: unknown): ObjectMap => value && typeof value === "object" && !Array.isArray(value) ? value as ObjectMap : {};
const values = (value: unknown): ObjectMap[] => Object.values(object(value)).map(object);
const uuid = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
class MissionError extends Error { constructor(message: string, readonly status = 400) { super(message); } }
function text(value: unknown, name: string, max = 512): string {
  if (typeof value !== "string" || !value.trim() || value.length > max) throw new MissionError(`Invalid ${name}.`);
  return value;
}
function destination(value: unknown): MissionDestination {
  const d = object(value);
  if (d.provider !== "scout") throw new MissionError("Unsupported Mission provider.");
  return {provider: "scout", authorityID: text(d.authorityID, "authority"), agentID: text(d.agentID, "agent"), sessionID: text(d.sessionID, "session")};
}
export function missionTaskID(d: MissionDestination): string {
  return `scout:${Buffer.from(JSON.stringify([d.authorityID,d.agentID,d.sessionID])).toString("base64url")}`;
}
function same(a: MissionDestination, b: MissionDestination): boolean { return missionTaskID(a) === missionTaskID(b); }
function iso(value: unknown): string { return new Date(typeof value === "number" ? value : Date.now()).toISOString(); }

export class ScoutMissionClient implements MissionTransport {
  constructor(private readonly baseURL: string, private readonly fetcher: typeof fetch = fetch) {}
  private async read(path: string, body?: unknown, missingAllowed = false): Promise<any> {
    const response = await this.fetcher(new URL(path, this.baseURL), {
      ...(body === undefined ? {} : {method:"POST",headers:{"Content-Type":"application/json"},body:JSON.stringify(body)}),
      signal: AbortSignal.timeout(body === undefined ? 15_000 : 30_000), redirect:"error",
    });
    if (missingAllowed && response.status === 404) return null;
    if (!response.ok) throw new MissionError(`Scout request failed (${response.status}).`, 502);
    return response.json();
  }
  async targets(includeOffline = false): Promise<ObjectMap[]> {
    // New brokers project only routing data. Older brokers retain current
    // agents/endpoints in a cutoff snapshot; only a missing route permits fallback.
    const catalog = await this.read(paths.catalog, undefined, true);
    // Legacy brokers omit old offline endpoints from cutoff snapshots. History
    // needs their registered identity, so only that compatibility path reads
    // the full snapshot; current routing catalogs retain offline registrations.
    const snapshot = object(catalog ?? await this.read(`${paths.snapshot}?since=${includeOffline ? 0 : Date.now()}`));
    const agents = object(snapshot.agents);
    const tasks = new Map<string,ObjectMap>();
    for (const endpoint of values(snapshot.endpoints)) {
      const agent = object(agents[endpoint.agentId]);
      const online = !offlineStates.has(String(endpoint.state || "offline"));
      // Any harness Scout can deliver to is a lane: Claude Code stream-json
      // workers, Scout-managed Codex app-servers, Herder adapters, tmux agents.
      // Only the exact authority-owned session is routable.
      if ((!includeOffline && !online) || !endpoint.sessionId
          || !agent.authorityNodeId || endpoint.nodeId !== agent.authorityNodeId) continue;
      const d = destination({provider:"scout",authorityID:agent.authorityNodeId,agentID:agent.id,sessionID:endpoint.sessionId});
      const herder = agent.metadata?.hostIntegration === "herder";
      const harness = typeof endpoint.harness === "string" && endpoint.harness ? endpoint.harness : herder ? "herder" : "agent";
      const project = typeof agent.metadata?.project === "string" && agent.metadata.project ? agent.metadata.project : herder ? "Herder" : "";
      const branch = typeof agent.metadata?.branch === "string" && agent.metadata.branch ? agent.metadata.branch : null;
      tasks.set(missionTaskID(d), {id:missionTaskID(d), title:agent.displayName || agent.id,
        project, cwd: typeof endpoint.cwd === "string" ? endpoint.cwd : "", gitBranch:branch,
        preview:`Scout ${transportLabel(endpoint.transport)}`,
        updatedAt:0, destination:d, harness, transport: typeof endpoint.transport === "string" ? endpoint.transport : null,
        capabilities:{...harnessCapabilities(harness),send:online}});
    }
    return [...tasks.values()];
  }
  async target(d: MissionDestination, includeOffline = false): Promise<ObjectMap> {
    const found = (await this.targets(includeOffline)).find(task => same(task.destination,d));
    if (!found) throw new MissionError("This exact Scout session is unavailable. Choose an available session.",404);
    return found;
  }
  async messages(d: MissionDestination, conversationID?: string): Promise<ObjectMap[]> {
    const query = new URLSearchParams({limit:"100",...(conversationID ? {conversationId:conversationID} : {participantId:d.agentID})});
    const result = await this.read(`${paths.messages}?${query}`);
    const list = Array.isArray(result) ? result : Array.isArray(result?.messages) ? result.messages : [];
    return list.slice(-100).map(object);
  }
  async submit(send: MissionSend): Promise<MissionReceipt> {
    const d = send.destination;
    const result = object(await this.read(paths.deliver, {
      id:send.clientMessageID,
      caller:{actorId:"talkie:operator",nodeId:d.authorityID},
      target:{kind:"agent_id",agentId:d.agentID},targetAgentId:d.agentID,targetSessionId:d.sessionID,
      body:send.text,intent:"consult",execution:{session:"existing",targetSessionId:d.sessionID},
      messageMetadata:{source:"talkie-mission",missionClientMessageID:send.clientMessageID,targetSessionId:d.sessionID},
    }));
    const receipt = object(result.receipt);
    if (result.kind !== "delivery" || result.accepted !== true || receipt.targetAgentId !== d.agentID
        || receipt.targetSessionId !== d.sessionID) throw new MissionError("Scout did not acknowledge the exact selected session.",502);
    return {messageID:text(receipt.messageId,"receipt"),conversationID:text(receipt.conversationId,"conversation"),
      ...(result.flight?.invocationId ? {invocationID:text(result.flight.invocationId,"invocation")} : {}),
      ...(receipt.flightId ? {flightID:text(receipt.flightId,"flight")} : {})};
  }
  async reconcile(send: MissionSend): Promise<MissionReceipt | null> {
    const messages = await this.messages(send.destination);
    const found = messages.find(message => message.metadata?.deliveryRequestId === send.clientMessageID
      && message.metadata?.targetSessionId === send.destination.sessionID
      && message.metadata?.relayTarget === send.destination.agentID && message.body === send.text);
    if (!found) return null; // A bounded miss is unknown; it never permits resending.
    const snapshot = object(await this.read(paths.snapshot));
    const invocation = values(snapshot.invocations).find(item => item.messageId === found.id
      && item.targetAgentId === send.destination.agentID && item.execution?.targetSessionId === send.destination.sessionID);
    return {messageID:text(found.id,"receipt"),conversationID:text(found.conversationId,"conversation"),
      ...(invocation ? {invocationID:text(invocation.id,"invocation")} : {})};
  }
  async progress(record: MissionDispatchRecord, knownMessages?: ObjectMap[]): Promise<ObjectMap> {
    if (!record.receipt) return {status:"unknown",error:"Delivery acknowledgement is uncertain. Mission will check without sending again.",code:"MISSION_DELIVERY_UNCERTAIN",hint:"Check this submission receipt; do not resend the instruction.",retryable:false};
    const receipt = record.receipt;
    const messages = knownMessages ?? await this.messages(record.destination,receipt.conversationID);
    const replies = messages.filter(message => message.replyToMessageId === receipt.messageID && message.actorId === record.destination.agentID);
    const response = replies.map(message => typeof message.body === "string" ? message.body : "").filter(Boolean).join("\n\n");
    let state: string | undefined, output = response, failure: string | undefined;
    if (receipt.invocationID) {
      const result = object(await this.read(`${paths.invocations}/${encodeURIComponent(receipt.invocationID)}`));
      if (result.invocation?.targetAgentId !== record.destination.agentID
          || result.invocation?.execution?.targetSessionId !== record.destination.sessionID) {
        throw new MissionError("Scout invocation target does not match the receipt.",502);
      }
      state = result.flight?.state;
      if (typeof result.flight?.output === "string" && result.flight.output.trim()) output = result.flight.output;
      if (typeof result.flight?.error === "string") failure = result.flight.error;
    }
    return {status:state === "failed" || state === "cancelled" ? "failed" : output && (state === "completed" || (!state && response)) ? "completed" : state === "completed" ? "unknown" : "running",
      ...(output ? {response:output} : {}),
      ...(state === "failed" || state === "cancelled" ? {error:failure || "The Scout invocation did not complete.",retryable:false} : {}),
      ...(state === "completed" && !output ? {error:"Scout completed without a captured response.",retryable:false,code:"SCOUT_RESPONSE_UNAVAILABLE"} : {}),
      delivery:"sent-to-agent"};
  }
}

export class MissionRoutes {
  constructor(readonly journal: MissionDispatchJournal, readonly scout: ScoutMissionClient) {}
  private async respond(work: () => Promise<unknown>): Promise<Response> {
    try { return Response.json(await work(),{headers:{"Cache-Control":"no-store"}}); }
    catch (error) { return Response.json({error:error instanceof MissionError ? error.message : "Mission could not complete this request."},{status:error instanceof MissionError ? error.status : 502}); }
  }
  targets(): Promise<Response> { return this.respond(async () => ({tasks:await this.scout.targets(),nextCursor:null})); }
  history(body: unknown): Promise<Response> { return this.respond(async () => {
    const d = destination(object(body).destination), task = await this.scout.target(d,true);
    const messages = await this.scout.messages(d);
    const instructions = messages.filter(message => message.metadata?.targetSessionId === d.sessionID && message.metadata?.relayTarget === d.agentID);
    // Reuse this bounded message page; only the most recent 20 journal-backed
    // turns get invocation reads. A missing receipt is not proof of active work.
    const turns = await Promise.all(instructions.map(async (message, index) => {
      const response = messages.filter(reply => reply.replyToMessageId === message.id && reply.actorId === d.agentID).map(reply => String(reply.body || "")).join("\n\n");
      let progress: ObjectMap = response ? {status:"completed",response} : {status:"unknown",error:"No captured response or current execution status is available."};
      const clientID = message.metadata?.deliveryRequestId;
      const record = typeof clientID === "string" && uuid.test(clientID) ? this.journal.read(clientID.toLowerCase()) : null;
      if (record && same(record.destination,d) && record.text === message.body
          && record.receipt?.messageID === message.id && index >= instructions.length - 20) {
        try { progress = await this.scout.progress(record,messages); }
        catch { progress = {status:"unknown",...(response ? {response} : {}),error:"Scout execution status could not be checked."}; }
      }
      return {id:message.id,startedAt:iso(message.createdAt),instructions:[String(message.body || "")],updates:[],...progress};
    }));
    return {task,turns};
  }); }
  send(body: unknown): Promise<Response> { return this.respond(async () => {
    const input = object(body), d = destination(input.destination), id = text(input.submissionId,"submission ID").toLowerCase();
    if (!uuid.test(id)) throw new MissionError("Invalid submission ID.");
    if (input.taskId !== missionTaskID(d)) throw new MissionError("Task identity does not match its Scout destination.");
    if (input.attachments?.length || input.attachmentIDs?.length || (input.mode && input.mode !== "auto")) throw new MissionError("This Scout session supports text sending only.");
    const send: MissionSend = {clientMessageID:id,destination:d,text:text(input.text,"message (maximum 32,000 characters)",32_000),taskTitle:text(input.taskTitle,"task title",1000)};
    // Validate the exact live session before creating a new outbox reservation.
    if (!this.journal.read(id)) await this.scout.target(d);
    let record: MissionDispatchRecord;
    try { record = await this.journal.submit(send,this.scout); }
    catch (error) {
      const existing = this.journal.read(id);
      if (!existing || !same(existing.destination,d) || existing.text !== send.text || existing.taskTitle !== send.taskTitle) throw error;
      record = existing; // Reserved before I/O: report ambiguity without issuing another send.
    }
    return {job:await this.job(record,false)};
  }); }
  status(id: string): Promise<Response> { return this.respond(async () => {
    if (!uuid.test(id)) throw new MissionError("Invalid submission ID.");
    let record = this.journal.read(id.toLowerCase());
    if (!record) throw new MissionError("Unknown Mission submission. It has not been resent.",404);
    if (!record.receipt) record = await this.journal.reconcile(record.clientMessageID,this.scout);
    return {job:await this.job(record,true)};
  }); }
  private async job(record: MissionDispatchRecord, poll: boolean): Promise<ObjectMap> {
    const date = iso(this.journal.createdAt(record.clientMessageID));
    let progress: ObjectMap = record.receipt ? {status:"queued",delivery:"sent-to-agent"} : {status:"unknown",error:"Delivery acknowledgement is uncertain. Mission will check without sending again.",code:"MISSION_DELIVERY_UNCERTAIN",hint:"Check this submission receipt; do not resend the instruction.",retryable:false};
    if (poll && record.receipt) progress = await this.scout.progress(record);
    return {id:record.clientMessageID,submissionId:record.clientMessageID,taskId:missionTaskID(record.destination),taskTitle:record.taskTitle || record.destination.agentID,
      mode:"auto",createdAt:date,updatedAt:date,updates:[],...progress};
  }
}
let singleton: MissionRoutes | undefined;
let singletonBase: string | undefined;
export function missionScoutBaseURL(): string | undefined {
  const configPath = process.env.TALKIE_MISSION_SCOUT_CONFIG || join(homedir(),"Library","Application Support","Talkie","mission-scout.json");
  const config = existsSync(configPath) ? object(JSON.parse(readFileSync(configPath,"utf8"))) : {};
  const base = process.env.OPENSCOUT_BROKER_URL || config.brokerURL;
  if (!base) return undefined;
  const url = new URL(text(base,"Scout broker URL",2048));
  if (!["http:","https:"].includes(url.protocol) || url.username || url.password || url.search || url.hash) throw new MissionError("Invalid Scout broker configuration.",503);
  return url.toString();
}
export function missionRoutes(): MissionRoutes {
  const base = missionScoutBaseURL();
  if (!base) throw new MissionError("Configure Scout on the paired Mac to use Mission sessions.",503);
  if (!singleton || singletonBase !== base) {
    const path = process.env.TALKIE_MISSION_JOURNAL_PATH || join(homedir(),"Library","Application Support","Talkie","mission-dispatch.sqlite");
    mkdirSync(dirname(path),{recursive:true});
    singleton = new MissionRoutes(singleton?.journal || new MissionDispatchJournal(path),new ScoutMissionClient(base));
    singletonBase = base;
  }
  return singleton;
}
export async function missionTargetsRoute(): Promise<Response> {
  try {
    if (!missionScoutBaseURL()) return Response.json({tasks:[],nextCursor:null,available:false,reason:"Scout is not configured on this Mac."});
    return missionRoutes().targets();
  } catch { return Response.json({error:"Scout configuration is invalid."},{status:503}); }
}
