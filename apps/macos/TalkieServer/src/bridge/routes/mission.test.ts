import { afterEach, expect, test } from "bun:test";
import { MissionDispatchJournal } from "../mission-dispatch";
import { MissionRoutes, ScoutMissionClient, missionTaskID } from "./mission";
const journals: MissionDispatchJournal[] = [];
afterEach(() => { for (const journal of journals.splice(0)) journal.close(); });
const d = {provider:"scout",authorityID:"local",agentID:"agent",sessionID:"existing-session"};
const id = "c7d05257-5c4e-440a-8b03-a548c76e2202";
const snapshot = {agents:{agent:{id:"agent",authorityNodeId:"local",displayName:"Claude",metadata:{hostIntegration:"herder"}}},
  endpoints:{one:{agentId:"agent",nodeId:"local",sessionId:"existing-session",state:"idle",transport:"http",cwd:"/project",metadata:{authToken:"must-never-leak"}}}};
function setup(overrides: Record<string,(body:any)=>any> = {}) {
  const calls: Array<{path:string,query:string,method:string,body:any}> = [];
  const fetcher = async (url: any, init: any) => {
    const path = new URL(url).pathname, body = init.body ? JSON.parse(init.body) : undefined;
    calls.push({path,query:new URL(url).search,method:init.method || "GET",body});
    if (overrides[path]) return Response.json(await overrides[path](body));
    if (path === "/v1/routing/catalog") return new Response(null,{status:404});
    if (path === "/v1/snapshot") return Response.json(snapshot);
    if (path === "/v1/messages") return Response.json([]);
    if (path === "/v1/deliver") return Response.json({kind:"delivery",accepted:true,receipt:{targetAgentId:"agent",targetSessionId:"existing-session",messageId:"m1",conversationId:"c1",flightId:"f1"},flight:{invocationId:"i1"}});
    if (path === "/v1/invocations/i1") return Response.json({invocation:{targetAgentId:"agent",execution:{targetSessionId:"existing-session"}},flight:{state:"running"}});
    throw new Error(`unexpected ${path}`);
  };
  const journal = new MissionDispatchJournal(":memory:"); journals.push(journal);
  const routes = new MissionRoutes(journal,new ScoutMissionClient("http://broker.test",fetcher as typeof fetch));
  const send = {submissionId:id,taskId:missionTaskID(d),taskTitle:"Claude",destination:d,text:"Do the requested work."};
  return {routes,calls,send,journal};
}
test("catalog only projects exact eligible sessions and no endpoint credentials",async () => {
  const h = setup(), result = await (await h.routes.targets()).json();
  expect(result.tasks[0].id.startsWith("scout:")).toBe(true);
  expect(result.tasks[0].destination).toEqual(d);
  expect(result.tasks[0].project).toBe("Herder");
  expect(result.tasks[0].capabilities.attachments).toBe(false);
  expect(JSON.stringify(result)).not.toContain("must-never-leak");
  const cutoff = Number(new URLSearchParams(h.calls.find(call => call.path === "/v1/snapshot")!.query).get("since"));
  expect(cutoff).toBeGreaterThan(Date.now() - 1000);
});
test("send journals before I/O, chooses existing exact session, and duplicate never invokes again",async () => {
  const h = setup({"/v1/deliver":() => {
    expect(h.journal.read(id)?.state).toBe("uncertain");
    return {kind:"delivery",accepted:true,receipt:{targetAgentId:"agent",targetSessionId:"existing-session",messageId:"m1",conversationId:"c1"}};
  }});
  const result = await (await h.routes.send(h.send)).json();
  expect(result.job.id).toBe(id); expect(result.job.status).toBe("queued");
  await h.routes.send(h.send);
  const sends = h.calls.filter(call => call.path === "/v1/deliver");
  expect(sends).toHaveLength(1);
  expect(sends[0].body.execution).toEqual({session:"existing",targetSessionId:"existing-session"});
  expect(sends[0].body.id).toBe(id);
});
test("lost acknowledgement stays uncertain and polling cannot resend",async () => {
  const h = setup({"/v1/deliver":() => {throw new Error("lost ack");}});
  const result = await (await h.routes.send(h.send)).json();
  expect(result.job.status).toBe("unknown");expect(result.job.retryable).toBe(false);
  await h.routes.send(h.send); await h.routes.status(id);
  expect(h.calls.filter(call => call.path === "/v1/deliver")).toHaveLength(1);
});
test("unknown submission is explicit 404 and makes no external request",async () => {
  const h = setup();expect((await h.routes.status(id)).status).toBe(404);expect(h.calls).toHaveLength(0);
});
test("changed identity payload, wrong task, unsupported attachments, overlimit text rejected",async () => {
  const h = setup(); await h.routes.send(h.send);
  expect((await h.routes.send({...h.send,text:"changed"})).status).not.toBe(200);
  expect((await h.routes.send({...h.send,taskId:"scout:wrong"})).status).toBe(400);
  expect((await h.routes.send({...h.send,attachments:[{}]})).status).toBe(400);
  expect((await h.routes.send({...h.send,text:"x".repeat(32001)})).status).toBe(400);
  expect(h.calls.filter(call => call.path === "/v1/deliver")).toHaveLength(1);
});
test("missing exact session never falls back to another endpoint",async () => {
  const h = setup({"/v1/snapshot":()=>({...snapshot,endpoints:{}})});
  expect((await h.routes.send(h.send)).status).toBe(404);
  expect(h.journal.read(id)).toBeNull();
});
test("completed flight without output is unknown, not a claimed successful response",async () => {
  const h = setup({"/v1/invocations/i1":()=>({invocation:{targetAgentId:"agent",execution:{targetSessionId:"existing-session"}},flight:{state:"completed"}})});
  await h.routes.send(h.send);
  expect((await (await h.routes.status(id)).json()).job.status).toBe("unknown");
});
test("history and response are scoped to selected session and exact message reply",async () => {
  const h = setup({"/v1/messages":()=>[
    {id:"m1",body:"Requested",metadata:{targetSessionId:d.sessionID,relayTarget:d.agentID}},
    {id:"other",body:"Private other session",metadata:{targetSessionId:"other",relayTarget:d.agentID}},
    {id:"r1",replyToMessageId:"m1",actorId:d.agentID,body:"Visible response"},
    {id:"r2",replyToMessageId:"other",actorId:d.agentID,body:"Other response"},
  ]});
  const history = await (await h.routes.history({destination:d})).json();
  expect(history.turns).toHaveLength(1);expect(history.turns[0].response).toBe("Visible response");
  await h.routes.send(h.send);
  const job = (await (await h.routes.status(id)).json()).job;
  expect(job.status).toBe("running");expect(job.response).toBe("Visible response");
});

test("failed and cancelled flights preserve failure even with partial output",async () => {
  for (const state of ["failed","cancelled"]) {
    const h = setup({"/v1/invocations/i1":()=>({invocation:{targetAgentId:"agent",execution:{targetSessionId:d.sessionID}},flight:{state,output:"Partial",error:"Interrupted"}})});
    await h.routes.send(h.send);
    const job = (await (await h.routes.status(id)).json()).job;
    expect(job.status).toBe("failed"); expect(job.response).toBe("Partial"); expect(job.error).toBe("Interrupted");
  }
});
test("pending history and status use bounded public message query contracts",async () => {
  const h = setup({"/v1/messages":()=>[{id:"m1",body:"Pending",metadata:{targetSessionId:d.sessionID,relayTarget:d.agentID}}]});
  const history = await (await h.routes.history({destination:d})).json();
  expect(history.turns[0].status).toBe("unknown");
  expect(h.calls.find(call=>call.path === "/v1/messages")?.query).toBe("?limit=100&participantId=agent");
  await h.routes.send(h.send); await h.routes.status(id);
  expect(h.calls.some(call=>call.query === "?limit=100&conversationId=c1")).toBe(true);
  expect(h.calls.some(call=>call.path === "/v1/invocations/i1")).toBe(true);
});

test("history uses exact journal receipt failure and reuses its bounded message page",async () => {
  const h = setup({
    "/v1/messages":()=>[{id:"m1",body:"Do the requested work.",metadata:{deliveryRequestId:id,targetSessionId:d.sessionID,relayTarget:d.agentID}}],
    "/v1/invocations/i1":()=>({invocation:{targetAgentId:"agent",execution:{targetSessionId:d.sessionID}},flight:{state:"failed",error:"Reply capture failed"}}),
  });
  await h.routes.send(h.send);
  const history = await (await h.routes.history({destination:d})).json();
  expect(history.turns[0].status).toBe("failed");
  expect(history.turns[0].error).toBe("Reply capture failed");
  expect(h.calls.filter(call=>call.path === "/v1/messages")).toHaveLength(1);
  expect(h.calls.filter(call=>call.path === "/v1/invocations/i1")).toHaveLength(1);
});
test("history cannot borrow another message's journal execution",async () => {
  const h = setup({"/v1/messages":()=>[{id:"different-message",body:"Do the requested work.",metadata:{deliveryRequestId:id,targetSessionId:d.sessionID,relayTarget:d.agentID}}]});
  await h.routes.send(h.send);
  const history = await (await h.routes.history({destination:d})).json();
  expect(history.turns[0].status).toBe("unknown");
  expect(h.calls.some(call=>call.path === "/v1/invocations/i1")).toBe(false);
});

test("scoped discovery avoids lifetime snapshot transfer",async () => {
  const h = setup({"/v1/routing/catalog":()=>snapshot});
  const result = await (await h.routes.targets()).json();
  expect(result.tasks[0].destination).toEqual(d);
  expect(h.calls.map(call=>call.path)).toEqual(["/v1/routing/catalog"]);
});

test("offline registered exact session retains history but refuses a new send",async () => {
  const offline = {...snapshot,endpoints:{one:{...snapshot.endpoints.one,state:"offline"}}};
  const h = setup({"/v1/routing/catalog":()=>offline,"/v1/snapshot":()=>offline,
    "/v1/messages":()=>[{id:"m1",body:"Past instruction",metadata:{targetSessionId:d.sessionID,relayTarget:d.agentID}}]});
  const response = await h.routes.history({destination:d});
  expect(response.status).toBe(200);
  const history = await response.json();
  expect(history.task.destination).toEqual(d);
  expect(history.task.capabilities.send).toBe(false);
  expect(history.task.capabilities.history).toBe(true);
  expect(h.calls.some(call=>call.path === "/v1/snapshot")).toBe(false);
  expect(history.turns[0].instructions).toEqual(["Past instruction"]);
  expect((await h.routes.send(h.send)).status).toBe(404);
  expect(h.calls.some(call=>call.path === "/v1/deliver")).toBe(false);
});

test("legacy offline history requests full registered identity snapshot only on catalog 404",async () => {
  const offline = {...snapshot,endpoints:{one:{...snapshot.endpoints.one,state:"offline"}}};
  const h = setup({"/v1/snapshot":()=>offline});
  expect((await h.routes.history({destination:d})).status).toBe(200);
  expect(h.calls.find(call=>call.path === "/v1/snapshot")?.query).toBe("?since=0");
  expect((await h.routes.send(h.send)).status).toBe(404);
});
test("catalog projects every routable harness with its identity and honest capabilities",async () => {
  const fetcher = async (url: any) => {
    const path = new URL(url).pathname;
    if (path === "/v1/routing/catalog") return new Response(null,{status:404});
    return Response.json({agents:{
      claude:{id:"claude",authorityNodeId:"local",displayName:"Talkie",metadata:{project:"Talkie",branch:"main"}},
      gone:{id:"gone",authorityNodeId:"local",displayName:"Gone",metadata:{}},
    },endpoints:{
      a:{agentId:"claude",nodeId:"local",sessionId:"relay-talkie-claude",state:"waiting",harness:"claude",transport:"claude_stream_json",cwd:"/talkie"},
      b:{agentId:"gone",nodeId:"local",sessionId:"tmux-gone",state:"offline",harness:"claude",transport:"tmux",cwd:"/gone"},
      c:{agentId:"claude",nodeId:"remote",sessionId:"foreign",state:"waiting",harness:"claude",transport:"claude_stream_json"},
    }});
  };
  const client = new ScoutMissionClient("http://broker.test",fetcher as typeof fetch);
  const tasks = await client.targets();
  expect(tasks).toHaveLength(1);
  expect(tasks[0].harness).toBe("claude");
  expect(tasks[0].project).toBe("Talkie");
  expect(tasks[0].gitBranch).toBe("main");
  expect(tasks[0].capabilities).toEqual({send:true,history:true,attachments:false,steer:false,queue:false,stop:false});
  const all = await client.targets(true);
  expect(all.find(task => task.destination.agentID === "gone")?.capabilities.send).toBe(false);
});
