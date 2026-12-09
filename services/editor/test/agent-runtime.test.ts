import { test, expect } from 'bun:test';
import { mkdtemp, writeFile, readFile, realpath, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { spawn } from 'node:child_process';

const runtime = resolve(import.meta.dir, '../../../apps/macos/TalkieAgent/TalkieAgent/Runtime/node/index.mjs');

test('dispatcher binds cwd, resumes provider thread, queues and steers one conversation, and interrupts the worker', async () => {
  const root = await mkdtemp(join(tmpdir(), 'talkie-agent-test-'));
  const fixture = join(root, 'adapter.mjs');
  await writeFile(fixture, `
    import { appendFileSync } from 'node:fs';
    export class SessionRegistry {
      onEvent(fn) { this.fn = fn; return () => {}; }
      async createSession(type, config) { this.config = config; appendFileSync(process.env.TEST_LOG, JSON.stringify(config)+'\\n'); this.fn({event:{event:'session:update',session:{status:'idle',providerMeta:{threadId:config.options.threadId ?? 'native-thread'}}}}); }
      send(prompt) { if(this.timer) { this.fn({event:{event:'block:delta',text:'STEER:'+prompt.text}}); return; } this.timer=setTimeout(()=>{this.fn({event:{event:'block:delta',text:'completed'}});this.fn({event:{event:'turn:end',status:'completed'}})},this.config.sessionId.includes('first')?1600:600); }
      interrupt() { clearTimeout(this.timer);this.fn({event:{event:'turn:end',status:'interrupted'}}); }
      getSessionSnapshot() { return null; }
      async shutdown() { clearTimeout(this.timer); }
    }
    export const createCodexAdapter = ()=>{};
  `);
  const env = { ...process.env, TALKIE_AGENT_RUNTIME_MODULE: fixture, TALKIE_AGENT_ACTIVITY_STORE: join(root, 'jobs.json'), TEST_LOG: join(root, 'log') };
  async function call(payload: any): Promise<any> {
    return new Promise((resolveReply, reject) => {
      const child = spawn('node', [runtime], { env, stdio: ['pipe','pipe','pipe'] });
      let text=''; child.stdout.on('data', data => text+=data); child.on('error',reject);
      child.on('exit',()=> { try { resolveReply(JSON.parse(text.trim())); } catch { reject(new Error(text)); } });
      child.stdin.end(JSON.stringify(payload)+'\n');
    });
  }
  const invocation = (id: string, extra = {}) => ({id,instruction:'test',transcript:'test',conversationId:'workflow-test',workspaceCwd:root,channel:{executorRuntimeId:'codex'},...extra});
  try {
    const first = await call({op:'invoke',invocation:invocation('first')});
    expect(first.ok).toBe(true);
    const queued = await call({op:'invoke',invocation:invocation('second',{parentSessionId:'agent-first'})});
    expect(queued.activity.state).toBe('acked');
    const wrong = await call({op:'invoke',invocation:invocation('wrong',{conversationId:'other',parentSessionId:'agent-first'})});
    expect(wrong.ok).toBe(false);
    await Bun.sleep(250);
    const steer = await call({op:'steerInvocation',sessionId:'agent-first',text:'change course'});
    expect(steer.ok).toBe(true);
    let done: any;
    for (let n=0;n<30;n++) { done=await call({op:'status'}); if(done.activities?.find((a:any)=>a.sessionId==='agent-second')?.state==='done')break; await Bun.sleep(100); }
    expect(done.activities.find((a:any)=>a.sessionId==='agent-second').state).toBe('done');
    expect(done.activities.find((a:any)=>a.sessionId==='agent-first').steeringMessages[0].text).toBe('change course');
    const configs=(await readFile(join(root,'log'),'utf8')).trim().split('\n').map(line=>JSON.parse(line));
    expect(configs[0].cwd).toBe(await realpath(root));
    expect(configs[1].options.threadId).toBe('native-thread');
    await call({op:'invoke',invocation:invocation('third',{parentSessionId:'agent-second'})});
    await Bun.sleep(200);
    await call({op:'cancelInvocation',sessionId:'agent-third'});
    await Bun.sleep(350);
    const stopped=await call({op:'activityStatus',sessionId:'agent-third'});
    expect(stopped.activity.state).toBe('failed');
  } finally { await rm(root,{recursive:true,force:true}); }
}, 15_000);

test.each(['crash', 'stop'] as const)('%s kills real editor worker descendants and abandons queued turns', async (mode) => {
  const root = await mkdtemp(join(tmpdir(), 'talkie-agent-owner-test-'));
  const fixture = join(root, 'adapter.mjs'), pidFile = join(root, 'descendant.pid');
  await writeFile(fixture, `
    import { spawn } from 'node:child_process'; import { writeFileSync } from 'node:fs';
    export class SessionRegistry {
      onEvent(fn) { this.fn=fn; return ()=>{}; }
      async createSession() { const child=spawn(process.execPath,['-e','setInterval(()=>{},1000)'],{stdio:'ignore'});writeFileSync(process.env.TEST_PID,String(child.pid)); }
      send() { this.timer=setInterval(()=>{},1000); }
      interrupt() {} // deliberately uncooperative provider
      getSessionSnapshot() { return null; }
      async shutdown() { return new Promise(()=>{}); }
    }
    export const createCodexAdapter=()=>{};
  `);
  const env = { ...process.env, TALKIE_AGENT_RUNTIME_MODULE:fixture, TALKIE_AGENT_ACTIVITY_STORE:join(root,'jobs.json'), TEST_PID:pidFile };
  const owner=spawn('node',['-e','setInterval(()=>{},1000)'],{stdio:'ignore'});
  const { execFileSync } = await import('node:child_process');
  const editorOwner={pid:owner.pid!,startedAt:execFileSync('/bin/ps',['-p',String(owner.pid),'-o','lstart='],{encoding:'utf8'}).trim()};
  async function call(payload:any):Promise<any> {
    const child=Bun.spawn(['node',runtime],{env,stdin:new Response(JSON.stringify(payload)+'\n'),stdout:'pipe',stderr:'pipe'});
    return JSON.parse(await new Response(child.stdout).text());
  }
  let descendant=0;
  try {
    const invocation=(id:string)=>({id,source:'workflow-editor',editorOwner,conversationId:'owned',instruction:'test',transcript:'test',workspaceCwd:root,channel:{executorRuntimeId:'codex'}});
    expect((await call({op:'invoke',invocation:invocation('owned-first')})).ok).toBe(true);
    expect((await call({op:'invoke',invocation:invocation('owned-next')})).activity.state).toBe('acked');
    for(let n=0;n<40;n++){try{descendant=Number(await readFile(pidFile,'utf8'));break;}catch{await Bun.sleep(50);}}
    expect(descendant).toBeGreaterThan(1); process.kill(descendant,0);
    if(mode === 'crash') owner.kill('SIGKILL');
    else expect((await call({op:'cancelInvocation',sessionId:'agent-owned-first'})).ok).toBe(true);
    let alive=true;
    for(let n=0;n<60;n++){await Bun.sleep(50);try{process.kill(descendant,0);}catch{alive=false;break;}}
    expect(alive).toBe(false);
    const status=await call({op:'status'});
    expect(status.activities.find((a:any)=>a.sessionId==='agent-owned-first').state).toBe('failed');
    expect(status.activities.find((a:any)=>a.sessionId==='agent-owned-next').state).toBe('failed');
  } finally {owner.kill('SIGKILL');if(descendant)try{process.kill(descendant,'SIGKILL');}catch{}await rm(root,{recursive:true,force:true});}
},10_000);
